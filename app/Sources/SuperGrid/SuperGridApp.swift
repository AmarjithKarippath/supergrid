import AppKit
import SwiftUI

@main
struct SuperGridApp: App {
    @State private var state = AppState()

    init() {
        // Needed when launched as a bare SwiftPM executable (no .app bundle yet).
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("SuperGrid", id: "main") {
            ContentView()
                .environment(state)
                .frame(minWidth: 720, minHeight: 480)
                .task { await state.start() }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { state.newConversation() }.keyboardShortcut("n")
            }
        }

        MenuBarExtra {
            MenuBarView().environment(state)
        } label: {
            Image(systemName: state.sharing ? "circle.hexagongrid.fill" : "circle.hexagongrid")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(state)
        }
    }
}
