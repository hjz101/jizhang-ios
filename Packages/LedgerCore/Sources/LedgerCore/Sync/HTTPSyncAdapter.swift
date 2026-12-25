import Foundation

/// Non-secret configuration for the opt-in HTTP/Cloudflare Workers sync relay.
/// Bearer token is stored separately in `SecretStore` (Keychain) and NEVER encoded here.
public struct CloudSyncConfiguration: Codable, Sendable, Equatable {
    public static let defaultValue = CloudSyncConfiguration()

    public var isEnabled: Bool
    public var baseURL: String
    public var roomCode: String
    public var deviceID: String
    /// Optional shared ledger UUID copied from a partner invite so a second device can pull & join it.
    public var sharedLedgerID: String

    public init(
        isEnabled: Bool = false,
        baseURL: String = "",
        roomCode: String = "",
        deviceID: String = UUID().uuidString,
        sharedLedgerID: String = ""
    ) {
        self.isEnabled = isEnabled
        self.baseURL = baseURL
        self.roomCode = roomCode
        self.deviceID = deviceID
        self.sharedLedgerID = sharedLedgerID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        self.roomCode = try container.decodeIfPresent(String.self, forKey: .roomCode) ?? ""
        self.deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID) ?? UUID().uuidString
        self.sharedLedgerID = try container.decodeIfPresent(String.self, forKey: .sharedLedgerID) ?? ""
    }
}

public enum HTTPSyncError: Error, LocalizedError, Sendable, Equatable {
    case disabled
    case invalidEndpointURL
    case missingRoomCode
    case missingAuthToken
    case httpStatus(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .disabled:
            "云端同步未开启。"
        case .invalidEndpointURL:
            "同步服务地址无效（仅允许 HTTPS 或局域网/本机 HTTP）。"
        case .missingRoomCode:
            "请填写同步空间 / 共享邀请码。"
        case .missingAuthToken:
            "公网同步地址必须配置访问令牌（Token）。"
        case .httpStatus(let code, let body):
            "同步服务返回 HTTP \(code)：\(body)"
        case .invalidResponse:
            "同步服务返回的数据格式无法解析。"
        }
    }
}

/// Real bidirectional HTTP SyncAdapter compatible with the bundled Cloudflare Workers + D1 relay.
public struct HTTPSyncAdapter: SyncAdapter {
    public let adapterID: String = "http_cloud_relay"

    private let configuration: CloudSyncConfiguration
    private let secretStore: any SecretStore
    private let httpTransport: any HTTPTransport
    private static let requestTimeoutSeconds: TimeInterval = 20

    private struct PushRequestBody: Encodable {
        let roomCode: String
        let ledgerID: String
        let deviceID: String
        let changes: [OutboxChange]

        enum CodingKeys: String, CodingKey {
            case roomCode = "room_code"
            case ledgerID = "ledger_id"
            case deviceID = "device_id"
            case changes
        }
    }

    private struct PushResponseBody: Decodable {
        let acknowledgedChangeIDs: [UUID]
        let newCursor: String?

        enum CodingKeys: String, CodingKey {
            case acknowledgedChangeIDs = "acknowledged_change_ids"
            case newCursor = "new_cursor"
        }
    }

    private struct PullRequestBody: Encodable {
        let roomCode: String
        let ledgerID: String
        let deviceID: String
        let sinceCursor: String?

        enum CodingKeys: String, CodingKey {
            case roomCode = "room_code"
            case ledgerID = "ledger_id"
            case deviceID = "device_id"
            case sinceCursor = "since_cursor"
        }
    }

    private struct PullResponseBody: Decodable {
        let remoteChanges: [OutboxChange]
        let nextCursor: String?

        enum CodingKeys: String, CodingKey {
            case remoteChanges = "remote_changes"
            case nextCursor = "next_cursor"
        }
    }

    public init(
        configuration: CloudSyncConfiguration,
        secretStore: any SecretStore,
        httpTransport: any HTTPTransport
    ) {
        self.configuration = configuration
        self.secretStore = secretStore
        self.httpTransport = httpTransport
    }

    public func push(ledgerID: UUID, changes: [OutboxChange]) async throws -> SyncPushResult {
        guard configuration.isEnabled else {
            throw HTTPSyncError.disabled
        }
        guard !changes.isEmpty else {
            return SyncPushResult(acknowledgedChangeIDs: [], newCursor: nil)
        }
        let (endpoint, token, room) = try resolveEndpointAndAuth(path: "/v1/sync/push")
        let body = PushRequestBody(
            roomCode: room,
            ledgerID: ledgerID.uuidString,
            deviceID: configuration.deviceID,
            changes: changes
        )
        let data = try await sendJSON(to: endpoint, token: token, roomCode: room, body: body)
        guard let decoded = try? JSONDecoder().decode(PushResponseBody.self, from: data) else {
            throw HTTPSyncError.invalidResponse
        }
        return SyncPushResult(
            acknowledgedChangeIDs: decoded.acknowledgedChangeIDs,
            newCursor: decoded.newCursor
        )
    }

    public func pull(ledgerID: UUID, since cursor: String?) async throws -> SyncPullResult {
        guard configuration.isEnabled else {
            throw HTTPSyncError.disabled
        }
        let (endpoint, token, room) = try resolveEndpointAndAuth(path: "/v1/sync/pull")
        let body = PullRequestBody(
            roomCode: room,
            ledgerID: ledgerID.uuidString,
            deviceID: configuration.deviceID,
            sinceCursor: cursor
        )
        let data = try await sendJSON(to: endpoint, token: token, roomCode: room, body: body)
        guard let decoded = try? JSONDecoder().decode(PullResponseBody.self, from: data) else {
            throw HTTPSyncError.invalidResponse
        }
        return SyncPullResult(
            remoteChanges: decoded.remoteChanges,
            nextCursor: decoded.nextCursor
        )
    }

    public func healthCheck() async throws -> String {
        let (endpoint, token, _) = try resolveEndpointAndAuth(path: "/health", requireRoom: false, requireEnabled: false)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await httpTransport.send(request)
        guard (200...299).contains(response.statusCode) else {
            let preview = String(data: data.prefix(160), encoding: .utf8) ?? ""
            throw HTTPSyncError.httpStatus(response.statusCode, preview)
        }
        return String(data: data.prefix(120), encoding: .utf8) ?? "OK"
    }

    private func resolveEndpointAndAuth(
        path: String,
        requireRoom: Bool = true,
        requireEnabled: Bool = true
    ) throws -> (url: URL, token: String, room: String) {
        if requireEnabled && !configuration.isEnabled {
            throw HTTPSyncError.disabled
        }
        let trimmedBase = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty,
              var comps = URLComponents(string: trimmedBase),
              comps.fragment == nil,
              comps.user == nil,
              comps.password == nil,
              let host = comps.host,
              !host.isEmpty else {
            throw HTTPSyncError.invalidEndpointURL
        }
        var basePath = comps.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        comps.path = basePath + path
        guard let url = comps.url, BYOKLLMParser.isAllowedEndpointURL(url) else {
            throw HTTPSyncError.invalidEndpointURL
        }

        let room = configuration.roomCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if requireRoom && room.isEmpty {
            throw HTTPSyncError.missingRoomCode
        }

        let token = ((try? secretStore.loadAPIKey()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocal = url.scheme?.lowercased() == "http"
        if token.isEmpty && !isLocal && requireRoom {
            throw HTTPSyncError.missingAuthToken
        }
        return (url, token, room)
    }

    private func sendJSON<T: Encodable>(
        to url: URL,
        token: String,
        roomCode: String,
        body: T
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.deviceID, forHTTPHeaderField: "X-Device-ID")
        request.setValue(roomCode, forHTTPHeaderField: "X-Room-Code")
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await httpTransport.send(request)
        guard (200...299).contains(response.statusCode) else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw HTTPSyncError.httpStatus(response.statusCode, preview)
        }
        return data
    }
}
