import LauncherCore
import SwiftUI

/// Static help text from Help > How It Works. Never shown automatically; Done, Return or Escape closes it.
struct HowItWorksSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How it works").font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(Color.textStrong)
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 9) {
                ForEach(AppInfo.howItWorks, id: \.title) { row in
                    GridRow {
                        Text(row.title).foregroundStyle(Color.textMuted).frame(width: 84, alignment: .trailing)
                        styled(row.text).foregroundStyle(Color.textStrong).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .onExitCommand { dismiss() } // Escape
        .font(.system(size: 12.5)).padding(18).frame(width: 520).background(Color.surface).preferredColorScheme(.dark)
    }

    /// File names (cake.cfg.orig first, so it is not split by cake.cfg) in monospace, as in the approved layout.
    private func styled(_ text: String) -> Text {
        var out = Text("")
        var rest = Substring(text)
        while !rest.isEmpty {
            let hit = ["cake.cfg.orig", "cake.cfg"].compactMap { name in rest.range(of: name).map { (name, $0) } }
                .min { $0.1.lowerBound < $1.1.lowerBound }
            guard let (name, range) = hit else { out = out + Text(String(rest)); break }
            out = out + Text(String(rest[..<range.lowerBound]))
                + Text(name).font(.system(size: 12, design: .monospaced)).foregroundColor(Color(hex: 0xE8D88A))
            rest = rest[range.upperBound...]
        }
        return out
    }
}
