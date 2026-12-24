import Foundation

/// Opt-in Tier 2 OpenAI-compatible parser with Keychain-backed secret lookup and strict transport guards.
public struct BYOKLLMParser: Sendable {
    private static let requestTimeoutSeconds: TimeInterval = 15

    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }

        let model: String
        let temperature: Double
        let messages: [Message]
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }

            let message: Message
        }

        let choices: [Choice]
    }

    private let configuration: BYOKConfiguration
    private let secretStore: any SecretStore
    private let httpTransport: any HTTPTransport

    public init(
        configuration: BYOKConfiguration,
        secretStore: any SecretStore,
        httpTransport: any HTTPTransport
    ) {
        self.configuration = configuration
        self.secretStore = secretStore
        self.httpTransport = httpTransport
    }

    public func parse(_ text: String, referenceDate: Date = Date()) async -> [ParsedEntryDraft]? {
        // Hard privacy gate: never read Keychain or touch network while disabled.
        guard configuration.isEnabled else {
            return nil
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let endpointURL = Self.buildCompletionsURL(from: configuration.baseURL),
              Self.isAllowedEndpointURL(endpointURL) else {
            return nil
        }

        let rawKey: String?
        do {
            rawKey = try secretStore.loadAPIKey()
        } catch {
            return nil
        }

        let apiKey = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let host = endpointURL.host ?? ""
        let isLocalOrLAN = Self.isLoopbackHost(host) || Self.isPrivateLANHost(host)
        if apiKey.isEmpty && !isLocalOrLAN {
            return nil
        }

        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            return nil
        }

        let payload = ChatRequest(
            model: model,
            temperature: 0,
            messages: [
                .init(role: "system", content: SmartEntryPrompt.systemInstructions),
                .init(role: "user", content: trimmed)
            ]
        )

        guard let body = try? JSONEncoder().encode(payload) else {
            return nil
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        do {
            let (data, response) = try await httpTransport.send(request)
            guard (200...299).contains(response.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
            guard let content = decoded.choices.first?.message.content else {
                return nil
            }
            return SmartEntryJSONDecoder.decode(
                content,
                referenceDate: referenceDate,
                tier: .tier2BYOK,
                defaultConfidence: 85
            )
        } catch {
            return nil
        }
    }

    public static func buildCompletionsURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.hasSuffix("/chat/completions") {
            path += "/chat/completions"
        }
        components.path = path
        guard let url = components.url,
              url.user == nil,
              url.password == nil,
              let resolvedHost = url.host,
              !resolvedHost.isEmpty else {
            return nil
        }
        return url
    }

    public static func isAllowedEndpointURL(_ url: URL) -> Bool {
        guard url.user == nil,
              url.password == nil,
              url.fragment == nil,
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        switch scheme {
        case "https":
            return true
        case "http":
            return isLoopbackHost(host) || isPrivateLANHost(host)
        default:
            return false
        }
    }

    public static func isAllowedEndpointString(_ raw: String) -> Bool {
        guard let url = buildCompletionsURL(from: raw) else {
            return false
        }
        return isAllowedEndpointURL(url)
    }

    private static func isLoopbackHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    private static func isPrivateLANHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
        if host.hasSuffix(".local") {
            return host.count > ".local".count && !host.hasPrefix(".")
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        var values: [Int] = []
        values.reserveCapacity(4)
        for octet in octets {
            guard !octet.isEmpty,
                  octet.count == 1 || !octet.hasPrefix("0"),
                  octet.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(octet),
                  (0...255).contains(value) else {
                return false
            }
            values.append(value)
        }
        if values[0] == 10 { return true }
        if values[0] == 192 && values[1] == 168 { return true }
        if values[0] == 172 && (16...31).contains(values[1]) { return true }
        return false
    }
}
