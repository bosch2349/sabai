import AppKit
import SwiftUI

extension Color {
    /// Sabai green: #0B5C4A in light mode, a lighter green in dark mode.
    static let sabai = dynamic(light: (11, 92, 74), dark: (43, 140, 115))
    /// Warnings such as a trial that is ending: dark amber in light mode, light amber in dark mode.
    static let sabaiAmber = dynamic(light: (122, 75, 0), dark: (240, 179, 90))

    private static func dynamic(light: (Int, Int, Int), dark: (Int, Int, Int)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
        })
    }
}

struct SabaiButtonStyle: ButtonStyle {
    var prominent = true
    var small = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .padding(.horizontal, small ? 10 : 14).padding(.vertical, small ? 4 : 7)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(prominent ? Color.sabai : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay { if !prominent { RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.5)) } }
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}

extension View {
    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.3)))
    }
}
