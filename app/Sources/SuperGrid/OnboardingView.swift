import SwiftUI

/// First-launch setup: welcome → download a model → share this Mac → done.
/// Every step can be skipped; the same choices live in Settings and the menu bar later.
struct OnboardingView: View {
    @Environment(AppState.self) private var state
    @State private var step: Step = .welcome

    enum Step: Int, CaseIterable { case welcome, model, sharing, done }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .welcome: WelcomeStep(next: { step = .model })
                case .model: ModelStep(next: { step = .sharing })
                case .sharing: SharingStep(next: { step = .done })
                case .done: DoneStep(finish: { state.hasOnboarded = true })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            .id(step)

            // Step dots
            HStack(spacing: 8) {
                ForEach(Step.allCases, id: \.self) { s in
                    Circle()
                        .fill(s == step ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.bottom, 20)
        }
        .frame(width: 520, height: 460)
        .animation(.easeInOut(duration: 0.25), value: step)
        .interactiveDismissDisabled()
    }
}

// MARK: - Steps

private struct WelcomeStep: View {
    let next: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "circle.hexagongrid.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Welcome to SuperGrid").font(.largeTitle.bold())
            Text("Chat with open AI models, powered by a community of Macs.\nShare yours when you're not using it and earn credits, like BitTorrent for AI.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Get Started", action: next)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct ModelStep: View {
    @Environment(AppState.self) private var state
    let next: () -> Void

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(icon: "arrow.down.circle.fill", title: "Download a model",
                       subtitle: "Run AI right on this Mac: private, offline and free. It's also what lets you share this Mac with the network.")

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Model", selection: $state.localModel) {
                        ForEach(ModelChoice.runnable()) { m in
                            Text("\(m.tier.label) · \(m.displayName) · \(m.downloadGB, specifier: "%.1f") GB")
                                .tag(m)
                        }
                    }
                    .disabled(isLoading)
                    Text(recommendationText).font(.caption).foregroundStyle(.secondary)
                    progress
                }
                .padding(6)
            }

            Spacer()
            HStack {
                Button("Skip for now", action: next)
                    .buttonStyle(.link)
                Spacer()
                if isReady || isLoading {
                    Button("Continue", action: next)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(downloadTitle) { Task { await state.loadModel() } }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        switch state.modelState {
        case .loading(let p):
            ProgressView(value: p) {
                Text(p < 1 ? "Downloading… \(Int(p * 100))%" : "Loading into memory…").font(.caption)
            }
            Text("You can continue; the download keeps going in the background.")
                .font(.caption2).foregroundStyle(.secondary)
        case .ready(let m):
            Label("\(m.displayName) is ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let error):
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption)
        case .notDownloaded:
            EmptyView()
        }
    }

    private var recommendationText: String {
        let rec = ModelChoice.recommended()
        return "This Mac has \(Machine.ramGB) GB of memory. We recommend \(rec.displayName). Bigger models are smarter but slower."
    }

    private var downloadTitle: String {
        ModelCache.isDownloaded(state.localModel) ? "Load Model" : "Download (\(String(format: "%.1f", state.localModel.downloadGB)) GB)"
    }

    private var isLoading: Bool {
        if case .loading = state.modelState { return true }
        return false
    }

    private var isReady: Bool {
        if case .ready = state.modelState { return true }
        return false
    }
}

private struct SharingStep: View {
    @Environment(AppState.self) private var state
    let next: () -> Void

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(icon: "person.2.wave.2.fill", title: "Share this Mac?",
                       subtitle: "When your Mac is free, it answers other people's questions. Every reply it serves earns you credits to spend on the network.")

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Only while plugged in", isOn: $state.onlyWhenPluggedIn)
                    Text("Sharing pauses automatically while you're chatting yourself. Turn it on or off anytime from the menu bar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(6)
            }

            Label("Other people's prompts run on this Mac. They're processed in memory and never saved. Your own chats never leave your Mac when they run locally.",
                  systemImage: "lock.shield")
                .font(.caption).foregroundStyle(.secondary)

            if case .notDownloaded = state.modelState {
                Label("Sharing needs a model. Turning it on starts the \(state.localModel.displayName) download.",
                      systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.orange)
            }

            Spacer()
            HStack {
                Button("Not now") {
                    state.sharing = false
                    next()
                }
                .buttonStyle(.link)
                Spacer()
                Button("Share My Mac") {
                    state.sharing = true
                    next()
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct DoneStep: View {
    @Environment(AppState.self) private var state
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.seal.fill").font(.system(size: 52)).foregroundStyle(.green)
            Text("You're all set").font(.title.bold())
            VStack(alignment: .leading, spacing: 8) {
                summaryRow(icon: "creditcard", text: "\(state.account?.credits ?? 0) starter credits")
                summaryRow(icon: "cpu", text: modelSummary)
                summaryRow(icon: "person.2.wave.2", text: state.sharing ? "Sharing this Mac with the network" : "Not sharing (turn on anytime in the menu bar)")
            }
            .padding(.top, 6)
            Spacer()
            Button("Start Chatting", action: finish)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var modelSummary: String {
        switch state.modelState {
        case .ready(let m): "\(m.displayName) runs on this Mac"
        case .loading(let p): "Downloading \(state.localModel.displayName) (\(Int(p * 100))%); chats use the network meanwhile"
        case .failed: "Model download failed; chats use the network"
        case .notDownloaded: "No local model; chats use the network"
        }
    }

    private func summaryRow(icon: String, text: String) -> some View {
        Label(text, systemImage: icon).foregroundStyle(.secondary)
    }
}

private struct StepHeader: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.tint)
            Text(title).font(.title.bold())
            Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
