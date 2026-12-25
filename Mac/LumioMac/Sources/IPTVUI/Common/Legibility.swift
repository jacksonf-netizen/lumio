import AppKit
import SwiftUI

// What keeps the app readable and usable for everyone: colors that show on a pale room as well as a
// dark one, names for buttons that are only a picture, and outlines when the Mac is set to Increase Contrast.

extension NSColor {
    /// The star of a favorite. The system's yellow all but disappears on a pale room.
    static let favorite = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemYellow
            : NSColor(srgbRed: 0.60, green: 0.38, blue: 0, alpha: 1)
    }
}

extension NSAppearance {
    /// The Mac is set to Increase Contrast (for what's drawn with AppKit).
    var isHighContrast: Bool {
        let high: [NSAppearance.Name] = [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "highContrast") { return true }
        #endif
        return bestMatch(from: high + [.aqua, .darkAqua]).map(high.contains) ?? false
    }
}

extension Color {
    static let favorite = Color(nsColor: .favorite)
}

/// A problem, in words: the color is only on the icon, as orange or red text is hard to read.
struct ProblemLabel: View {
    let text: String
    var systemImage = "exclamationmark.triangle.fill"
    var color: Color = .orange

    init(_ text: String, systemImage: String = "exclamationmark.triangle.fill", color: Color = .orange) {
        (self.text, self.systemImage, self.color) = (text, systemImage, color)
    }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(color)
        }
        .font(.caption)
    }
}

extension View {
    /// Names a button that's only a picture: its tooltip, and what VoiceOver says. (Left alone,
    /// VoiceOver reads the picture: "chevron up" for Previous Channel.)
    /// - Parameter key: the key that does the same, for the tooltip.
    func named(_ name: String, key: String? = nil) -> some View {
        help(key.map { "\(name) (\($0))" } ?? name).accessibilityLabel(name)
    }

    /// Draws an outline around a soft shape when the Mac is set to Increase Contrast.
    func outlined(_ shape: some InsettableShape, selected: Bool = false) -> some View {
        modifier(ContrastOutline(shape: shape, selected: selected))
    }
}

#if DEBUG
extension View {
    /// `-highContrast YES`: this copy looks as it does with the Mac's Increase Contrast on. (An app
    /// can't ask for that appearance by name.)
    @ViewBuilder
    func highContrastIfTesting() -> some View {
        if UserDefaults.standard.bool(forKey: "highContrast") {
            environment(\._colorSchemeContrast, .increased)
        } else {
            self
        }
    }
}
#endif

private struct ContrastOutline<S: InsettableShape>: ViewModifier {
    let shape: S
    let selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if contrast == .increased {
                shape.strokeBorder(.primary.opacity(selected ? 1 : 0.55), lineWidth: selected ? 2 : 1)
                    .allowsHitTesting(false)
            }
        }
    }
}
