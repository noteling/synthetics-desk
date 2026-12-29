import AppKit
import DeskCore
import SwiftUI

/// One set of sizes and colors for the Chat screen, the same roles in light and dark.
enum DeskStyle {
    static let title = Font.system(size: 15, weight: .semibold)
    static let name = Font.system(size: 14, weight: .semibold)
    static let text = Font.system(size: 14)
    static let small = Font.system(size: 12)

    static let page = color(0xFFFFFF, 0x1E1F22)
    static let side = color(0xF5F5F7, 0x17181A)
    static let line = color(0xE1E1E6, 0x34353A)
    static let box = color(0xFFFFFF, 0x26272B)
    static let quiet = color(0x63646B, 0xA3A4AB)
    static let bad = color(0xC4271B, 0xFF7B72)
    static let good = color(0x1E8E5A, 0x4CC38A)
    static let amber = color(0xE08A00, 0xE5A33A)
    static let amberText = color(0x8F5600, 0xF0BC63)
    static let amberBack = color(0xFFF8EA, 0x2E2718)
    /// Dark on amber reads in both modes.
    static let onAmber = color(0x241600, 0x241600)

    private static let people = [0x5B6CC9, 0x2F8F6B, 0xB4603A, 0x8A5BB5, 0x3B82A8, 0xA8763B, 0xB24C74]
        .map { color($0, $0) }
    static let development = color(0x6D3BB8, 0x6D3BB8)
    static let owner = color(0x4A5568, 0x4A5568)

    /// The same person keeps the same color on every launch, so not hashValue.
    static func color(for id: String) -> Color {
        people[id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF } % people.count]
    }

    private static func color(_ light: Int, _ dark: Int) -> Color {
        func part(_ hex: Int, _ shift: Int) -> CGFloat { CGFloat(hex >> shift & 255) / 255 }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: part(hex, 16), green: part(hex, 8), blue: part(hex, 0), alpha: 1)
        })
    }
}

/// An initial on the person's color. The name is always next to it, so it isn't read aloud.
struct Avatar: View {
    let name: String
    let color: Color
    var size: CGFloat = 36

    init(_ person: ChatEmployee, size: CGFloat = 36) {
        self.init(id: person.id, name: person.name, size: size)
    }

    init(id: String, name: String, size: CGFloat) {
        self.name = name
        color = DeskStyle.color(for: id)
        self.size = size
    }

    private init(owner size: CGFloat) {
        name = "You"
        color = DeskStyle.owner
        self.size = size
    }
    static let you = Avatar(owner: 36)

    var body: some View {
        Text(name.prefix(1).uppercased())
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Shapes differ, so color isn't needed to tell them apart.
struct StatusMark: View {
    let state: EmployeeLight.State

    var body: some View {
        mark.frame(width: 11, height: 11)
    }

    @ViewBuilder private var mark: some View {
        switch state {
        case .free: Circle().fill(DeskStyle.good)
        case .busy: Circle().strokeBorder(DeskStyle.amber, lineWidth: 3)
        case .off:
            Circle().strokeBorder(DeskStyle.quiet, lineWidth: 1.5)
                .overlay { Rectangle().fill(DeskStyle.quiet).frame(width: 5, height: 1.5) }
        case .impaired: letter("!", DeskStyle.amber, DeskStyle.onAmber)
        case .checking, .unavailable: letter("?", DeskStyle.quiet, DeskStyle.page)
        case .needs: EmptyView() // The row says "Needs you" in words.
        }
    }

    private func letter(_ text: String, _ back: Color, _ front: Color) -> some View {
        Circle().fill(back).overlay {
            Text(text).font(.system(size: 9, weight: .heavy)).foregroundStyle(front)
        }
    }
}

struct Pill: View {
    let text: String
    let back: Color
    let front: Color

    static func needsYou(_ count: Int) -> Pill {
        Pill(text: count > 1 ? "Needs you · \(count)" : "Needs you", back: DeskStyle.amber, front: DeskStyle.onAmber)
    }

    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(front)
            .fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(back, in: Capsule())
    }
}
