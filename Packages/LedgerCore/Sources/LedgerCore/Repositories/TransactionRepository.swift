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
            try createExpense(in: db, input)
        }
    }

    func createExpense(in db: Database, _ input: CreateExpenseInput) throws -> TransactionDetail {
        guard input.amountMinor > 0, input.reimbursableMinor >= 0 else {
            throw TransactionValidationError.invalidAmount
        }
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

        let (resolvedReimbursable, isSplit, validatedSplits) = try validateExpenseSplits(
            in: db,
            ledgerID: input.ledgerID,
            amountMinor: input.amountMinor,
            reimbursableMinor: input.reimbursableMinor,
            splits: input.splits
        )

        let nowMs = currentTimestampMs()
        let tx = Transaction(
            ledgerID: input.ledgerID,
            kind: .expense,
            amountMinor: input.amountMinor,
            currencyCode: account.currencyCode,
            originalAmountMinor: input.originalAmountMinor,
            originalCurrencyCode: input.originalCurrencyCode,
            occurredAt: input.occurredAtMs,
            accountID: account.id,
            categoryID: input.categoryID,
            merchant: input.merchant,
            note: input.note,
            spendIntent: input.spendIntent,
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

    public func createIncome(_ input: CreateIncomeInput) throws -> Transaction {
        guard input.amountMinor > 0 else {
            throw TransactionValidationError.invalidAmount
        }

        return try database.writer.write { db in
            try createIncome(in: db, input)
        }
    }

    func createIncome(in db: Database, _ input: CreateIncomeInput) throws -> Transaction {
        guard input.amountMinor > 0 else {
            throw TransactionValidationError.invalidAmount
        }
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
            originalAmountMinor: input.originalAmountMinor,
            originalCurrencyCode: input.originalCurrencyCode,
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
            try createTransfer(in: db, input)
        }
    }

    func createTransfer(in db: Database, _ input: CreateTransferInput) throws -> Transaction {
        guard input.amountMinor > 0, input.feeMinor >= 0 else {
            throw TransactionValidationError.invalidAmount
        }
        guard !input.amountMinor.addingReportingOverflow(input.feeMinor).overflow else {
            throw TransactionValidationError.invalidAmount
        }
        guard input.fromAccountID != input.toAccountID else {
            throw TransactionValidationError.invalidTransferAccounts
        }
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

    public func createRefund(_ input: CreateRefundInput) throws -> Transaction {
        guard input.amountMinor > 0 else {
            throw TransactionValidationError.invalidAmount
        }

        return try database.writer.write { db in
            try createRefund(in: db, input)
        }
    }

    func createRefund(in db: Database, _ input: CreateRefundInput) throws -> Transaction {
        guard input.amountMinor > 0 else {
            throw TransactionValidationError.invalidAmount
        }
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

            case .income:
                try db.execute(
                    sql: """
                    UPDATE work_logs
                    SET settled_transaction_id = NULL, updated_at = ?
                    WHERE settled_transaction_id = ?
                      AND deleted_at IS NULL
                    """,
                    arguments: [nowMs, tx.id.uuidString]
                )

            case .transfer, .salaryCredit, .balanceAdjustment:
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

    public func updateTransaction(_ input: UpdateTransactionInput) throws -> TransactionDetail {
        try database.writer.write { db in
            guard var tx = try Transaction
                .filter(Column("id") == input.transactionID.uuidString && Column("deleted_at") == nil)
                .fetchOne(db) else {
                throw TransactionValidationError.transactionNotFound(input.transactionID)
            }

            let nowMs = currentTimestampMs()

            switch tx.kind {
            case .salaryCredit, .reimbursementSettlement:
                throw TransactionValidationError.unsupportedEditKind(tx.kind)

            case .balanceAdjustment:
                // Only timing and note are editable so signedDeltaMinor integrity is preserved.
                tx.occurredAt = input.occurredAtMs
                tx.note = input.note

            case .expense:
                guard input.amountMinor > 0, input.reimbursableMinor >= 0 else {
                    throw TransactionValidationError.invalidAmount
                }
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
                let existingSplits = try TransactionSplit
                    .filter(Column("transaction_id") == tx.id.uuidString && Column("deleted_at") == nil)
                    .order(Column("created_at").asc, Column.rowID.asc)
                    .fetchAll(db)
                let isReferenced = activeRefundCount > 0 || activeLinkCount > 0 || tx.writtenOffMinor > 0 || tx.reimbursedMinor > 0

                if isReferenced {
                    let reimbursableMatches = input.reimbursableMinor == tx.reimbursableMinor
                        || (
                            !input.splits.isEmpty
                                && input.reimbursableMinor == 0
                                && existingSplits.reduce(0) { $0 + $1.reimbursableMinor } == tx.reimbursableMinor
                        )
                    guard input.amountMinor == tx.amountMinor,
                          input.accountID == tx.accountID,
                          reimbursableMatches,
                          splitsMatch(existingSplits, input.splits) else {
                        throw TransactionValidationError.cannotModifyAmountsOnReferencedExpense(tx.id)
                    }
                    if !tx.isSplit, input.categoryID != tx.categoryID {
                        if let categoryID = input.categoryID {
                            _ = try fetchActiveCategory(
                                in: db,
                                ledgerID: tx.ledgerID,
                                categoryID: categoryID,
                                expectedDirection: .expense
                            )
                        }
                        tx.categoryID = input.categoryID

                        let childRefunds = try Transaction
                            .filter(
                                Column("parent_transaction_id") == tx.id.uuidString
                                    && Column("parent_split_id") == nil
                                    && Column("ledger_id") == tx.ledgerID.uuidString
                                    && Column("kind") == TransactionKind.refund.rawValue
                                    && Column("deleted_at") == nil
                            )
                            .fetchAll(db)
                        for var refund in childRefunds where refund.categoryID != input.categoryID {
                            refund.categoryID = input.categoryID
                            refund.updatedBy = input.actorID
                            refund.updatedAt = nowMs
                            refund.syncVersion += 1
                            try refund.update(db)
                            try SyncOutboxWriter.record(
                                db,
                                entityType: .transaction,
                                entityID: refund.id,
                                ledgerID: refund.ledgerID,
                                operation: .update,
                                payloadJSON: encodeSyncPayload(refund),
                                nowMs: nowMs
                            )
                        }
                    }
                    tx.occurredAt = input.occurredAtMs
                    tx.merchant = input.merchant
                    tx.note = input.note
                    tx.spendIntent = input.spendIntent
                    if input.tagsJSON != nil { tx.tagsJSON = input.tagsJSON }
                } else {
                    let account = try fetchActiveAccount(in: db, ledgerID: tx.ledgerID, accountID: input.accountID)
                    let existingSplitCategoryIDs = Set(existingSplits.map(\.categoryID))
                    if let categoryID = input.categoryID,
                       categoryID != tx.categoryID,
                       !(!input.splits.isEmpty && existingSplitCategoryIDs.contains(categoryID)) {
                        _ = try fetchActiveCategory(
                            in: db,
                            ledgerID: tx.ledgerID,
                            categoryID: categoryID,
                            expectedDirection: .expense
                        )
                    }
                    let (resolvedReimbursable, isSplit, validatedSplits) = try validateExpenseSplits(
                        in: db,
                        ledgerID: tx.ledgerID,
                        amountMinor: input.amountMinor,
                        reimbursableMinor: input.reimbursableMinor,
                        splits: input.splits,
                        allowedInactiveCategoryIDs: existingSplitCategoryIDs
                    )

                    if !splitsMatch(existingSplits, validatedSplits) {
                        for var oldSplit in existingSplits {
                            oldSplit.deletedAt = nowMs
                            oldSplit.updatedBy = input.actorID
                            oldSplit.updatedAt = nowMs
                            oldSplit.syncVersion += 1
                            try oldSplit.update(db)
                            try SyncOutboxWriter.record(
                                db,
                                entityType: .transactionSplit,
                                entityID: oldSplit.id,
                                ledgerID: oldSplit.ledgerID,
                                operation: .delete,
                                payloadJSON: encodeSyncPayload(oldSplit),
                                nowMs: nowMs
                            )
                        }

                        for splitInput in validatedSplits {
                            let newSplit = TransactionSplit(
                                ledgerID: tx.ledgerID,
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
                            try newSplit.insert(db)
                            try SyncOutboxWriter.record(
                                db,
                                entityType: .transactionSplit,
                                entityID: newSplit.id,
                                ledgerID: newSplit.ledgerID,
                                operation: .insert,
                                payloadJSON: encodeSyncPayload(newSplit),
                                nowMs: nowMs
                            )
                        }
                    }

                    tx.amountMinor = input.amountMinor
                    tx.currencyCode = account.currencyCode
                    tx.originalAmountMinor = input.originalAmountMinor
                    tx.originalCurrencyCode = input.originalCurrencyCode
                    tx.occurredAt = input.occurredAtMs
                    tx.accountID = account.id
                    tx.categoryID = input.categoryID
                    tx.merchant = input.merchant
                    tx.note = input.note
                    tx.spendIntent = input.spendIntent
                    if input.tagsJSON != nil { tx.tagsJSON = input.tagsJSON }
                    tx.reimbursableMinor = resolvedReimbursable
                    tx.isSplit = isSplit
                    tx.reimbursementStatus = computeReimbursementStatus(
                        reimbursable: resolvedReimbursable,
                        reimbursed: tx.reimbursedMinor,
                        writtenOff: tx.writtenOffMinor,
                        refundOffset: 0
                    )
                }

            case .income:
                guard input.amountMinor > 0 else {
                    throw TransactionValidationError.invalidAmount
                }
                let settledWorkLogCount = try WorkLog
                    .filter(
                        Column("settled_transaction_id") == tx.id.uuidString
                            && Column("deleted_at") == nil
                    )
                    .fetchCount(db)
                if settledWorkLogCount > 0 {
                    guard input.amountMinor == tx.amountMinor,
                          input.accountID == tx.accountID else {
                        throw TransactionValidationError.cannotModifySettledWorkIncome(tx.id)
                    }
                }
                let account = try fetchActiveAccount(in: db, ledgerID: tx.ledgerID, accountID: input.accountID)
                if input.categoryID != tx.categoryID, let categoryID = input.categoryID {
                    _ = try fetchActiveCategory(
                        in: db,
                        ledgerID: tx.ledgerID,
                        categoryID: categoryID,
                        expectedDirection: .income
                    )
                }
                tx.amountMinor = input.amountMinor
                tx.currencyCode = account.currencyCode
                tx.occurredAt = input.occurredAtMs
                tx.accountID = account.id
                tx.categoryID = input.categoryID
                tx.merchant = input.merchant
                tx.note = input.note

            case .transfer:
                guard input.amountMinor > 0, input.feeMinor >= 0,
                      !input.amountMinor.addingReportingOverflow(input.feeMinor).overflow else {
                    throw TransactionValidationError.invalidAmount
                }
                guard let toAccountID = input.counterpartyAccountID, input.accountID != toAccountID else {
                    throw TransactionValidationError.invalidTransferAccounts
                }
                let fromAccount = try fetchActiveAccount(in: db, ledgerID: tx.ledgerID, accountID: input.accountID)
                let toAccount = try fetchActiveAccount(in: db, ledgerID: tx.ledgerID, accountID: toAccountID)
                tx.amountMinor = input.amountMinor
                tx.feeMinor = input.feeMinor
                tx.currencyCode = fromAccount.currencyCode
                tx.occurredAt = input.occurredAtMs
                tx.accountID = fromAccount.id
                tx.counterpartyAccountID = toAccount.id
                tx.note = input.note

            case .refund:
                guard input.amountMinor > 0 else {
                    throw TransactionValidationError.invalidAmount
                }
                let account = try fetchActiveAccount(in: db, ledgerID: tx.ledgerID, accountID: input.accountID)
                guard tx.refundReimbursableOffsetMinor <= input.amountMinor else {
                    throw TransactionValidationError.invalidReimbursableOffset(
                        requestedMinor: tx.refundReimbursableOffsetMinor,
                        maxAllowedMinor: input.amountMinor
                    )
                }
                // Skip over-refund cap when amount is unchanged or strictly reduced so confirmed over-refunds remain editable.
                if input.amountMinor > tx.amountMinor, let parentID = tx.parentTransactionID,
                   let parent = try Transaction
                    .filter(Column("id") == parentID.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db) {
                    let otherTotals = try sumActiveRefunds(in: db, parentTransactionID: parent.id, excludingID: tx.id)
                    let (newTotal, parentOverflow) = otherTotals.amountMinor.addingReportingOverflow(input.amountMinor)
                    guard !parentOverflow else {
                        throw TransactionValidationError.invalidAmount
                    }
                    if newTotal > parent.amountMinor && !input.allowOverRefund {
                        throw TransactionValidationError.overRefundRequiresConfirmation(
                            parentTransactionID: parent.id,
                            existingRefundMinor: otherTotals.amountMinor,
                            requestedMinor: input.amountMinor,
                            limitMinor: parent.amountMinor
                        )
                    }
                    if let splitID = tx.parentSplitID,
                       let split = try TransactionSplit
                        .filter(Column("id") == splitID.uuidString && Column("deleted_at") == nil)
                        .fetchOne(db) {
                        let otherSplitTotals = try sumActiveSplitRefunds(in: db, parentSplitID: split.id, excludingID: tx.id)
                        let (newSplitTotal, splitOverflow) = otherSplitTotals.amountMinor.addingReportingOverflow(input.amountMinor)
                        guard !splitOverflow else {
                            throw TransactionValidationError.invalidAmount
                        }
                        if newSplitTotal > split.amountMinor && !input.allowOverRefund {
                            throw TransactionValidationError.overRefundRequiresConfirmation(
                                parentTransactionID: parent.id,
                                existingRefundMinor: otherSplitTotals.amountMinor,
                                requestedMinor: input.amountMinor,
                                limitMinor: split.amountMinor
                            )
                        }
                    }
                }
                tx.amountMinor = input.amountMinor
                tx.currencyCode = account.currencyCode
                tx.occurredAt = input.occurredAtMs
                tx.accountID = account.id
                tx.note = input.note
            }

            tx.updatedBy = input.actorID
            tx.updatedAt = nowMs
            tx.syncVersion += 1
            try tx.update(db)
            try SyncOutboxWriter.record(
                db,
                entityType: .transaction,
                entityID: tx.id,
                ledgerID: tx.ledgerID,
                operation: .update,
                payloadJSON: encodeSyncPayload(tx),
                nowMs: nowMs
            )

            let details = try hydrateTransactionDetails(
                in: db,
                ledgerID: tx.ledgerID,
                transactions: [tx],
                parentIDsSQL: "SELECT :txID",
                filterArgs: [
                    "ledgerID": tx.ledgerID.uuidString,
                    "txID": tx.id.uuidString
                ]
            )
            return details[0]
        }
    }

    public func searchTransactions(
        ledgerID: UUID,
        filter: TransactionSearchFilter
    ) throws -> [TransactionDetail] {
        guard filter.limit > 0 else { return [] }
        return try database.reader.read { db in
            var clauses = [
                "t.ledger_id = :ledgerID",
                "t.deleted_at IS NULL"
            ]
            var argsDict: [String: (any DatabaseValueConvertible)?] = [
                "ledgerID": ledgerID.uuidString,
                "limit": filter.limit
            ]

            if let fromMs = filter.fromMs {
                clauses.append("t.occurred_at >= :fromMs")
                argsDict["fromMs"] = fromMs
            }
            if let toMs = filter.toMs {
                clauses.append("t.occurred_at <= :toMs")
                argsDict["toMs"] = toMs
            }
            if let kind = filter.kind {
                clauses.append("t.kind = :kind")
                argsDict["kind"] = kind.rawValue
            }
            if let spendIntent = filter.spendIntent {
                clauses.append("t.spend_intent = :spendIntent")
                argsDict["spendIntent"] = spendIntent.rawValue
            }
            if let accountID = filter.accountID {
                clauses.append("(t.account_id = :accountID OR t.counterparty_account_id = :accountID)")
                argsDict["accountID"] = accountID.uuidString
            }
            if let categoryID = filter.categoryID {
                clauses.append("""
                    (
                        t.category_id = :categoryID
                        OR EXISTS (
                            SELECT 1 FROM transaction_splits s
                            WHERE s.ledger_id = :ledgerID
                              AND s.transaction_id = t.id
                              AND s.deleted_at IS NULL
                              AND s.category_id = :categoryID
                        )
                    )
                    """)
                argsDict["categoryID"] = categoryID.uuidString
            }
            if let trimmedQuery = filter.query?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmedQuery.isEmpty {
                clauses.append("""
                    (
                        LOWER(COALESCE(t.merchant, '')) LIKE LOWER(:likePattern) ESCAPE '\\'
                        OR LOWER(COALESCE(t.note, '')) LIKE LOWER(:likePattern) ESCAPE '\\'
                        OR LOWER(COALESCE(t.tags_json, '')) LIKE LOWER(:likePattern) ESCAPE '\\'
                        OR EXISTS (
                            SELECT 1 FROM categories c
                            WHERE c.ledger_id = :ledgerID
                              AND c.id = t.category_id
                              AND LOWER(c.name) LIKE LOWER(:likePattern) ESCAPE '\\'
                        )
                        OR EXISTS (
                            SELECT 1 FROM transaction_splits s
                            LEFT JOIN categories sc
                              ON sc.ledger_id = :ledgerID
                             AND sc.id = s.category_id
                            WHERE s.ledger_id = :ledgerID
                              AND s.transaction_id = t.id
                              AND s.deleted_at IS NULL
                              AND (
                                  LOWER(COALESCE(s.note, '')) LIKE LOWER(:likePattern) ESCAPE '\\'
                                  OR LOWER(COALESCE(sc.name, '')) LIKE LOWER(:likePattern) ESCAPE '\\'
                              )
                        )
                    )
                    """)
                argsDict["likePattern"] = Self.escapedLikePattern(trimmedQuery)
            }

            if let rawTag = filter.tag, let cleanTag = TagCodec.normalize(rawTag) {
                clauses.append("LOWER(COALESCE(t.tags_json, '')) LIKE LOWER(:tagPattern) ESCAPE '\\'")
                argsDict["tagPattern"] = Self.escapedLikePattern("\"\(cleanTag)\"")
            }

            let whereSQL = clauses.joined(separator: " AND ")
            let filterArgs = StatementArguments(argsDict)
            let transactions = try Transaction.fetchAll(
                db,
                sql: """
                SELECT t.* FROM transactions t
                WHERE \(whereSQL)
                ORDER BY t.occurred_at DESC, t.created_at DESC, t.id ASC
                LIMIT :limit
                """,
                arguments: filterArgs
            )
            guard !transactions.isEmpty else { return [] }

            let parentIDsSQL = """
                SELECT t.id FROM transactions t
                WHERE \(whereSQL)
                ORDER BY t.occurred_at DESC, t.created_at DESC, t.id ASC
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

    public func recentMerchantSuggestions(
        ledgerID: UUID,
        categoryID: UUID? = nil,
        limit: Int = 8
    ) throws -> [String] {
        guard limit > 0 else { return [] }
        let cutoffMs = currentTimestampMs() - 60 * 24 * 60 * 60 * 1000
        return try database.reader.read { db in
            var sql = """
                SELECT TRIM(merchant) AS clean_merchant, COUNT(*) AS freq, MAX(occurred_at) AS last_used
                FROM transactions
                WHERE ledger_id = ?
                  AND deleted_at IS NULL
                  AND kind IN ('expense', 'income')
                  AND merchant IS NOT NULL
                  AND TRIM(merchant) != ''
                  AND occurred_at >= ?
                """
            var args: [any DatabaseValueConvertible] = [ledgerID.uuidString, cutoffMs]
            if let categoryID {
                sql += " AND category_id = ?"
                args.append(categoryID.uuidString)
            }
            sql += """
                 GROUP BY clean_merchant
                 ORDER BY freq DESC, last_used DESC
                 LIMIT ?
                """
            args.append(limit)
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return rows.compactMap { row in
                let value: String? = row["clean_merchant"]
                return value?.isEmpty == false ? value : nil
            }
        }
    }

    public func distinctTags(ledgerID: UUID) throws -> [String] {
        try database.reader.read { db in
            let rows = try String.fetchAll(
                db,
                sql: """
                SELECT tags_json FROM transactions
                WHERE ledger_id = ?
                  AND deleted_at IS NULL
                  AND tags_json IS NOT NULL
                  AND tags_json != ''
                """,
                arguments: [ledgerID.uuidString]
            )
            var counts: [String: Int] = [:]
            for json in rows {
                for tag in TagCodec.decode(json) {
                    counts[tag, default: 0] += 1
                }
            }
            return counts.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }.map(\.key)
        }
    }

    /// Batch-updates category, spend intent, and/or appends a `#tag` across selected transactions atomically.
    @discardableResult
    public func batchUpdate(
        transactionIDs: [UUID],
        ledgerID: UUID,
        categoryID: UUID? = nil,
        spendIntent: SpendIntent? = nil,
        appendTag: String? = nil,
        actorID: UUID
    ) throws -> Int {
        guard !transactionIDs.isEmpty else { return 0 }
        let normalizedTag = appendTag.flatMap(TagCodec.normalize)
        guard categoryID != nil || spendIntent != nil || normalizedTag != nil else { return 0 }

        return try database.writer.write { db in
            var targetCategory: LedgerCore.Category?
            if let categoryID {
                targetCategory = try LedgerCore.Category
                    .filter(Column("id") == categoryID.uuidString && Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db)
            }

            let nowMs = currentTimestampMs()
            var updatedCount = 0

            for txID in Set(transactionIDs) {
                guard var tx = try Transaction
                    .filter(Column("id") == txID.uuidString && Column("ledger_id") == ledgerID.uuidString && Column("deleted_at") == nil)
                    .fetchOne(db) else {
                    continue
                }

                var didChange = false
                if let cat = targetCategory, !tx.isSplit {
                    if (cat.direction == .expense && tx.kind == .expense)
                        || (cat.direction == .income && tx.kind == .income) {
                        if tx.categoryID != cat.id {
                            tx.categoryID = cat.id
                            didChange = true
                        }
                    }
                }
                if let spendIntent, tx.kind == .expense, tx.spendIntent != spendIntent {
                    tx.spendIntent = spendIntent
                    didChange = true
                }
                if let tag = normalizedTag {
                    var existing = tx.decodedTags
                    if !existing.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                        existing.append(tag)
                        tx.tagsJSON = TagCodec.encode(existing)
                        didChange = true
                    }
                }

                if didChange {
                    tx.updatedBy = actorID
                    tx.updatedAt = nowMs
                    tx.syncVersion += 1
                    try tx.update(db)
                    try SyncOutboxWriter.record(
                        db,
                        entityType: .transaction,
                        entityID: tx.id,
                        ledgerID: tx.ledgerID,
                        operation: .update,
                        payloadJSON: encodeSyncPayload(tx),
                        nowMs: nowMs
                    )
                    updatedCount += 1
                }
            }
            return updatedCount
        }
    }

    /// Soft-deletes each selected transaction, gracefully skipping referenced expenses that cannot be deleted directly.
    @discardableResult
    public func batchSoftDelete(transactionIDs: [UUID], actorID: UUID) throws -> BatchDeleteResult {
        var deleted = 0
        var skipped = 0
        for id in Set(transactionIDs) {
            do {
                try softDeleteTransaction(id: id, actorID: actorID)
                deleted += 1
            } catch {
                skipped += 1
            }
        }
        return BatchDeleteResult(deletedCount: deleted, skippedCount: skipped)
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
            ORDER BY created_at ASC, rowid ASC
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
            ORDER BY created_at ASC, rowid ASC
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

    private func validateExpenseSplits(
        in db: Database,
        ledgerID: UUID,
        amountMinor: Int64,
        reimbursableMinor: Int64,
        splits: [SplitInput],
        allowedInactiveCategoryIDs: Set<UUID> = []
    ) throws -> (resolvedReimbursable: Int64, isSplit: Bool, validatedSplits: [SplitInput]) {
        if splits.isEmpty {
            guard reimbursableMinor <= amountMinor else {
                throw TransactionValidationError.reimbursableExceedsAmount(
                    amountMinor: amountMinor,
                    reimbursableMinor: reimbursableMinor
                )
            }
            return (reimbursableMinor, false, [])
        }

        var amountSum: Int64 = 0
        var reimbursableSum: Int64 = 0
        var validatedSplits: [SplitInput] = []
        validatedSplits.reserveCapacity(splits.count)
        for split in splits {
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
            if !allowedInactiveCategoryIDs.contains(split.categoryID) {
                _ = try fetchActiveCategory(
                    in: db,
                    ledgerID: ledgerID,
                    categoryID: split.categoryID,
                    expectedDirection: .expense
                )
            }
            let (nextAmount, amountOverflow) = amountSum.addingReportingOverflow(split.amountMinor)
            let (nextReimbursable, reimbOverflow) = reimbursableSum.addingReportingOverflow(split.reimbursableMinor)
            guard !amountOverflow, !reimbOverflow else {
                throw TransactionValidationError.invalidAmount
            }
            amountSum = nextAmount
            reimbursableSum = nextReimbursable
            validatedSplits.append(split)
        }
        guard amountSum == amountMinor else {
            throw TransactionValidationError.splitSumMismatch(
                expected: amountMinor,
                actual: amountSum
            )
        }
        guard reimbursableMinor == 0 || reimbursableMinor == reimbursableSum else {
            throw TransactionValidationError.splitReimbursableSumMismatch(
                expected: reimbursableSum,
                actual: reimbursableMinor
            )
        }
        return (reimbursableSum, true, validatedSplits)
    }

    private func splitsMatch(_ existing: [TransactionSplit], _ inputs: [SplitInput]) -> Bool {
        guard existing.count == inputs.count else { return false }
        for (old, new) in zip(existing, inputs) {
            guard old.categoryID == new.categoryID,
                  old.amountMinor == new.amountMinor,
                  old.reimbursableMinor == new.reimbursableMinor,
                  old.note == new.note else {
                return false
            }
        }
        return true
    }

    private static func escapedLikePattern(_ raw: String) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    private func sumActiveRefunds(
        in db: Database,
        parentTransactionID: UUID,
        excludingID: UUID? = nil
    ) throws -> RefundTotals {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(amount_minor), 0) AS amount_total,
                   COALESCE(SUM(refund_reimbursable_offset_minor), 0) AS offset_total
            FROM transactions
            WHERE parent_transaction_id = ?
              AND kind = 'refund'
              AND deleted_at IS NULL
              AND (? IS NULL OR id != ?)
            """,
            arguments: [parentTransactionID.uuidString, excludingID?.uuidString, excludingID?.uuidString]
        )
        return RefundTotals(
            amountMinor: row?["amount_total"] ?? 0,
            reimbursableOffsetMinor: row?["offset_total"] ?? 0
        )
    }

    private func sumActiveSplitRefunds(
        in db: Database,
        parentSplitID: UUID,
        excludingID: UUID? = nil
    ) throws -> RefundTotals {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT COALESCE(SUM(amount_minor), 0) AS amount_total,
                   COALESCE(SUM(refund_reimbursable_offset_minor), 0) AS offset_total
            FROM transactions
            WHERE parent_split_id = ?
              AND kind = 'refund'
              AND deleted_at IS NULL
              AND (? IS NULL OR id != ?)
            """,
            arguments: [parentSplitID.uuidString, excludingID?.uuidString, excludingID?.uuidString]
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
