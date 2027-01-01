import SwiftUI

// MARK: - Main window

struct ContentView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            List(selection: $state.selectedID) {
                ForEach(state.conversations.sorted { $0.updatedAt > $1.updatedAt }) { c in
                    Text(c.title).lineLimit(1).tag(c.id)
                        .contextMenu {
                            Button("Delete", role: .destructive) { state.delete(c.id) }
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
            .toolbar {
                Button { state.newConversation() } label: { Label("New Chat", systemImage: "square.and.pencil") }
            }
        } detail: {
            ChatView()
        }
        .sheet(isPresented: Binding(get: { !state.hasOnboarded }, set: { _ in })) {
            OnboardingView().environment(state)
        }
    }
}

struct ChatView: View {
    @Environment(AppState.self) private var state
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            if let error = state.connectionError {
                Banner(text: error, systemImage: "wifi.exclamationmark", action: ("Retry", { Task { await state.connect() } }))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if state.selected?.messages.isEmpty ?? true { EmptyChat() }
                        ForEach(state.selected?.messages ?? []) { message in
                            MessageRow(message: message).id(message.id)
                        }
                    }
                    .padding(20)
                }
                .onChange(of: state.selected?.messages.last?.text) {
                    if let last = state.selected?.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message SuperGrid…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit(send)
                    .padding(10)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                if state.isGenerating {
                    Button { state.stopGenerating() } label: { Image(systemName: "stop.circle.fill").font(.title) }
                        .buttonStyle(.plain)
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                        .buttonStyle(.plain)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .padding(12)
            HStack {
                Text(state.willRunLocally ? "Runs on this Mac" : "Runs on the network")
                Spacer()
                if let account = state.account { Text("\(account.credits) credits") }
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.bottom, 8)
        }
        .navigationTitle(state.selected?.title ?? "SuperGrid")
        .toolbar {
            Picker("Model", selection: $state.tier) {
                ForEach(Tier.allCases.filter { $0 != .tiny }) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Fast answers quickly; Best is smartest but needs a bigger Mac on the network")
        }
        .onAppear { focused = true }
    }

    private func send() {
        state.send(draft)
        draft = ""
    }
}

struct MessageRow: View {
    let message: ChatMessageItem

    var body: some View {
        if message.role == "user" {
            // User messages: a plain-text bubble on the right, exactly as typed.
            HStack {
                Spacer(minLength: 60)
                Text(message.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            }
        } else {
            // Replies: full width, rendered as markdown with formatted code blocks.
            VStack(alignment: .leading, spacing: 6) {
                if message.text.isEmpty && !message.failed {
                    ProgressView().controlSize(.small)
                } else if message.failed {
                    Label(message.text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                } else {
                    MarkdownView(text: message.text)
                }
                if let servedBy = message.servedBy {
                    Text(servedBy).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 24)
        }
    }
}

struct EmptyChat: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "circle.hexagongrid.fill").font(.system(size: 40)).foregroundStyle(.tint)
            Text("Chat with open models, powered by Macs like yours").font(.title3)
            if let net = state.network {
                Text("\(net.nodes_available) of \(net.nodes_online) Macs on the network are free right now")
                    .foregroundStyle(.secondary)
            }
            if !state.sharing {
                Button("Share this Mac to earn credits") { state.sharing = true }
                    .buttonStyle(.borderedProminent).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 80)
    }
}

struct Banner: View {
    let text: String
    let systemImage: String
    var action: (String, () -> Void)?

    var body: some View {
        HStack {
            Image(systemName: systemImage)
            Text(text)
            Spacer()
            if let action { Button(action.0, action: action.1) }
        }
        .font(.callout)
        .padding(10)
        .background(.yellow.opacity(0.2))
    }
}

// MARK: - Menu bar

struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $state.sharing) {
                VStack(alignment: .leading) {
                    Text("Share this Mac").font(.headline)
                    Text(nodeStatusText).font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            if case .loading(let p) = state.modelState {
                ProgressView(value: p) { Text("Downloading \(state.localModel.displayName)…").font(.caption) }
            }

            Divider()
            LabeledContent("Credits", value: "\(state.account?.credits ?? 0)")
            LabeledContent("Earned by sharing", value: "\(state.account?.earned ?? 0)")
            LabeledContent("Requests served", value: "\(state.node.jobsServed)")
            if let net = state.network {
                LabeledContent("Macs online", value: "\(net.nodes_online)")
            }
            Divider()
            HStack {
                Button("Open SuperGrid") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                SettingsLink { Text("Settings…") }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var nodeStatusText: String {
        switch state.node.status {
        case .off: "Off"
        case .connecting: "Connecting…"
        case .online: "Online, waiting for requests"
        case .paused(let why): "Paused: \(why)"
        case .serving: "Serving a request"
        case .offline(let why): "Offline: \(why), retrying"
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section("Model on this Mac") {
                Picker("Model", selection: $state.localModel) {
                    ForEach(ModelChoice.runnable()) { m in
                        Text("\(m.tier.label) · \(m.displayName) (\(m.downloadGB, specifier: "%.1f") GB)").tag(m)
                    }
                }
                Text("This Mac has \(Machine.ramGB) GB of memory.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    switch state.modelState {
                    case .notDownloaded: Text("Not downloaded")
                    case .loading(let p): ProgressView(value: p); Text("\(Int(p * 100))%")
                    case .ready(let m): Label("\(m.displayName) ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed(let e): Text(e).foregroundStyle(.red)
                    }
                    Spacer()
                    Button(buttonTitle) { Task { await state.loadModel() } }
                        .disabled(isLoading)
                }
                Picker("Run my chats", selection: $state.runMode) {
                    ForEach(RunMode.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Sharing") {
                Toggle("Share this Mac with the network", isOn: $state.sharing)
                Toggle("Only while plugged in", isOn: $state.onlyWhenPluggedIn)
                Text("When you share, other people's prompts run on this Mac. They're processed in memory and never saved. Your own chats stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Network") {
                TextField("Coordinator URL", text: $state.coordinatorURL)
                Button("Reconnect") { Task { await state.connect(); await state.applySharing() } }
                if let id = state.account?.account_id {
                    LabeledContent("Account", value: String(id.prefix(8)))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.vertical, 8)
    }

    private var isLoading: Bool {
        if case .loading = state.modelState { return true }
        return false
    }

    private var buttonTitle: String {
        if case .ready(let m) = state.modelState, m == state.localModel { return "Reload" }
        return ModelCache.isDownloaded(state.localModel) ? "Load" : "Download"
    }
}
