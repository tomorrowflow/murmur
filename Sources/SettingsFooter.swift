import SwiftUI

/// A section footer in Settings, aligned to the leading edge. Grouped forms on macOS put
/// footers at the trailing edge otherwise.
struct SettingsFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
