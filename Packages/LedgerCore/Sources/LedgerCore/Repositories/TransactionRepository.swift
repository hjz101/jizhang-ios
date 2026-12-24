import Foundation
import GRDB

public struct TransactionRepository: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func createExpense(_ input: CreateExpenseInput) throws -> TransactionDetail {
        guard input.amountMinor > 0, input.reimbursableMinor >= 0 else {
            throw TransactionValidationError.invalidAmount
        }

        return try database.writer.write { db in
            try ensureLedgerExists(in: db, ledgerID: input.ledgerID)
            let account = try fetchActiveAccount(in: db, ledgerID: input.ledgerID, accountID: input.accountID)

            if let categoryID = input.categoryID {
                _ = try fetchActiveCategory(
                    in: db,
                    ledgerID: input.ledgerID,
                    categoryID: categoryID,
                    expectedDirection: .expense
                )
            }

            let resolvedReimbursable: Int64
            let isSplit: Bool
            var validatedSplits: [SplitInput] = []

            if input.splits.isEmpty {
                guard input.reimbursableMinor <= input.amountMinor else {
                    throw TransactionValidationError.reimbursableExceedsAmount(
                        amountMinor: input.amountMinor,
                        reimbursableMinor: input.reimbursableMinor
                    )
                }
                resolvedReimbursable = input.reimbursableMinor
                isSplit = false
            } else {
                var amountSum: Int64 = 0
                var reimbursableSum: Int64 = 0
                for split in input.splits {
                    guard split.amountMinor > 0 else {
                        throw TransactionValidationError.invalidSplitConfiguration
                    }
                    guard split.reimbursableMinor >= 0 else {
                        throw TransactionValidationError.invalidAmount
                    }
                    guard split.reimbursableMinor <= split.amountMinor else {
                        throw TransactionValidationError.reimbursableExceedsAmount(
                            amountMinor: split.amountMinor,
                            reimbursableMinor: split.reimbursableMinor
                        )
                    }
                    _ = try fetchActiveCategory(
                        in: db,
                        ledgerID: input.ledgerID,
                        categoryID: split.categoryID,
                        expectedDirection: .expense
                    )
                    let (nextAmount, amountOverflow) = amountSum.addingReportingOverflow(split.amountMinor)
                    let (nextReimbursable, reimbOverflow) = reimbursableSum.addingReportingOverflow(split.reimbursableMinor)
                    guard !amountOverflow, !reimbOverflow else {
                        throw TransactionValidationError.invalidAmount
                    }
                    amountSum = nextAmount
                    reimbursableSum = nextReimbursable
                    validatedSplits.append(split)
                }
                guard amountSum == input.amountMinor else {
                    throw TransactionValidationError.splitSumMismatch(
                        expected: input.amountMinor,
                        actual: amountSum
                    )
                }
                guard input.reimbursableMinor == 0 || input.reimbursableMinor == reimbursableSum else {
                    throw TransactionValidationError.splitReimbursableSumMismatch(
                        expected: reimbursableSum,
                        actual: input.reimbursableMinor
                    )
                }
                resolvedReimbursable = reimbursableSum
                isSplit = true
            }

            let nowMs = currentTimestampMs()
            let tx = Transaction(
                ledgerID: input.ledgerID,
                kind: .expense,
                amountMinor: input.amountMinor,
                currencyCode: account.currencyCode,
                occurredAt: input.occurredAtMs,
                accountID: account.id,
                categoryID: input.categoryID,
                merchant: input.merchant,
                note: input.note,
                tagsJSON: input.tagsJSON,
                reimbursableMinor: resolvedReimbursable,
                reimbursementStatus: resolvedReimbursable > 0 ? ReimbursementStatus.pending : ReimbursementStatus.none,
                isSplit: isSplit,
                createdBy: input.actorID,
                updatedBy: input.actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try tx.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: tx.id,
                ledgerID: tx.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(tx),
                nowMs: nowMs
            )

            var insertedSplits: [TransactionSplit] = []
            insertedSplits.reserveCapacity(validatedSplits.count)
            for splitInput in validatedSplits {
                let split = TransactionSplit(
                    ledgerID: input.ledgerID,
                    transactionID: tx.id,
                    categoryID: splitInput.categoryID,
                    amountMinor: splitInput.amountMinor,
                    reimbursableMinor: splitInput.reimbursableMinor,
                    note: splitInput.note,
                    createdBy: input.actorID,
                    updatedBy: input.actorID,
                    createdAt: nowMs,
                    updatedAt: nowMs
                )
                try split.insert(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .transactionSplit,
                    entityID: split.id,
                    ledgerID: split.ledgerID,
                    operation: .insert,
                    payloadJSON: encodeSyncPayload(split),
                    nowMs: nowMs
                )
                insertedSplits.append(split)
            }

            return TransactionDetail(transaction: tx, splits: insertedSplits)
        }
    }

    public func createIncome(_ input: CreateIncomeInput) throws -> Transaction {
        guard input.amountMinor > 0 else {
            throw TransactionValidationError.invalidAmount
        }

        return try database.writer.write { db in
            try ensureLedgerExists(in: db, ledgerID: input.ledgerID)
            let account = try fetchActiveAccount(in: db, ledgerID: input.ledgerID, accountID: input.accountID)
            if let categoryID = input.categoryID {
                _ = try fetchActiveCategory(
                    in: db,
                    ledgerID: input.ledgerID,
                    categoryID: categoryID,
                    expectedDirection: .income
                )
            }

            let nowMs = currentTimestampMs()
            let tx = Transaction(
                ledgerID: input.ledgerID,
                kind: .income,
                amountMinor: input.amountMinor,
                currencyCode: account.currencyCode,
                occurredAt: input.occurredAtMs,
                accountID: account.id,
                categoryID: input.categoryID,
                merchant: input.merchant,
                note: input.note,
                tagsJSON: input.tagsJSON,
                createdBy: input.actorID,
                updatedBy: input.actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try tx.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: tx.id,
                ledgerID: tx.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(tx),
                nowMs: nowMs
            )
            return tx
        }
    }

    public func createTransfer(_ input: CreateTransferInput) throws -> Transaction {
        guard input.amountMinor > 0, input.feeMinor >= 0 else {
            throw TransactionValidationError.invalidAmount
        }
        guard !input.amountMinor.addingReportingOverflow(input.feeMinor).overflow else {
            throw TransactionValidationError.invalidAmount
        }
        guard input.fromAccountID != input.toAccountID else {
            throw TransactionValidationError.invalidTransferAccounts
        }

        return try database.writer.write { db in
            try ensureLedgerExists(in: db, ledgerID: input.ledgerID)
            let fromAccount = try fetchActiveAccount(in: db, ledgerID: input.ledgerID, accountID: input.fromAccountID)
            let toAccount = try fetchActiveAccount(in: db, ledgerID: input.ledgerID, accountID: input.toAccountID)

            let nowMs = currentTimestampMs()
            let tx = Transaction(
                ledgerID: input.ledgerID,
                kind: .transfer,
                amountMinor: input.amountMinor,
                feeMinor: input.feeMinor,
                currencyCode: fromAccount.currencyCode,
                occurredAt: input.occurredAtMs,
                accountID: fromAccount.id,
                counterpartyAccountID: toAccount.id,
                note: input.note,
                createdBy: input.actorID,
                updatedBy: input.actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try tx.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: tx.id,
                ledgerID: tx.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(tx),
                nowMs: nowMs
            )
            return tx
        }
    }

    public func createRefund(_ input: CreateRefundInput) throws -> Transaction {
        guard input.amountMinor > 0 else {
            throw TransactionValidationError.invalidAmount
        }

        return try database.writer.write { db in
            guard var parent = try Transaction
                .filter(Column("id") == input.parentTransactionID.uuidString)
                .fetchOne(db) else {
                throw TransactionValidationError.transactionNotFound(input.parentTransactionID)
            }
            guard parent.deletedAt == nil, parent.kind == .expense else {
                throw TransactionValidationError.invalidRefundTarget(input.parentTransactionID)
            }

            let ledgerID = parent.ledgerID
            let account = try fetchActiveAccount(in: db, ledgerID: ledgerID, accountID: input.accountID)

            var parentSplit: TransactionSplit?
            if let splitID = input.parentSplitID {
                guard let split = try TransactionSplit
                    .filter(Column("id") == splitID.uuidString)
                    .fetchOne(db) else {
                    throw TransactionValidationError.invalidRefundTarget(splitID)
                }
                guard split.ledgerID == ledgerID else {
                    throw TransactionValidationError.crossLedgerReference(
                        expectedLedgerID: ledgerID,
                        entityID: splitID
                    )
                }
                guard split.deletedAt == nil, split.transactionID == parent.id else {
                    throw TransactionValidationError.invalidRefundTarget(splitID)
                }
                parentSplit = split
            }

            let parentTotals = try sumActiveRefunds(in: db, parentTransactionID: parent.id)
            let (newParentRefundTotal, parentOverflow) = parentTotals.amountMinor.addingReportingOverflow(input.amountMinor)
            guard !parentOverflow else {
                throw TransactionValidationError.invalidAmount
            }
            if newParentRefundTotal > parent.amountMinor && !input.allowOverRefund {
                throw TransactionValidationError.overRefundRequiresConfirmation(
                    parentTransactionID: parent.id,
                    existingRefundMinor: parentTotals.amountMinor,
                    requestedMinor: input.amountMinor,
                    limitMinor: parent.amountMinor
                )
            }

            let parentPending = max(
                0,
                parent.reimbursableMinor
                    - parent.reimbursedMinor
                    - parent.writtenOffMinor
                    - parentTotals.reimbursableOffsetMinor
            )

            var maxOffset = min(input.amountMinor, parentPending)
            if let split = parentSplit {
                let splitTotals = try sumActiveSplitRefunds(in: db, parentSplitID: split.id)
                let (newSplitRefundTotal, splitOverflow) = splitTotals.amountMinor.addingReportingOverflow(input.amountMinor)
                guard !splitOverflow else {
                    throw TransactionValidationError.invalidAmount
                }
                if newSplitRefundTotal > split.amountMinor && !input.allowOverRefund {
                    throw TransactionValidationError.overRefundRequiresConfirmation(
                        parentTransactionID: parent.id,
                        existingRefundMinor: splitTotals.amountMinor,
                        requestedMinor: input.amountMinor,
                        limitMinor: split.amountMinor
                    )
                }
                let splitPending = max(0, split.reimbursableMinor - splitTotals.reimbursableOffsetMinor)
                maxOffset = min(maxOffset, splitPending)
            }

            let resolvedOffset: Int64
            if let explicit = input.reimbursableOffsetMinor {
                guard explicit >= 0, explicit <= maxOffset else {
                    throw TransactionValidationError.invalidReimbursableOffset(
                        requestedMinor: explicit,
                        maxAllowedMinor: maxOffset
                    )
                }
                resolvedOffset = explicit
            } else {
                resolvedOffset = maxOffset
            }

            let nowMs = currentTimestampMs()
            let refund = Transaction(
                ledgerID: ledgerID,
                kind: .refund,
                amountMinor: input.amountMinor,
                currencyCode: account.currencyCode,
                occurredAt: input.occurredAtMs,
                accountID: account.id,
                categoryID: parentSplit?.categoryID ?? parent.categoryID,
                note: input.note,
                parentTransactionID: parent.id,
                parentSplitID: parentSplit?.id,
                refundReimbursableOffsetMinor: resolvedOffset,
                createdBy: input.actorID,
                updatedBy: input.actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try refund.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: refund.id,
                ledgerID: ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(refund),
                nowMs: nowMs
            )

            let updatedStatus = computeReimbursementStatus(
                reimbursable: parent.reimbursableMinor,
                reimbursed: parent.reimbursedMinor,
                writtenOff: parent.writtenOffMinor,
                refundOffset: parentTotals.reimbursableOffsetMinor + resolvedOffset
            )
            if parent.reimbursementStatus != updatedStatus {
                parent.reimbursementStatus = updatedStatus
                parent.updatedBy = input.actorID
                parent.updatedAt = nowMs
                parent.syncVersion += 1
                try parent.update(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .transaction,
                    entityID: parent.id,
                    ledgerID: ledgerID,
                    operation: .update,
                    payloadJSON: encodeSyncPayload(parent),
                    nowMs: nowMs
                )
            }

            return refund
        }
    }

    public func settleReimbursements(_ input: SettleReimbursementsInput) throws -> Transaction {
        guard !input.allocations.isEmpty else {
            throw TransactionValidationError.emptyReimbursementAllocations
        }

        return try database.writer.write { db in
            try ensureLedgerExists(in: db, ledgerID: input.ledgerID)
            let account = try fetchActiveAccount(in: db, ledgerID: input.ledgerID, accountID: input.accountID)

            var seenExpenseIDs = Set<UUID>()
            var totalSettled: Int64 = 0
            var validated: [(expense: Transaction, settledMinor: Int64, refundOffsetTotal: Int64)] = []
            validated.reserveCapacity(input.allocations.count)

            for allocation in input.allocations {
                guard allocation.settledMinor > 0 else {
                    throw TransactionValidationError.invalidAmount
                }
                guard seenExpenseIDs.insert(allocation.expenseID).inserted else {
                    throw TransactionValidationError.duplicateReimbursementExpense(allocation.expenseID)
                }

                guard let expense = try Transaction
                    .filter(Column("id") == allocation.expenseID.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db) else {
                    throw TransactionValidationError.transactionNotFound(allocation.expenseID)
                }
                guard expense.ledgerID == input.ledgerID else {
                    throw TransactionValidationError.crossLedgerReference(
                        expectedLedgerID: input.ledgerID,
                        entityID: allocation.expenseID
                    )
                }
                guard expense.kind == .expense, expense.reimbursableMinor > 0 else {
                    throw TransactionValidationError.invalidReimbursementTarget(allocation.expenseID)
                }

                let refundTotals = try sumActiveRefunds(in: db, parentTransactionID: expense.id)
                let pending = max(
                    0,
                    expense.reimbursableMinor
                        - expense.reimbursedMinor
                        - expense.writtenOffMinor
                        - refundTotals.reimbursableOffsetMinor
                )
                guard allocation.settledMinor <= pending else {
                    throw TransactionValidationError.reimbursementExceedsPending(
                        expenseID: expense.id,
                        requestedMinor: allocation.settledMinor,
                        pendingMinor: pending
                    )
                }

                let (nextTotal, totalOverflow) = totalSettled.addingReportingOverflow(allocation.settledMinor)
                let (_, reimbursedOverflow) = expense.reimbursedMinor.addingReportingOverflow(allocation.settledMinor)
                guard !totalOverflow, !reimbursedOverflow else {
                    throw TransactionValidationError.invalidAmount
                }
                totalSettled = nextTotal
                validated.append((expense, allocation.settledMinor, refundTotals.reimbursableOffsetMinor))
            }

            let nowMs = currentTimestampMs()
            let settlement = Transaction(
                ledgerID: input.ledgerID,
                kind: .reimbursementSettlement,
                amountMinor: totalSettled,
                currencyCode: account.currencyCode,
                occurredAt: input.occurredAtMs,
                accountID: account.id,
                note: input.note,
                createdBy: input.actorID,
                updatedBy: input.actorID,
                createdAt: nowMs,
                updatedAt: nowMs
            )
            try settlement.insert(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: settlement.id,
                ledgerID: input.ledgerID,
                operation: .insert,
                payloadJSON: encodeSyncPayload(settlement),
                nowMs: nowMs
            )

            for item in validated {
                let link = ReimbursementLink(
                    ledgerID: input.ledgerID,
                    settlementTransactionID: settlement.id,
                    expenseTransactionID: item.expense.id,
                    settledMinor: item.settledMinor,
                    createdBy: input.actorID,
                    updatedBy: input.actorID,
                    createdAt: nowMs,
                    updatedAt: nowMs
                )
                try link.insert(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .reimbursementLink,
                    entityID: link.id,
                    ledgerID: input.ledgerID,
                    operation: .insert,
                    payloadJSON: encodeSyncPayload(link),
                    nowMs: nowMs
                )

                var expense = item.expense
                expense.reimbursedMinor += item.settledMinor
                expense.reimbursementStatus = computeReimbursementStatus(
                    reimbursable: expense.reimbursableMinor,
                    reimbursed: expense.reimbursedMinor,
                    writtenOff: expense.writtenOffMinor,
                    refundOffset: item.refundOffsetTotal
                )
                expense.updatedBy = input.actorID
                expense.updatedAt = nowMs
                expense.syncVersion += 1
                try expense.update(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .transaction,
                    entityID: expense.id,
                    ledgerID: input.ledgerID,
                    operation: .update,
                    payloadJSON: encodeSyncPayload(expense),
                    nowMs: nowMs
                )
            }

            return settlement
        }
    }

    public func writeOffReimbursement(
        expenseID: UUID,
        amountMinor: Int64?,
        writtenOffAtMs: Int64,
        actorID: UUID
    ) throws -> Transaction {
        try database.writer.write { db in
            guard var expense = try Transaction
                .filter(Column("id") == expenseID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw TransactionValidationError.transactionNotFound(expenseID)
            }
            guard expense.kind == .expense, expense.reimbursableMinor > 0 else {
                throw TransactionValidationError.invalidReimbursementTarget(expenseID)
            }
            guard writtenOffAtMs >= expense.occurredAt else {
                throw TransactionValidationError.invalidWriteOffTimestamp(
                    writtenOffAtMs: writtenOffAtMs,
                    expenseOccurredAtMs: expense.occurredAt
                )
            }

            let refundTotals = try sumActiveRefunds(in: db, parentTransactionID: expense.id)
            let pending = max(
                0,
                expense.reimbursableMinor
                    - expense.reimbursedMinor
                    - expense.writtenOffMinor
                    - refundTotals.reimbursableOffsetMinor
            )

            let writeOff: Int64
            if let explicit = amountMinor {
                guard explicit > 0, explicit <= pending else {
                    throw TransactionValidationError.invalidWriteOffAmount(
                        requestedMinor: explicit,
                        pendingMinor: pending
                    )
                }
                writeOff = explicit
            } else {
                guard pending > 0 else {
                    throw TransactionValidationError.invalidWriteOffAmount(
                        requestedMinor: 0,
                        pendingMinor: pending
                    )
                }
                writeOff = pending
            }

            let (newWrittenOff, overflow) = expense.writtenOffMinor.addingReportingOverflow(writeOff)
            guard !overflow else {
                throw TransactionValidationError.invalidAmount
            }

            let nowMs = currentTimestampMs()
            expense.writtenOffMinor = newWrittenOff
            // AccountRepository CTE filters write-offs by a single written_off_at column; keep it monotonic.
            expense.writtenOffAt = max(expense.writtenOffAt ?? writtenOffAtMs, writtenOffAtMs)
            expense.reimbursementStatus = computeReimbursementStatus(
                reimbursable: expense.reimbursableMinor,
                reimbursed: expense.reimbursedMinor,
                writtenOff: newWrittenOff,
                refundOffset: refundTotals.reimbursableOffsetMinor
            )
            expense.updatedBy = actorID
            expense.updatedAt = nowMs
            expense.syncVersion += 1
            try expense.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: expense.id,
                ledgerID: expense.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(expense),
                nowMs: nowMs
            )
            return expense
        }
    }

    public func softDeleteTransaction(id: UUID, actorID: UUID) throws {
        try database.writer.write { db in
            guard var tx = try Transaction
                .filter(Column("id") == id.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw TransactionValidationError.transactionNotFound(id)
            }

            let nowMs = currentTimestampMs()

            switch tx.kind {
            case .expense:
                let activeRefundCount = try Transaction
                    .filter(
                        Column("parent_transaction_id") == tx.id.uuidString
                            && Column("kind") == TransactionKind.refund.rawValue
                            && Column("deleted_at") == nil
                    )
                    .fetchCount(db)
                let activeLinkCount = try ReimbursementLink
                    .filter(
                        Column("expense_transaction_id") == tx.id.uuidString
                            && Column("deleted_at") == nil
                    )
                    .fetchCount(db)
                guard activeRefundCount == 0, activeLinkCount == 0 else {
                    throw TransactionValidationError.cannotDeleteReferencedExpense(tx.id)
                }

                let activeSplits = try TransactionSplit
                    .filter(Column("transaction_id") == tx.id.uuidString && Column("deleted_at") == nil)
                    .fetchAll(db)
                for var split in activeSplits {
                    split.deletedAt = nowMs
                    split.updatedBy = actorID
                    split.updatedAt = nowMs
                    split.syncVersion += 1
                    try split.update(db)
                    try SyncOutboxWriter.record(
                        db,
                        entityType: .transactionSplit,
                        entityID: split.id,
                        ledgerID: split.ledgerID,
                        operation: .delete,
                        payloadJSON: encodeSyncPayload(split),
                        nowMs: nowMs
                    )
                }

            case .refund:
                tx.deletedAt = nowMs
                tx.updatedBy = actorID
                tx.updatedAt = nowMs
                tx.syncVersion += 1
                try tx.update(db)
                try SyncOutboxWriter.record(
                    db,
                    entityType: .transaction,
                    entityID: tx.id,
                    ledgerID: tx.ledgerID,
                    operation: .delete,
                    payloadJSON: encodeSyncPayload(tx),
                    nowMs: nowMs
                )

                if let parentID = tx.parentTransactionID,
                   var parent = try Transaction
                    .filter(Column("id") == parentID.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db) {
                    let remainingRefunds = try sumActiveRefunds(in: db, parentTransactionID: parent.id)
                    let updatedStatus = computeReimbursementStatus(
                        reimbursable: parent.reimbursableMinor,
                        reimbursed: parent.reimbursedMinor,
                        writtenOff: parent.writtenOffMinor,
                        refundOffset: remainingRefunds.reimbursableOffsetMinor
                    )
                    if parent.reimbursementStatus != updatedStatus {
                        parent.reimbursementStatus = updatedStatus
                        parent.updatedBy = actorID
                        parent.updatedAt = nowMs
                        parent.syncVersion += 1
                        try parent.update(db)
                        try SyncOutboxWriter.record(
                            db,
                            entityType: .transaction,
                            entityID: parent.id,
                            ledgerID: parent.ledgerID,
                            operation: .update,
                            payloadJSON: encodeSyncPayload(parent),
                            nowMs: nowMs
                        )
                    }
                }
                return

            case .reimbursementSettlement:
                let activeLinks = try ReimbursementLink
                    .filter(
                        Column("settlement_transaction_id") == tx.id.uuidString
                            && Column("deleted_at") == nil
                    )
                    .fetchAll(db)
                var reversedByExpense: [UUID: Int64] = [:]
                for var link in activeLinks {
                    reversedByExpense[link.expenseTransactionID, default: 0] += link.settledMinor
                    link.deletedAt = nowMs
                    link.updatedBy = actorID
                    link.updatedAt = nowMs
                    link.syncVersion += 1
                    try link.update(db)
                    try SyncOutboxWriter.record(
                        db,
                        entityType: .reimbursementLink,
                        entityID: link.id,
                        ledgerID: link.ledgerID,
                        operation: .delete,
                        payloadJSON: encodeSyncPayload(link),
                        nowMs: nowMs
                    )
                }

                for (expenseID, reversedMinor) in reversedByExpense {
                    guard var expense = try Transaction
                        .filter(Column("id") == expenseID.uuidString && Column("deleted_at") == nil)
                        .fetchOne(db) else {
                        continue
                    }
                    let refundTotals = try sumActiveRefunds(in: db, parentTransactionID: expense.id)
                    expense.reimbursedMinor = max(0, expense.reimbursedMinor - reversedMinor)
                    expense.reimbursementStatus = computeReimbursementStatus(
                        reimbursable: expense.reimbursableMinor,
                        reimbursed: expense.reimbursedMinor,
                        writtenOff: expense.writtenOffMinor,
                        refundOffset: refundTotals.reimbursableOffsetMinor
                    )
                    expense.updatedBy = actorID
                    expense.updatedAt = nowMs
                    expense.syncVersion += 1
                    try expense.update(db)
                    try SyncOutboxWriter.record(
                        db,
                        entityType: .transaction,
                        entityID: expense.id,
                        ledgerID: expense.ledgerID,
                        operation: .update,
                        payloadJSON: encodeSyncPayload(expense),
                        nowMs: nowMs
                    )
                }

            case .income, .transfer, .salaryCredit, .balanceAdjustment:
                break
            }

            tx.deletedAt = nowMs
            tx.updatedBy = actorID
            tx.updatedAt = nowMs
            tx.syncVersion += 1
            try tx.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: tx.id,
                ledgerID: tx.ledgerID,
                operation: .delete,
                payloadJSON: encodeSyncPayload(tx),
                nowMs: nowMs
            )
        }
    }

    public func fetchLedgerTransactions(
        ledgerID: UUID,
        fromMs: Int64?,
        toMs: Int64?
    ) throws -> [TransactionDetail] {
        try database.reader.read { db in
            var request = Transaction
                .filter(Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
            if let fromMs {
                request = request.filter(Column("occurred_at") >= fromMs)
            }
            if let toMs {
                request = request.filter(Column("occurred_at") <= toMs)
            }
            let transactions = try request
                .order(Column("occurred_at").desc, Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
            guard !transactions.isEmpty else { return [] }

            let parentIDsSQL = """
                SELECT id FROM transactions
                WHERE ledger_id = :ledgerID
                  AND deleted_at IS NULL
                  AND (:fromMs IS NULL OR occurred_at >= :fromMs)
                  AND (:toMs IS NULL OR occurred_at <= :toMs)
                """
            let filterArgs: StatementArguments = [
                "ledgerID": ledgerID.uuidString,
                "fromMs": fromMs,
                "toMs": toMs
            ]

            return try hydrateTransactionDetails(
                in: db,
                ledgerID: ledgerID,
                transactions: transactions,
                parentIDsSQL: parentIDsSQL,
                filterArgs: filterArgs
            )
        }
    }

    public func fetchRecentExpenses(
        ledgerID: UUID,
        limit: Int = 30
    ) throws -> [TransactionDetail] {
        guard limit > 0 else { return [] }
        return try database.reader.read { db in
            let filterArgs: StatementArguments = [
                "ledgerID": ledgerID.uuidString,
                "limit": limit
            ]
            let transactions = try Transaction.fetchAll(
                db,
                sql: """
                SELECT * FROM transactions
                WHERE ledger_id = :ledgerID
                  AND deleted_at IS NULL
                  AND kind = 'expense'
                ORDER BY occurred_at DESC, created_at DESC, id ASC
                LIMIT :limit
                """,
                arguments: filterArgs
            )
            guard !transactions.isEmpty else { return [] }

            let parentIDsSQL = """
                SELECT id FROM transactions
                WHERE ledger_id = :ledgerID
                  AND deleted_at IS NULL
                  AND kind = 'expense'
                ORDER BY occurred_at DESC, created_at DESC, id ASC
                LIMIT :limit
                """

            return try hydrateTransactionDetails(
                in: db,
                ledgerID: ledgerID,
                transactions: transactions,
                parentIDsSQL: parentIDsSQL,
                filterArgs: filterArgs
            )
        }
    }

    private func hydrateTransactionDetails(
        in db: Database,
        ledgerID: UUID,
        transactions: [Transaction],
        parentIDsSQL: String,
        filterArgs: StatementArguments
    ) throws -> [TransactionDetail] {
        let splits = try TransactionSplit.fetchAll(
            db,
            sql: """
            SELECT * FROM transaction_splits
            WHERE ledger_id = :ledgerID
              AND deleted_at IS NULL
              AND transaction_id IN (\(parentIDsSQL))
            ORDER BY created_at ASC, id ASC
            """,
            arguments: filterArgs
        )
        let splitsByTx = Dictionary(grouping: splits, by: \.transactionID)

        // Fetch all active child refunds regardless of refund date window so net paid & pending stay exact.
        let refunds = try Transaction.fetchAll(
            db,
            sql: """
            SELECT * FROM transactions
            WHERE ledger_id = :ledgerID
              AND kind = 'refund'
              AND deleted_at IS NULL
              AND parent_transaction_id IN (\(parentIDsSQL))
            ORDER BY occurred_at ASC, created_at ASC, id ASC
            """,
            arguments: filterArgs
        )
        var refundsByParent: [UUID: [Transaction]] = [:]
        for refund in refunds {
            guard let parentID = refund.parentTransactionID else { continue }
            refundsByParent[parentID, default: []].append(refund)
        }

        let links = try ReimbursementLink.fetchAll(
            db,
            sql: """
            SELECT * FROM reimbursement_links
            WHERE ledger_id = :ledgerID
              AND deleted_at IS NULL
              AND (
                  expense_transaction_id IN (\(parentIDsSQL))
                  OR settlement_transaction_id IN (\(parentIDsSQL))
              )
            ORDER BY created_at ASC, id ASC
            """,
            arguments: filterArgs
        )
        var linksByTx: [UUID: [ReimbursementLink]] = [:]
        for link in links {
            linksByTx[link.expenseTransactionID, default: []].append(link)
            if link.settlementTransactionID != link.expenseTransactionID {
                linksByTx[link.settlementTransactionID, default: []].append(link)
            }
        }

        return transactions.map { tx in
            TransactionDetail(
                transaction: tx,
                splits: splitsByTx[tx.id] ?? [],
                refunds: refundsByParent[tx.id] ?? [],
                reimbursementLinks: linksByTx[tx.id] ?? []
            )
        }
    }

    public func listPendingReimbursements(ledgerID: UUID) throws -> [PendingReimbursementItem] {
        try database.reader.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT t.*,
                       COALESCE(r.offset_minor, 0) AS refund_offset_minor
                FROM transactions t
                LEFT JOIN (
                    SELECT parent_transaction_id,
                           SUM(refund_reimbursable_offset_minor) AS offset_minor
                    FROM transactions
                    WHERE ledger_id = :ledgerID
                      AND kind = 'refund'
                      AND deleted_at IS NULL
                    GROUP BY parent_transaction_id
                ) r ON r.parent_transaction_id = t.id
                WHERE t.ledger_id = :ledgerID
                  AND t.kind = 'expense'
                  AND t.deleted_at IS NULL
                  AND t.reimbursable_minor > 0
                  AND (t.reimbursable_minor - t.reimbursed_minor - t.written_off_minor - COALESCE(r.offset_minor, 0)) > 0
                ORDER BY t.occurred_at ASC, t.created_at ASC, t.id ASC
                """,
                arguments: ["ledgerID": ledgerID.uuidString]
            )
            return try rows.map { row in
                let expense = try Transaction(row: row)
                let refundOffset: Int64 = row["refund_offset_minor"]
                let pending = expense.reimbursableMinor
                    - expense.reimbursedMinor
                    - expense.writtenOffMinor
                    - refundOffset
                return PendingReimbursementItem(
                    expense: expense,
                    refundReimbursableOffsetMinor: refundOffset,
                    pendingMinor: pending
                )
            }
        }
    }

    // MARK: - Helpers

    private struct RefundTotals {
        let amountMinor: Int64
        let reimbursableOffsetMinor: Int64
    }

    private func ensureLedgerExists(in db: Database, ledgerID: UUID) throws {
        let exists = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM ledgers WHERE id = ? AND deleted_at IS NULL)",
            arguments: [ledgerID.uuidString]
        ) ?? false
        guard exists else {
            throw TransactionValidationError.ledgerNotFound(ledgerID)
        }
    }

    private func fetchActiveAccount(in db: Database, ledgerID: UUID, accountID: UUID) throws -> Account {
        guard let account = try Account
            .filter(Column("id") == accountID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw TransactionValidationError.accountNotFound(accountID)
        }
        guard account.ledgerID == ledgerID else {
            throw TransactionValidationError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: accountID
            )
        }
        guard account.type != .receivable else {
            throw TransactionValidationError.receivableAccountNotAllowed(accountID: accountID)
        }
        return account
    }

    private func fetchActiveCategory(
        in db: Database,
        ledgerID: UUID,
        categoryID: UUID,
        expectedDirection: CategoryDirection
    ) throws -> LedgerCore.Category {
        guard let category = try LedgerCore.Category
            .filter(Column("id") == categoryID.uuidString && Column("deleted_at") == nil)
            .fetchOne(db) else {
            throw TransactionValidationError.categoryNotFound(categoryID)
        }
        guard category.ledgerID == ledgerID else {
            throw TransactionValidationError.crossLedgerReference(
                expectedLedgerID: ledgerID,
                entityID: categoryID
            )
        }
        guard category.direction == expectedDirection else {
            throw TransactionValidationError.categoryDirectionMismatch(
                categoryID: categoryID,
                expected: expectedDirection
            )
        }
        return category
    }

    private func sumActiveRefunds(in db: Database, parentTransactionID: UUID) throws -> RefundTotals {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(amount_minor), 0) AS amount_total,
                   COALESCE(SUM(refund_reimbursable_offset_minor), 0) AS offset_total
            FROM transactions
            WHERE parent_transaction_id = ?
              AND kind = 'refund'
              AND deleted_at IS NULL
            """,
            arguments: [parentTransactionID.uuidString]
        )
        return RefundTotals(
            amountMinor: row?["amount_total"] ?? 0,
            reimbursableOffsetMinor: row?["offset_total"] ?? 0
        )
    }

    private func sumActiveSplitRefunds(in db: Database, parentSplitID: UUID) throws -> RefundTotals {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(amount_minor), 0) AS amount_total,
                   COALESCE(SUM(refund_reimbursable_offset_minor), 0) AS offset_total
            FROM transactions
            WHERE parent_split_id = ?
              AND kind = 'refund'
              AND deleted_at IS NULL
            """,
            arguments: [parentSplitID.uuidString]
        )
        return RefundTotals(
            amountMinor: row?["amount_total"] ?? 0,
            reimbursableOffsetMinor: row?["offset_total"] ?? 0
        )
    }

    private func computeReimbursementStatus(
        reimbursable: Int64,
        reimbursed: Int64,
        writtenOff: Int64,
        refundOffset: Int64
    ) -> ReimbursementStatus {
        guard reimbursable > 0 else { return .none }
        let settledTotal = reimbursed + writtenOff + refundOffset
        if settledTotal < reimbursable {
            return (reimbursed > 0 || writtenOff > 0) ? .partial : .pending
        }
        return writtenOff > 0 ? .writtenOff : .settled
    }
}
