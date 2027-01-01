import Foundation
import IOKit.ps
import Observation

/// Shares this Mac with the network: holds a WebSocket to the coordinator, takes jobs,
/// runs them on the LocalEngine and streams tokens back.
@Observable
final class NodeService {
    enum Status: Equatable {
        case off
        case connecting
        case online  // connected and accepting jobs
        case paused(String)  // connected, not accepting (reason shown to the user)
        case serving
        case offline(String)  // lost connection, retrying
    }

    private(set) var status: Status = .off
    private(set) var jobsServed = 0
    private(set) var tokensServed = 0

    /// Called after each finished job so the app can refresh the credit balance.
    var onJobFinished: (() -> Void)?

    private let engine: LocalEngine
    private var socket: URLSessionWebSocketTask?
    private var runLoop: Task<Void, Never>?
    private var jobs: [String: Task<Void, Never>] = [:]
    private var accepting = false
    private var served: ServedModel?

    /// Rules the user sets in Settings.
    var onlyWhenPluggedIn = true
    /// Set by the app while the user's own local chat is generating.
    var userIsBusy = false { didSet { Task { await self.refreshAccepting() } } }

    init(engine: LocalEngine) {
        self.engine = engine
    }

    func start(client: CoordinatorClient, token: String, model: ModelChoice) {
        stop()
        served = ServedModel(tier: model.tier, model: model.id)
        status = .connecting
        runLoop = Task { [weak self] in
            var backoff: Double = 1
            while !Task.isCancelled {
                guard let self else { return }
                let reason = await self.connectAndServe(client: client, token: token)
                if Task.isCancelled { break }
                self.status = .offline(reason)
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 60)
            }
        }
    }

    func stop() {
        runLoop?.cancel()
        runLoop = nil
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        status = .off
    }

    // MARK: - Connection

    /// Runs until the socket closes; returns why.
    private func connectAndServe(client: CoordinatorClient, token: String) async -> String {
        var request = URLRequest(url: client.nodeURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        self.socket = socket
        socket.resume()

        let pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                try? await socket.send(.string("ping"))  // coordinator auto-replies "pong"
            }
        }
        let watcher = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAccepting()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        defer {
            pinger.cancel()
            watcher.cancel()
        }

        do {
            while !Task.isCancelled {
                let frame = try await socket.receive()
                guard case .string(let text) = frame, text != "pong",
                    let msg = try? JSONDecoder().decode(Envelope.self, from: Data(text.utf8))
                else { continue }
                await handle(msg)
            }
            return "stopped"
        } catch {
            return "can't reach the network"
        }
    }

    private func handle(_ msg: Envelope) async {
        switch msg.type {
        case "welcome":
            accepting = await shouldAccept() == nil
            try? await sendJSON([
                "type": "hello", "accepting": accepting,
                "models": [["tier": served!.tier.rawValue, "model": served!.model]],
                "app_version": "0.1.0",
            ])
            await refreshAccepting(force: true)
        case "job":
            guard let id = msg.job_id, let messages = msg.messages else { return }
            runJob(id: id, messages: messages, maxTokens: msg.max_tokens ?? 1024, temperature: msg.temperature ?? 0.7)
        case "cancel":
            if let id = msg.job_id { jobs.removeValue(forKey: id)?.cancel() }
        default:
            break
        }
    }

    private func runJob(id: String, messages: [WireMessage], maxTokens: Int, temperature: Double) {
        status = .serving
        jobs[id] = Task {
            var count = 0
            do {
                for try await chunk in engine.generate(messages: messages, maxTokens: maxTokens, temperature: temperature) {
                    count += 1
                    try await sendJSON(["type": "token", "job_id": id, "text": chunk])
                }
                try await sendJSON(["type": "done", "job_id": id, "tokens": count])
                jobsServed += 1
            } catch is CancellationError {
                // coordinator cancelled it; nothing to report
            } catch {
                try? await sendJSON(["type": "error", "job_id": id, "message": error.localizedDescription])
            }
            tokensServed += count
            jobs[id] = nil
            await refreshAccepting(force: true)
            onJobFinished?()
        }
    }

    // MARK: - Sharing rules

    /// nil when the Mac may take jobs; otherwise the reason it can't.
    private func shouldAccept() async -> String? {
        if onlyWhenPluggedIn && !Power.isOnACPower { return "on battery" }
        if userIsBusy { return "you're using the model" }
        if await engine.loaded == nil { return "model not loaded" }
        return nil
    }

    private func refreshAccepting(force: Bool = false) async {
        guard socket != nil, status != .off else { return }
        let reason = await shouldAccept()
        let now = reason == nil
        if now != accepting || force {
            accepting = now
            try? await sendJSON(["type": "status", "accepting": now])
        }
        if jobs.isEmpty { status = reason.map { .paused($0) } ?? .online }
    }

    private func sendJSON(_ object: [String: Any]) async throws {
        guard let socket else { return }
        let data = try JSONSerialization.data(withJSONObject: object)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }
}

nonisolated enum Power {
    static var isOnACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        else { return true }  // desktops without a battery report nothing useful
        return type == kIOPMACPowerKey
    }
}
