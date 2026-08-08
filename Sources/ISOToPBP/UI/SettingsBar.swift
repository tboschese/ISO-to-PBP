import SwiftUI
import ISOToPBPCore

/// Compression and destination, kept in the window rather than a separate
/// Settings scene: both are per-batch choices the user changes while looking
/// at the queue.
struct SettingsBar: View {
    @Bindable var store: QueueStore

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Text("Compression", comment: "Label for the compression level control")
                Stepper(
                    value: $store.settings.compressionLevel,
                    in: PSXPackagerRunner.compressionRange
                ) {
                    Text(verbatim: "\(store.settings.compressionLevel)")
                        .monospacedDigit()
                        .frame(minWidth: 14, alignment: .trailing)
                }
                .help(Text("0 is fastest and largest, 9 is slowest and smallest",
                           comment: "Tooltip explaining the compression range"))
            }

            Divider().frame(height: 16)

            HStack(spacing: 6) {
                Text("Save to", comment: "Label for the output folder control")
                Button(action: chooseOutputDirectory) {
                    Text(destinationLabel).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 200)

                if store.settings.outputDirectory != nil {
                    Button {
                        store.settings.outputDirectory = nil
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .help(Text("Save beside each input file again",
                               comment: "Tooltip on the button restoring the default output folder"))
                }
            }

            Spacer()
        }
        .font(.callout)
    }

    private var destinationLabel: String {
        store.settings.outputDirectory?.lastPathComponent
            ?? String(localized: "Same folder as the input",
                      comment: "Default output destination")
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose", comment: "Confirm button of the output folder picker")
        if panel.runModal() == .OK {
            store.settings.outputDirectory = panel.url
        }
    }
}
