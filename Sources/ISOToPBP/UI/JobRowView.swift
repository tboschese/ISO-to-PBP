import SwiftUI
import ISOToPBPCore

struct JobRowView: View {
    let job: ConversionJob
    let onCancel: () -> Void

    @State private var isLogExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                statusIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                actions
            }

            if job.status == .running {
                progressBar
            }

            if !job.log.isEmpty {
                DisclosureGroup(isExpanded: $isLogExpanded) {
                    logBody
                } label: {
                    Text("Details", comment: "Disclosure label revealing a job's log")
                        .font(.caption)
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Pieces

    @ViewBuilder
    private var statusIcon: some View {
        switch job.status {
        case .pending:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .running, .cancelling:
            ProgressView().controlSize(.small)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .cancelled:
            Image(systemName: "slash.circle").foregroundStyle(.secondary)
        }
    }

    /// One bar per phase, never a synthesised overall percentage: the phases
    /// differ in length by an order of magnitude, so combining them would mean
    /// inventing weights.
    @ViewBuilder
    private var progressBar: some View {
        if let fraction = job.fraction {
            ProgressView(value: fraction).progressViewStyle(.linear)
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch job.status {
        case .pending, .running:
            Button(role: .cancel, action: onCancel) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(Text("Cancel this conversion", comment: "Tooltip on a job's cancel button"))

        case .succeeded(let output):
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([output])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help(Text("Reveal in Finder", comment: "Tooltip on the reveal button"))

        case .cancelling, .failed, .cancelled:
            EmptyView()
        }
    }

    private var logBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(job.log) { entry in
                HStack(alignment: .top, spacing: 4) {
                    Text(entry.level.symbol)
                    Text(entry.message)
                        .textSelection(.enabled)
                        .foregroundStyle(entry.level == .info ? .secondary : .primary)
                }
            }
        }
        .font(.caption.monospaced())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    private var statusText: String {
        switch job.status {
        case .pending:
            String(localized: "Waiting", comment: "Status of a job that has not started")
        case .running:
            job.phase.map(\.description)
                ?? String(localized: "Converting…", comment: "Status of a running job with no phase yet")
        case .cancelling:
            String(localized: "Stopping…", comment: "Status while the child process is being terminated")
        case .succeeded(let output):
            String(localized: "Done — \(output.lastPathComponent)", comment: "Status of a finished job")
        case .failed(let failure):
            failure.message
        case .cancelled:
            String(localized: "Cancelled", comment: "Status of a cancelled job")
        }
    }
}

private extension LogEntry.Level {
    var symbol: String {
        switch self {
        case .info: "·"
        case .warning: "!"
        case .failure: "✕"
        }
    }
}

extension Phase {
    var description: String {
        switch self {
        case .decompressing(let file):
            String(localized: "Extracting \(URL(fileURLWithPath: file).lastPathComponent)",
                   comment: "Progress label while unpacking an archive")
        case .writingDisc(let disc):
            String(localized: "Writing disc \(disc)",
                   comment: "Progress label while writing the PBP")
        }
    }
}
