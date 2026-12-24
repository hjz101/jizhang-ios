import Foundation
import GRDB

/// Compile-time allowlist of ledger-scoped entities permitted in `sync_outbox`.
/// Private/device-local tables (`salary_profiles`, `salary_records`, `import_batches`,
/// `merchant_category_rules`, `sync_cursors`, `sync_conflicts`) are intentionally excluded.
public enum SyncableEntityType: String, Codable, Sendable, CaseIterable {
    case ledger
    case ledgerMember = "ledger_member"
    case account
    case category
    case transaction
    case transactionSplit = "transaction_split"
    case reimbursementLink = "reimbursement_link"
    case budget
    case recurringRule = "recurring_rule"
}

public enum SyncOperation: String, Codable, Sendable {
    case insert
    case update
    case delete
    case upsert
}

public enum SyncOutboxWriter {
    public static func record(
        _ db: Database,
        entityType: SyncableEntityType,
        entityID: UUID,
        ledgerID: UUID,
        operation: SyncOperation,
        payloadJSON: String,
        nowMs: Int64
    ) throws {
        try db.execute(
            sql: """
            INSERT INTO sync_outbox (
                id, ledger_id, entity_type, entity_id, operation, payload_json, created_at, attempt_count
            ) VALUES (?, ?, ?, ?, ?, ?, ?, 0)
            """,
            arguments: [
                UUID().uuidString,
                ledgerID.uuidString,
                entityType.rawValue,
                entityID.uuidString,
                operation.rawValue,
                payloadJSON,
                nowMs
            ]
        )
    }
}
