import SwiftUI

/// The empty state, and the target that explains what the window accepts.
struct DropZoneView: View {
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "opticaldisc")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop PS1 discs here", comment: "Headline of the empty drop area")
                .font(.title3.weight(.medium))
            Text("CUE, BIN, ISO, IMG, or 7z, zip, rar and gz archives. Folders are scanned.",
                 comment: "Subtitle listing accepted input formats")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary.opacity(0.35))
        }
        .padding()
        .animation(.easeOut(duration: 0.12), value: isTargeted)
    }
}
