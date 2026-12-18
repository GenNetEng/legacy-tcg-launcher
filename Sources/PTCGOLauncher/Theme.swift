import LauncherCore
import SwiftUI

/// Tokens from DESIGN.md (sparklab dark palette, system fonts).
extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
    static let bg = Color(hex: 0x0A0E0C)
    static let surface = Color(hex: 0x131A16)
    static let raised = Color(hex: 0x1A231E)
    static let hairline = Color(hex: 0x1C2621)
    static let hairlineStrong = Color(hex: 0x2A3730)
    static let textBody = Color(hex: 0xC4D1CC)
    static let textStrong = Color(hex: 0xE4EDE8)
    static let textMuted = Color(hex: 0xC4D1CC, opacity: 0.65)
    static let primaryTeal = Color(hex: 0x5A9E8A)
    static let primaryHi = Color(hex: 0x6FB39F)
    static let onPrimary = Color(hex: 0x0A0E0C)
    static let warnYellow = Color(hex: 0xFFD700)
    static let offlineRed = Color(hex: 0xE8604C)
}

extension StatusTint {
    var color: Color {
        switch self {
        case .online: .primaryTeal
        case .warning: .warnYellow
        case .offline: .offlineRed
        case .neutral: .textMuted
        }
    }
}

/// Dot shape differs per state, so color is never the only signal.
struct StatusDot: View {
    let symbol: StatusSymbol
    let tint: StatusTint
    let label: String
    var size: CGFloat = 10

    init(presentation: ServerStatusPresentation, size: CGFloat = 10) {
        self.init(symbol: presentation.symbol, tint: presentation.tint, label: presentation.accessibilityLabel, size: size)
    }

    init(symbol: StatusSymbol, tint: StatusTint, label: String, size: CGFloat = 10) {
        self.symbol = symbol; self.tint = tint; self.label = label; self.size = size
    }

    var body: some View {
        Group {
            switch symbol {
            case .circle: Circle().fill(tint.color)
            case .halfCircle:
                ZStack {
                    Circle().strokeBorder(tint.color, lineWidth: 1.5)
                    HalfDisc().fill(tint.color)
                }
            case .cross:
                ZStack {
                    Circle().fill(tint.color)
                    Image(systemName: "xmark").font(.system(size: 6, weight: .black)).foregroundStyle(Color.bg)
                }
            case .diamond: RoundedRectangle(cornerRadius: 2).fill(tint.color).rotationEffect(.degrees(45)).scaleEffect(0.85)
            case .hollow: Circle().strokeBorder(tint.color, lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}

/// Amber notice box used by the import and Directory sheets.
struct WarningBox<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .foregroundStyle(Color(hex: 0xE8D88A)).padding(.horizontal, 10).padding(.vertical, 8)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.warnYellow.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.warnYellow.opacity(0.35)))
    }
}

/// Left half of a disc: the "starting" dot.
struct HalfDisc: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// One height and radius for every button. Primary = filled, secondary = outlined, ghost = text.
struct AppButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = switch kind { case .primary: .onPrimary; case .secondary: .textStrong; case .ghost: .primaryHi }
        let bg: Color = switch kind { case .primary: .primaryTeal; case .secondary: .raised; case .ghost: .clear }
        configuration.label
            .font(.system(size: 13, weight: kind == .primary ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, kind == .ghost ? 8 : 14)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(kind == .secondary ? Color.hairlineStrong : .clear))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct PlayButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.onPrimary : .textMuted)
            .frame(minWidth: 230, minHeight: 52)
            .background(RoundedRectangle(cornerRadius: 8).fill(enabled ? Color.primaryTeal : .raised))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(enabled ? .clear : Color.hairlineStrong))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Flat bg with 28 pt grid-paper lines.
struct GridPaper: View {
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += 28 }
            var y: CGFloat = 0
            while y <= size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += 28 }
            ctx.stroke(path, with: .color(.white.opacity(0.035)), lineWidth: 1)
        }
        .background(Color.bg)
        .accessibilityHidden(true)
    }
}

/// Bordered input for the Edit tab.
struct FieldChrome: ViewModifier {
    var invalid = false
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .foregroundStyle(Color.textStrong)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.bg))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(invalid ? Color.offlineRed : .hairlineStrong, lineWidth: invalid ? 1.5 : 1))
    }
}
extension View { func fieldChrome(invalid: Bool = false) -> some View { modifier(FieldChrome(invalid: invalid)) } }
