import LauncherCore
import SwiftUI

extension ClientPatchCard.Tint {
    var color: Color {
        switch self {
        case .warning: .warnYellow
        case .ok: .primaryTeal
        case .failure: .offlineRed
        case .neutral: .textMuted
        }
    }
}

private extension ClientPatchCard.Symbol {
    /// A different shape per state, so colour is never the only signal.
    var systemName: String? {
        switch self {
        case .none: nil
        case .warning: "exclamationmark.triangle.fill"
        case .ok: "circle.fill"
        case .failure: "xmark"
        case .working: "arrow.triangle.2.circlepath"
        }
    }
}

/// The card on the Play tab for client patching: offer, installed, changed, failed, busy. Reuses the existing card shape and tokens.
struct ClientPatchCardView: View {
    let card: ClientPatchCard
    let act: (ClientPatchCard.ButtonID) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let name = card.symbol.systemName {
                Image(systemName: name).foregroundStyle(card.tint.color).frame(width: 16).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(card.title).fontWeight(.semibold).foregroundStyle(Color.textStrong)
                if !card.body.isEmpty { Text(card.body).foregroundStyle(Color.textStrong).fixedSize(horizontal: false, vertical: true) }
                if !card.note.isEmpty { Text(card.note).foregroundStyle(Color.textMuted).fixedSize(horizontal: false, vertical: true) }
                if card.primary != nil || card.secondary != nil {
                    HStack(spacing: 8) {
                        if let b = card.primary { button(b, kind: .primary) }
                        if let b = card.secondary { button(b, kind: .secondary) }
                    }.padding(.top, 6)
                }
            }
        }
        .padding(12).frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(card.tint.color.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(card.tint.color.opacity(0.5)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.accessibilityLabel)
    }

    private func button(_ b: ClientPatchCard.Button, kind: AppButtonStyle.Kind) -> some View {
        Button(b.title) { act(b.id) }
            .buttonStyle(AppButtonStyle(kind: kind))
            .disabled(card.buttonsDisabled)
            .accessibilityLabel(b.title.replacingOccurrences(of: "…", with: ""))
    }
}

/// Shared sheet chrome: surface, 10 pt radius, Cancel is the default button (Return), Escape cancels.
private struct SheetButtons: View {
    let defaultAction: SheetDefault
    let cancelTitle: String
    let confirmTitle: String
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            let cancelIsDefault = defaultAction == .cancel
            Button(cancelTitle, action: cancel)
                .buttonStyle(AppButtonStyle(kind: .secondary))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primaryTeal, lineWidth: cancelIsDefault ? 1.5 : 0)) // marks the default button
                .keyboardShortcut(cancelIsDefault ? .defaultAction : nil)
                .accessibilityLabel(cancelIsDefault ? "\(cancelTitle), default" : cancelTitle)
            Button(confirmTitle, action: confirm)
                .buttonStyle(AppButtonStyle(kind: .secondary))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primaryTeal, lineWidth: cancelIsDefault ? 0 : 1.5))
                .keyboardShortcut(cancelIsDefault ? nil : .defaultAction)
                .accessibilityLabel(cancelIsDefault ? confirmTitle : "\(confirmTitle), default")
        }
    }
}

struct ConsentSheetView: View {
    let sheet: ConsentSheet
    let cancel: () -> Void
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(sheet.title).font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(Color.textStrong)
            Text(sheet.intro).foregroundStyle(Color.textStrong).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(sheet.rows, id: \.label) { row in
                    GridRow {
                        Text(row.label).font(.system(size: 11)).foregroundStyle(Color.textMuted).frame(width: 64, alignment: .leading)
                        Text(row.value).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.textStrong)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.bg))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.hairlineStrong))
            Text(sheet.footer).font(.system(size: 12)).foregroundStyle(Color.textMuted).fixedSize(horizontal: false, vertical: true)
            SheetButtons(defaultAction: sheet.defaultAction, cancelTitle: sheet.cancelTitle, confirmTitle: sheet.confirmTitle, cancel: cancel, confirm: apply)
        }
        .onExitCommand(perform: cancel)
        .font(.system(size: 13)).padding(20).frame(width: 580).background(Color.surface).preferredColorScheme(.dark)
        .accessibilityElement(children: .contain).accessibilityLabel(sheet.accessibilityLabel)
    }
}

struct RestoreSheetView: View {
    let sheet: RestoreSheet
    let cancel: () -> Void
    let restore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(sheet.title).font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(Color.textStrong)
            Text(sheet.body).foregroundStyle(Color.textStrong).fixedSize(horizontal: false, vertical: true)
            SheetButtons(defaultAction: sheet.defaultAction, cancelTitle: sheet.cancelTitle, confirmTitle: sheet.confirmTitle, cancel: cancel, confirm: restore)
        }
        .onExitCommand(perform: cancel)
        .font(.system(size: 13)).padding(20).frame(width: 440).background(Color.surface).preferredColorScheme(.dark)
        .accessibilityElement(children: .contain).accessibilityLabel(sheet.accessibilityLabel)
    }
}
