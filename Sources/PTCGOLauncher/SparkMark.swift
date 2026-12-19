import AppKit
import SwiftUI

/// SparkLab brand mark (DESIGN.md "Brand mark"). Copper and steel are mark-only tokens.
extension Color {
    static let markCopper = Color(hex: 0xC98A5A)
    static let markSteel = Color(hex: 0xAEBFB8)
    static let markDie = Color(hex: 0x101814)
}

/// Cards-only glyph for small sizes (16 to 32 pt): copper-rimmed square, three fanned steel cards.
struct SparkMark: View {
    var size: CGFloat = 22

    var body: some View {
        let u = size / 100
        ZStack {
            RoundedRectangle(cornerRadius: 12 * u).fill(Color.surface)
            RoundedRectangle(cornerRadius: 12 * u).strokeBorder(Color.markCopper, lineWidth: 5 * u)
            ForEach([-28.0, 0, 28], id: \.self) { angle in card(angle, u) }
            Circle().fill(Color.markCopper).frame(width: 6.4 * u, height: 6.4 * u).offset(x: -34 * u, y: -34 * u)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func card(_ angle: Double, _ u: CGFloat) -> some View {
        let w = 24 * 1.55 * u, h = 34 * 1.55 * u
        return ZStack {
            RoundedRectangle(cornerRadius: 4 * 1.55 * u).fill(Color.markDie)
            RoundedRectangle(cornerRadius: 4 * 1.55 * u).strokeBorder(Color.markSteel, lineWidth: 2.6 * 1.55 * u)
            RoundedRectangle(cornerRadius: 2.4 * 1.55 * u).strokeBorder(Color.markCopper, lineWidth: 1.8 * 1.55 * u).padding(3.4 * 1.55 * u)
            Circle().fill(Color.markCopper).frame(width: 7.2 * 1.55 * u, height: 7.2 * 1.55 * u)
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
    }
}
