import SwiftUI
import ISOToPBPCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if let failure = model.startupFailure {
                startupBanner(failure)
            }
            if !model.store.rejections.isEmpty {
                rejectionBanner
            }

            content
                .dropDestination(for: URL.self) { urls, _ in
                    guard model.isReady else { return false }
                    model.accept(urls)
                    return true
                } isTargeted: { isTargeted = $0 }

            Divider()
            SettingsBar(store: model.store)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
        }
        .frame(minWidth: 560, minHeight: 400)
        .toolbar { toolbarContent }
    }

    @ViewBuilder
    private var content: some View {
        if model.store.jobs.isEmpty {
            DropZoneView(isTargeted: isTargeted)
        } else {
            List {
                ForEach(model.store.jobs) { job in
                    JobRowView(job: job) { model.cancel(job.id) }
                }
            }
            .listStyle(.inset)
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                model.cancelAll()
            } label: {
                Label {
                    Text("Cancel All", comment: "Toolbar button stopping every queued conversion")
                } icon: {
                    Image(systemName: "stop.circle")
                }
            }
            .disabled(!model.store.hasActiveJobs)

            Button {
                model.store.clearFinished()
            } label: {
                Label {
                    Text("Clear Finished", comment: "Toolbar button removing completed rows")
                } icon: {
                    Image(systemName: "trash")
                }
            }
            .disabled(!model.store.canClearFinished)
        }
    }

    private func startupBanner(_ message: String) -> some View {
        banner(icon: "xmark.octagon.fill", tint: .red) {
            VStack(alignment: .leading, spacing: 2) {
                Text("This app cannot run conversions", comment: "Headline when the bundled CLI is unusable")
                    .font(.callout.weight(.semibold))
                Text(message).font(.caption).textSelection(.enabled)
            }
        }
    }

    private var rejectionBanner: some View {
        banner(icon: "exclamationmark.triangle.fill", tint: .orange) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(model.store.rejections, id: \.url) { rejection in
                    Text(rejection.explanation).font(.caption)
                }
            }
        } trailing: {
            Button {
                model.store.dismissRejections()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
    }

    private func banner(
        icon: String,
        tint: Color,
        @ViewBuilder content: () -> some View,
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            content()
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1))
    }
}

extension RejectedInput {
    var explanation: String {
        switch reason {
        case .pbpExtractionNotSupported:
            String(localized: "\(url.lastPathComponent) is already a PBP. This app converts discs into PBP, not back out of it.",
                   comment: "Explains why a .pbp input was refused")
        case .unsupportedFormat(let ext):
            String(localized: "\(url.lastPathComponent) is not a disc image (.\(ext)).",
                   comment: "Explains why an unrecognised file was refused")
        }
    }
}
