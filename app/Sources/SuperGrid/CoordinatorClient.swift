import Foundation

/// HTTP side of the coordinator: accounts, network stats and chat streaming.
nonisolated struct CoordinatorClient: Sendable {
    struct APIError: LocalizedError {
        let status: Int
        let message: String
        var errorDescription: String? { message }
    }

    enum ChatEvent: Sendable {
        case start(tier: Tier, model: String)
        case token(String)
        case done(tokens: Int, credits: Int)
    }

    var baseURL: URL

    func createAccount() async throws -> AccountInfo {
        try await send("POST", "/v1/accounts")
    }

    func me(token: String) async throws -> AccountInfo {
        try await send("GET", "/v1/me", token: token)
    }

    func network() async throws -> NetworkStats {
        try await send("GET", "/v1/network")
    }

    /// WebSocket URL a node connects to. The token goes in a header, not the URL.
    var nodeURL: URL {
        var components = URLComponents(url: baseURL.appending(path: "/v1/node"), resolvingAgainstBaseURL: false)!
        components.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        return components.url!
    }

    func chat(
        token: String, tier: Tier, messages: [WireMessage], maxTokens: Int = 1024
    ) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: baseURL.appending(path: "/v1/chat"))
                    request.httpMethod = "POST"
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    struct Body: Encodable { let tier: Tier; let messages: [WireMessage]; let max_tokens: Int }
                    request.httpBody = try JSONEncoder().encode(
                        Body(tier: tier, messages: messages, max_tokens: maxTokens))

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        throw Self.apiError(status: status, data: data)
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: ") else { continue }
                        let event = try JSONDecoder().decode(Envelope.self, from: Data(line.dropFirst(6).utf8))
                        switch event.type {
                        case "start":
                            continuation.yield(.start(tier: event.tier ?? tier, model: event.model ?? "?"))
                        case "token":
                            continuation.yield(.token(event.text ?? ""))
                        case "done":
                            continuation.yield(.done(tokens: event.tokens ?? 0, credits: event.credits ?? 0))
                        case "error":
                            throw APIError(status: 502, message: event.message ?? "network error")
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func send<T: Decodable>(_ method: String, _ path: String, token: String? = nil) async throws -> T {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 15
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.apiError(status: status, data: data) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func apiError(status: Int, data: Data) -> APIError {
        struct Body: Decodable { let error: String }
        let message = (try? JSONDecoder().decode(Body.self, from: data))?.error ?? "HTTP \(status)"
        return APIError(status: status, message: message)
    }
}
