import SwiftUI
import ISOToPBPCore

/// Receives files opened from outside the window: Finder's Open With, a drop on
/// the Dock icon, and `open -a`. SwiftUI has no scene-level hook for this on
/// macOS, so it goes through the AppKit delegate.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    /// Files can arrive in the very first event, before the scene has built its
    /// model, so early arrivals are held here and replayed.
    private var pending: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let model else {
            pending.append(contentsOf: urls)
            return
        }
        model.accept(urls)
    }

    func attach(_ model: AppModel) {
        self.model = model
        guard !pending.isEmpty else { return }
        model.accept(pending)
        pending = []
    }
}

@main
struct ISOToPBPApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .task { delegate.attach(model) }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .newItem) {
                Button {
                    openPanel()
                } label: {
                    Text("Add Discs…", comment: "File menu item opening the import panel")
                }
                .keyboardShortcut("o")
                .disabled(!model.isReady)
            }

            CommandGroup(after: .toolbar) {
                Button {
                    model.cancelAll()
                } label: {
                    Text("Cancel All Conversions", comment: "Menu item stopping every queued conversion")
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!model.store.hasActiveJobs)
            }
        }
    }

    private func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add", comment: "Confirm button of the import panel")
        if panel.runModal() == .OK {
            model.accept(panel.urls)
        }
    }
}
