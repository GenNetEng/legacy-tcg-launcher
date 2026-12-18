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
                        Text(row.text).foregroundStyle(Color.textStrong).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction).keyboardShortcut(.cancelAction)
            }
        }
        .font(.system(size: 12.5)).padding(18).frame(width: 520).background(Color.surface).preferredColorScheme(.dark)
    }
}
