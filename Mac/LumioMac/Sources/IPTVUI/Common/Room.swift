import AppKit
import IPTVCore
import SwiftUI

/// What a page has selected or open, for the window to take its color from.
struct RoomSubject: Hashable {
    var name: String
    var image: URL?

    init?(_ channel: ChannelListItem?) {
        guard let channel else { return nil }
        (name, image) = (channel.name, channel.logoURL)
    }

    /// A movie's or series' own page; the pages that lead there have nothing selected.
    init?(_ route: VODRoute?) {
        switch route {
        case .movie(let item), .series(let item): (name, image) = (item.displayName, item.posterURL)
        case .category, nil: return nil
        }
    }
}

/// The light a window is in: Lumio's blue, until the page on screen has something selected or open.
/// Pages say what that is with `.lights(_:by:)`.
@MainActor
@Observable
final class Room {
    private(set) var light = RoomLight.lumio
    @ObservationIgnored private var following: RoomSubject?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Takes the color of the subject's picture. Without one (or with a grey one) it's the steady
    /// color of its name; with no subject, Lumio's blue.
    fileprivate func follow(_ subject: RoomSubject?) {
        guard subject != following else { return }
        following = subject
        task?.cancel()
        guard let subject else {
            light = .lumio
            return
        }
        let name = subject.name
        guard let url = subject.image else {
            light = RoomLight(name: name)
            return
        }
        if let image = ImageCache.shared.cached(url) {
            light = image.roomLight ?? RoomLight(name: name)
            return
        }
        task = Task { [weak self] in
            let image = await ImageCache.shared.image(for: url, maxPixelSize: 128)
            guard !Task.isCancelled else { return }
            self?.light = image?.roomLight ?? RoomLight(name: name)
        }
    }
}

extension NSImage {
    /// The picture's main color, or nil if it has none.
    var roomLight: RoomLight? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let image = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return RoomLight(pixels: pixels)
    }
}

extension Color {
    init(_ color: ScreenColor) { self.init(.sRGB, red: color.red, green: color.green, blue: color.blue) }
}

extension NSColor {
    convenience init(_ color: ScreenColor) { self.init(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1) }
}

/// The wall of the room: lit around the picture, falling off to the corners.
struct RoomBackground: View {
    let room: Room
    /// For the sidebar, which covers the window's own wall with its material: the window's size, so
    /// its piece of wall carries on from the rest.
    var windowSize: CGSize? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        // With Increase Contrast the whole wall is the far corner's shade, where text stands out most.
        let near = Color(room.light.color(contrast == .increased ? .far : .near, dark: dark)), far = Color(room.light.color(.far, dark: dark))
        GeometryReader { geometry in
            let size = windowSize ?? geometry.size
            RadialGradient(colors: [near, far], center: UnitPoint(x: 0.68, y: 0.28), startRadius: size.height * 0.15,
                           endRadius: max(size.width, size.height) * 0.75)
                .frame(width: size.width, height: size.height)
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: room.light)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The glow behind a picture, like the light behind a TV. Put it in the picture's background.
struct RoomGlow: View {
    let room: Room
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 30, style: .continuous)
            .fill(Color(room.light.color(.glow, dark: colorScheme == .dark)))
            .padding(-14)
            .blur(radius: 46)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: room.light)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Where you are in something: a thin bar in the text color, so it suits every room.
struct RoomProgress: View {
    let value: Double

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(.primary.opacity(0.2))
            Capsule().fill(.primary).frame(width: geometry.size.width * min(1, max(0, value)))
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(min(1, max(0, value)) * 100)) percent")
    }
}

extension View {
    /// Lights the window by what this page has selected or open; nil is Lumio's blue. Every page of
    /// the main window needs one (or a page inside it), so the last page's color doesn't stay.
    /// - Parameter active: false when a page inside this one says it instead.
    func lights(_ room: Room, by subject: RoomSubject?, active: Bool = true) -> some View {
        // Tied to the page on screen, not to its model: models outlive their pages.
        onChange(of: active ? .some(subject) : RoomSubject??.none, initial: true) { _, now in
            if let now { room.follow(now) }
        }
    }

    /// For a page that scrolls up under the toolbar, which has no background of its own here: the
    /// page fades out behind the title and buttons instead of running into them.
    func fadesUnderToolbar() -> some View { modifier(FadesUnderToolbar()) }
}

private struct FadesUnderToolbar: ViewModifier {
    @State private var toolbarHeight: CGFloat = 52

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.safeAreaInsets.top, initial: true) { toolbarHeight = geometry.safeAreaInsets.top }
                }
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: toolbarHeight + 6)
                    Color.black
                }
                .ignoresSafeArea()
            }
    }
}
