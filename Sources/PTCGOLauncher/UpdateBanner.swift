import AppKit
import LauncherCore
import SwiftUI

/// One line above the window content when a newer release is known (0.8.0, approved mockup docs/design/mvp-0.8.0-update-check-mockup.png).
/// View release opens the release page in the browser; Later hides it for this session only. Never affects Play.
struct UpdateBanner: View {
    let update: AvailableUpdate
    let later: () -> Void
    @State private var showWhy = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.circle").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.primaryHi).accessibilityHidden(true)
            HStack(spacing: 4) {
                Text("Update available: SparkLab v\(update.version)").fontWeight(.semibold).foregroundStyle(Color.textStrong)
                if let installed = AppVersion.current(info: Bundle.main.infoDictionary) {
                    Text("(you have v\(installed))").foregroundStyle(Color.textBody)
                }
            }
            .lineLimit(1).truncationMode(.tail)
            Button("Why am I seeing this?") { showWhy = true }
                .buttonStyle(.plain).foregroundStyle(Color.primaryHi).underline().font(.system(size: 12)).fixedSize()
                .accessibilityAddTraits(.isLink).accessibilityHint("Opens an explanation")
                .popover(isPresented: $showWhy, arrowEdge: .bottom) { WhyUpdatePopover(close: { showWhy = false }) }
            Spacer(minLength: 8)
            Button("View release ↗") { NSWorkspace.shared.open(update.url) }
                .buttonStyle(AppButtonStyle(kind: .primary))
            Button("Later", action: later).buttonStyle(AppButtonStyle(kind: .secondary))
        }
        .font(.system(size: 13))
        .padding(.horizontal, 16).frame(height: 40)
        .background(Color.primaryTeal.opacity(0.14))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primaryTeal.opacity(0.5)).frame(height: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel("Update available")
    }
}

private struct WhyUpdatePopover: View {
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(UpdateInfo.whyTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.textStrong)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Color.textMuted).accessibilityLabel("Close")
                    .keyboardShortcut(.cancelAction)
            }
            Text(UpdateInfo.whyReason).foregroundStyle(Color.textStrong)
            Text(UpdateInfo.whySent).foregroundStyle(Color.textMuted)
            Button(UpdateInfo.fullExplanation + " ↗") {
                if let url = HelpLinks.url("updates") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.plain).foregroundStyle(Color.primaryHi).underline().accessibilityAddTraits(.isLink)
        }
        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        .padding(14).frame(width: 340, alignment: .leading)
        .background(Color.surface).preferredColorScheme(.dark)
    }
}
