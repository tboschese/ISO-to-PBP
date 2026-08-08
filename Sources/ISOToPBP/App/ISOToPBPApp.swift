import SwiftUI
import ISOToPBPCore

@main
struct ISOToPBPApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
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
