import SwiftUI
import ISOToPBPCore

@main
struct ISOToPBPApp: App {
    var body: some Scene {
        WindowGroup {
            Text(verbatim: "ISO to PBP")
                .frame(minWidth: 560, minHeight: 380)
        }
        .windowResizability(.contentMinSize)
    }
}
