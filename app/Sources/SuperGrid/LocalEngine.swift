import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Runs one MLX model on this Mac. Used both for the user's own chats and for
/// requests the Mac serves to the network.
actor LocalEngine {
    enum EngineError: LocalizedError {
        case notLoaded
        case busy

        var errorDescription: String? {
            switch self {
            case .notLoaded: "No model is loaded on this Mac yet."
            case .busy: "This Mac is already generating a reply."
            }
        }
    }

    private var container: ModelContainer?
    private(set) var loaded: ModelChoice?
    private var generating = false

    /// Downloads (first time only, cached under ~/.cache/huggingface) and loads a model.
    func load(_ choice: ModelChoice, progress: @escaping @Sendable (Double) -> Void) async throws {
        if loaded == choice, container != nil { return }
        container = nil
        loaded = nil
        let configuration = ModelConfiguration(id: choice.id, extraEOSTokens: ["<|im_end|>"])
        let container = try await #huggingFaceLoadModelContainer(
            configuration: configuration,
            progressHandler: { p in progress(p.fractionCompleted) }
        )
        self.container = container
        self.loaded = choice
    }

    func unload() {
        container = nil
        loaded = nil
    }

    var isBusy: Bool { generating }

    private func begin() throws -> ModelContainer {
        guard let container else { throw EngineError.notLoaded }
        guard !generating else { throw EngineError.busy }
        generating = true
        return container
    }

    private func end() { generating = false }

    /// Streams a reply to a full conversation. Each yielded chunk is roughly one token.
    /// Stateless on purpose: every call starts a fresh session, so network jobs from
    /// different people never share context.
    nonisolated func generate(
        messages: [WireMessage], maxTokens: Int, temperature: Double
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let container = try await self.begin()
                    defer { Task { await self.end() } }

                    let system = messages.first { $0.role == "system" }?.content
                    let turns: [Chat.Message] = messages.compactMap { m in
                        switch m.role {
                        case "user": .user(m.content)
                        case "assistant": .assistant(m.content)
                        default: nil
                        }
                    }
                    let session = ChatSession(
                        container,
                        instructions: system,
                        generateParameters: GenerateParameters(
                            maxTokens: maxTokens, temperature: Float(temperature))
                    )
                    for try await chunk in session.streamResponse(to: turns) {
                        try Task.checkCancellation()
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
