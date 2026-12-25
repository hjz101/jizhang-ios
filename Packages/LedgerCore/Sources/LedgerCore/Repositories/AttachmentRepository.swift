import Foundation
import GRDB

/// Device-local transaction image attachments metadata. Intentionally NEVER written to `sync_outbox`.
public struct AttachmentRepository: Sendable {
    public static let maxAttachmentsPerTransaction = 3
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    @discardableResult
    public func addAttachment(
        ledgerID: UUID,
        transactionID: UUID,
        fileName: String,
        mimeType: String = "image/jpeg",
        byteSize: Int64,
        nowMs: Int64? = nil
    ) throws -> TransactionAttachment {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else {
            throw AttachmentRepositoryError.invalidFileName
        }
        let effectiveNow = nowMs ?? currentTimestampMs()

        return try database.writer.write { db in
            let existingCount = try TransactionAttachment
                .filter(Column("transaction_id") == transactionID.uuidString)
                .fetchCount(db)
            guard existingCount < Self.maxAttachmentsPerTransaction else {
                throw AttachmentRepositoryError.limitExceeded(maxAllowed: Self.maxAttachmentsPerTransaction)
            }
            let attachment = TransactionAttachment(
                ledgerID: ledgerID,
                transactionID: transactionID,
                fileName: trimmed,
                mimeType: mimeType,
                byteSize: max(0, byteSize),
                createdAt: effectiveNow
            )
            try attachment.insert(db)
            return attachment
        }
    }

    public func listAttachments(transactionID: UUID) throws -> [TransactionAttachment] {
        try database.reader.read { db in
            try TransactionAttachment
                .filter(Column("transaction_id") == transactionID.uuidString)
                .order(Column("created_at").asc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func attachmentCounts(for transactionIDs: [UUID]) throws -> [UUID: Int] {
        guard !transactionIDs.isEmpty else { return [:] }
        let idStrings = transactionIDs.map(\.uuidString)
        return try database.reader.read { db in
            let placeholders = Array(repeating: "?", count: idStrings.count).joined(separator: ", ")
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT transaction_id, COUNT(*) AS cnt
                FROM transaction_attachments
                WHERE transaction_id IN (\(placeholders))
                GROUP BY transaction_id
                """,
                arguments: StatementArguments(idStrings)
            )
            var result: [UUID: Int] = [:]
            for row in rows {
                if let raw: String = row["transaction_id"],
                   let uuid = UUID(uuidString: raw) {
                    result[uuid] = row["cnt"] ?? 0
                }
            }
            return result
        }
    }

    @discardableResult
    public func deleteAttachment(id: UUID) throws -> TransactionAttachment {
        try database.writer.write { db in
            guard let attachment = try TransactionAttachment
                .filter(Column("id") == id.uuidString)
                .fetchOne(db) else {
                throw AttachmentRepositoryError.attachmentNotFound(id)
            }
            try attachment.delete(db)
            return attachment
        }
    }
}
