import AppKit
import SwiftUI

/// SparkLab brand mark (DESIGN.md "Brand mark"). Copper and steel are mark-only tokens.
extension Color {
    static let markCopper = Color(hex: 0xC98A5A)
    static let markSteel = Color(hex: 0xAEBFB8)
    static let markDie = Color(hex: 0x101814)
}

/// Cards-only glyph for small sizes (16 to 32 pt). Geometry follows docs/design/icon/sparklab-icon-tiny.svg
/// (100-unit art): dark tile, copper-rimmed square at 16..84, three fanned steel cards, copper pin dot.
struct SparkMark: View {
    var size: CGFloat = 22

    var body: some View {
        let u = size / 100
        ZStack {
            RoundedRectangle(cornerRadius: 22 * u)
                .fill(LinearGradient(colors: [Color(hex: 0x16201B), Color.bg], startPoint: .top, endPoint: .bottom))
                .frame(width: 96 * u, height: 96 * u)
            RoundedRectangle(cornerRadius: 22 * u).stroke(Color.hairlineStrong, lineWidth: 1.5 * u).frame(width: 96 * u, height: 96 * u)
            RoundedRectangle(cornerRadius: 12 * u).fill(Color.surface).frame(width: 68 * u, height: 68 * u)
            RoundedRectangle(cornerRadius: 12 * u).stroke(Color.markCopper, lineWidth: 5 * u).frame(width: 68 * u, height: 68 * u)
            ForEach([-28.0, 0, 28], id: \.self) { angle in card(angle, u) }
            Circle().fill(Color.markCopper).frame(width: 6.4 * u, height: 6.4 * u).offset(x: -24 * u, y: -24 * u)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func card(_ angle: Double, _ u: CGFloat) -> some View {
        let k = 1.55 * u                       // card art scale
        let w = 24 * k, h = 34 * k
        return ZStack {
            RoundedRectangle(cornerRadius: 4 * k).fill(Color.markDie).frame(width: w, height: h)
            RoundedRectangle(cornerRadius: 4 * k).stroke(Color.markSteel, lineWidth: 2.6 * k).frame(width: w, height: h)
            RoundedRectangle(cornerRadius: 2.4 * k).stroke(Color.markCopper, lineWidth: 1.8 * k).frame(width: 17.2 * k, height: 27.2 * k)
            Circle().fill(Color.markCopper).frame(width: 7.2 * k, height: 7.2 * k)
        }
        .frame(width: w, height: h)
        // Art pivot is (50, 92); the card centre is 36 units above it, i.e. at y = 56, 6 units below the tile centre.
        .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 0.5 + (36 * u) / h))
        .offset(y: 6 * u)
    }
}

/// Large mark for empty states: the real app icon when the packaged app has one, else the glyph.
struct SparkAppIcon: View {
    var size: CGFloat = 84

    var body: some View {
        Group {
            if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().interpolation(.high)
            } else {
                SparkMark(size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Sidebar header: small mark and the brand name. Shared by the Servers and Directory sidebars.
struct SidebarBrand: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SparkMark(size: 22)
                Text("SparkLab").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.textStrong)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Rectangle().fill(Color.hairline).frame(height: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SparkLab")
        .accessibilityAddTraits(.isHeader)
    }
}
