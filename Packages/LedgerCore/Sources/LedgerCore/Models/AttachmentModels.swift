import Foundation
import GRDB

public struct TransactionAttachment: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable, Identifiable {
    public static let databaseTableName = "transaction_attachments"

    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    public var id: UUID
    public var ledgerID: UUID
    public var transactionID: UUID
    public var fileName: String
    public var mimeType: String
    public var byteSize: Int64
    public var createdAt: Int64

    public init(
        id: UUID = UUID(),
        ledgerID: UUID,
        transactionID: UUID,
        fileName: String,
        mimeType: String = "image/jpeg",
        byteSize: Int64,
        createdAt: Int64
    ) {
        self.id = id
        self.ledgerID = ledgerID
        self.transactionID = transactionID
        self.fileName = fileName
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ledgerID = "ledger_id"
        case transactionID = "transaction_id"
        case fileName = "file_name"
        case mimeType = "mime_type"
        case byteSize = "byte_size"
        case createdAt = "created_at"
    }
}

public enum AttachmentRepositoryError: Error, Sendable, Equatable {
    case invalidFileName
    case limitExceeded(maxAllowed: Int)
    case attachmentNotFound(UUID)
}
