import Foundation
import Observation

struct ChatMessageItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var role: String  // "user" or "assistant"
    var text: String
    var servedBy: String?  // e.g. "this Mac · Qwen 2.5 7B" or "network · smart"
    var failed = false
}

struct Conversation: Identifiable, Codable, Hashable {
    var id = UUID()
    var title = "New chat"
    var messages: [ChatMessageItem] = []
    var updatedAt = Date()
}

enum RunMode: String, CaseIterable, Identifiable, Codable {
    case auto, network, local
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Automatic"
        case .network: "Network"
        case .local: "This Mac only"
        }
    }
}

enum ModelState: Equatable {
    case notDownloaded
    case loading(Double)  // 0...1 download progress
    case ready(ModelChoice)
    case failed(String)
}

@Observable
final class AppState {
    // Settings (persisted)
    var coordinatorURL: String = UserDefaults.standard.string(forKey: "coordinatorURL") ?? "http://localhost:8787" {
        didSet { UserDefaults.standard.set(coordinatorURL, forKey: "coordinatorURL") }
    }
    var tier: Tier = Tier(rawValue: UserDefaults.standard.string(forKey: "tier") ?? "") ?? .fast {
        didSet { UserDefaults.standard.set(tier.rawValue, forKey: "tier") }
    }
    var runMode: RunMode = RunMode(rawValue: UserDefaults.standard.string(forKey: "runMode") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(runMode.rawValue, forKey: "runMode") }
    }
    var sharing: Bool = UserDefaults.standard.bool(forKey: "sharing") {
        didSet {
            UserDefaults.standard.set(sharing, forKey: "sharing")
            Task { await applySharing() }
        }
    }
    var onlyWhenPluggedIn: Bool = UserDefaults.standard.object(forKey: "onlyWhenPluggedIn") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(onlyWhenPluggedIn, forKey: "onlyWhenPluggedIn")
            node.onlyWhenPluggedIn = onlyWhenPluggedIn
        }
    }
    var localModel: ModelChoice = {
        let saved = UserDefaults.standard.string(forKey: "localModel")
        return ModelChoice.all.first { $0.id == saved } ?? ModelChoice.recommended()
    }() {
        didSet { UserDefaults.standard.set(localModel.id, forKey: "localModel") }
    }

    /// False until the user finishes (or skips) the first-launch setup.
    var hasOnboarded: Bool = UserDefaults.standard.bool(forKey: "hasOnboarded") {
        didSet { UserDefaults.standard.set(hasOnboarded, forKey: "hasOnboarded") }
    }

    // Live state
    var account: AccountInfo?
    var network: NetworkStats?
    var connectionError: String?
    var modelState: ModelState = .notDownloaded
    var conversations: [Conversation] = []
    var selectedID: Conversation.ID?
    var isGenerating = false

    let engine = LocalEngine()
    let node: NodeService
    private var generation: Task<Void, Never>?

    var client: CoordinatorClient {
        CoordinatorClient(baseURL: URL(string: coordinatorURL) ?? URL(string: "http://localhost:8787")!)
    }

    init() {
        node = NodeService(engine: engine)
        node.onlyWhenPluggedIn = onlyWhenPluggedIn
        node.onJobFinished = { [weak self] in Task { await self?.refreshAccount() } }
        conversations = Store.load()
        if conversations.isEmpty { conversations = [Conversation()] }
        selectedID = conversations.first?.id
    }

    // MARK: - Startup

    func start() async {
        await connect()
        if sharing || ModelCache.isDownloaded(localModel) { await loadModel() }
        await applySharing()
        // Keep the credits and network numbers fresh.
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await refreshAccount()
            }
        }
    }

    /// Creates an account on first launch; afterwards just checks in.
    func connect() async {
        do {
            if let token = Keychain.get(tokenKey) {
                account = try await client.me(token: token)
            } else {
                var created = try await client.createAccount()
                Keychain.set(tokenKey, created.token)
                created.token = nil
                account = created
            }
            network = try? await client.network()
            connectionError = nil
        } catch let error as CoordinatorClient.APIError where error.status == 401 {
            Keychain.set(tokenKey, nil)  // token unknown to this coordinator: start over
            account = nil
            await connect()
        } catch {
            connectionError = "Can't reach the SuperGrid network at \(coordinatorURL)."
        }
    }

    func refreshAccount() async {
        guard let token = Keychain.get(tokenKey) else { return }
        if let me = try? await client.me(token: token) { account = me }
        network = try? await client.network()
    }

    /// Separate keychain entry per coordinator, so dev and production accounts don't collide.
    private var tokenKey: String { "token:\(coordinatorURL)" }

    // MARK: - Model & sharing

    func loadModel() async {
        let choice = localModel
        modelState = .loading(0)
        do {
            try await engine.load(choice) { progress in
                Task { @MainActor [weak self] in
                    if case .loading = self?.modelState { self?.modelState = .loading(progress) }
                }
            }
            modelState = .ready(choice)
        } catch {
            modelState = .failed(error.localizedDescription)
        }
        await applySharing()
    }

    func applySharing() async {
        guard sharing else {
            node.stop()
            return
        }
        if case .notDownloaded = modelState { await loadModel(); return }
        guard case .ready(let model) = modelState, let token = Keychain.get(tokenKey) else { return }
        node.start(client: client, token: token, model: model)
    }

    // MARK: - Chat

    var selected: Conversation? {
        conversations.first { $0.id == selectedID }
    }

    func newConversation() {
        if let current = selected, current.messages.isEmpty { return }
        let c = Conversation()
        conversations.insert(c, at: 0)
        selectedID = c.id
    }

    func delete(_ id: Conversation.ID) {
        conversations.removeAll { $0.id == id }
        if conversations.isEmpty { conversations = [Conversation()] }
        if selectedID == id { selectedID = conversations.first?.id }
        Store.save(conversations)
    }

    /// Where the next message will run, given the run mode and what's loaded.
    var willRunLocally: Bool {
        guard case .ready(let model) = modelState else { return false }
        switch runMode {
        case .local: return true
        case .network: return false
        case .auto: return model.tier >= tier
        }
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isGenerating, let index = conversations.firstIndex(where: { $0.id == selectedID })
        else { return }

        conversations[index].messages.append(ChatMessageItem(role: "user", text: text))
        if conversations[index].title == "New chat" { conversations[index].title = String(text.prefix(40)) }
        let history = conversations[index].messages.map { WireMessage(role: $0.role, content: $0.text) }
        conversations[index].messages.append(ChatMessageItem(role: "assistant", text: ""))
        let convID = conversations[index].id
        let replyID = conversations[index].messages.last!.id

        isGenerating = true
        let local = willRunLocally

        generation = Task {
            defer {
                isGenerating = false
                node.userIsBusy = false
                update(convID, replyID) { _ in }
                Store.save(conversations)
            }
            do {
                if local {
                    try await runLocally(history, convID, replyID)
                } else {
                    do {
                        try await runOnNetwork(history, convID, replyID)
                    } catch let error where !(error is CancellationError) {
                        // No Mac free, network unreachable, or we're out of credits: if a
                        // model is downloaded here and nothing has streamed yet, answer locally.
                        guard runMode != .network, replyText(convID, replyID).isEmpty,
                            await localModelAvailable()
                        else { throw error }
                        let reason = (error as? CoordinatorClient.APIError)?.status == 402
                            ? "out of credits" : "no Mac free on the network"
                        try await runLocally(history, convID, replyID, note: reason)
                    }
                }
            } catch is CancellationError {
            } catch {
                update(convID, replyID) {
                    $0.failed = true
                    if $0.text.isEmpty { $0.text = Self.friendlyMessage(for: error, hasLocalModel: ModelCache.isDownloaded(self.localModel)) }
                }
            }
        }
    }

    private func runLocally(
        _ history: [WireMessage], _ convID: Conversation.ID, _ replyID: ChatMessageItem.ID, note: String? = nil
    ) async throws {
        node.userIsBusy = true  // pause sharing while the user's own chat uses the model
        let name = localModel.displayName
        update(convID, replyID) {
            $0.servedBy = "this Mac · \(name)" + (note.map { " (\($0))" } ?? "")
        }
        for try await chunk in engine.generate(messages: history, maxTokens: 2048, temperature: 0.7) {
            update(convID, replyID) { $0.text += chunk }
        }
    }

    private func runOnNetwork(
        _ history: [WireMessage], _ convID: Conversation.ID, _ replyID: ChatMessageItem.ID
    ) async throws {
        guard let token = Keychain.get(tokenKey) else {
            throw CoordinatorClient.APIError(status: 0, message: connectionError ?? "Not connected to the network.")
        }
        for try await event in client.chat(token: token, tier: tier, messages: history) {
            switch event {
            case .start(let tier, let model):
                let short = ModelChoice.all.first { $0.id == model }?.displayName ?? model
                update(convID, replyID) { $0.servedBy = "network · \(tier.label) · \(short)" }
            case .token(let t):
                update(convID, replyID) { $0.text += t }
            case .done(_, let credits):
                account?.credits = credits
            }
        }
    }

    /// True when the local model is loaded, or downloaded and can be loaded now.
    private func localModelAvailable() async -> Bool {
        switch modelState {
        case .ready:
            return true
        case .loading:
            return false  // still downloading; don't wait minutes for it
        case .notDownloaded, .failed:
            guard ModelCache.isDownloaded(localModel) else { return false }
            await loadModel()
            if case .ready = modelState { return true }
            return false
        }
    }

    private func replyText(_ convID: Conversation.ID, _ replyID: ChatMessageItem.ID) -> String {
        conversations.first { $0.id == convID }?.messages.first { $0.id == replyID }?.text ?? ""
    }

    private static func friendlyMessage(for error: Error, hasLocalModel: Bool) -> String {
        let base = error.localizedDescription
        guard (error as? CoordinatorClient.APIError)?.status == 503, !hasLocalModel else { return base }
        return base + ". Download a model in Settings to chat on this Mac when the network is busy."
    }

    func stopGenerating() {
        generation?.cancel()
    }

    private func update(_ convID: Conversation.ID, _ msgID: ChatMessageItem.ID, _ change: (inout ChatMessageItem) -> Void) {
        guard let c = conversations.firstIndex(where: { $0.id == convID }),
            let m = conversations[c].messages.firstIndex(where: { $0.id == msgID })
        else { return }
        change(&conversations[c].messages[m])
        conversations[c].updatedAt = Date()
    }
}

/// Conversations are saved as JSON in Application Support; they never leave this Mac.
enum Store {
    private static var url: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "SuperGrid", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "conversations.json")
    }

    static func load() -> [Conversation] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Conversation].self, from: data)) ?? []
    }

    static func save(_ conversations: [Conversation]) {
        if let data = try? JSONEncoder().encode(conversations) { try? data.write(to: url, options: .atomic) }
    }
}

/// Checks the Hugging Face cache so the app doesn't start a multi-GB download unasked.
nonisolated enum ModelCache {
    static func isDownloaded(_ model: ModelChoice) -> Bool {
        let folder = "models--" + model.id.replacingOccurrences(of: "/", with: "--")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appending(path: ".cache/huggingface/hub/\(folder)"),
            URL.cachesDirectory.appending(path: "huggingface/hub/\(folder)"),
            URL.documentsDirectory.appending(path: "huggingface/models/\(model.id)"),
        ]
        return candidates.contains { FileManager.default.fileExists(atPath: $0.path) }
    }
}
