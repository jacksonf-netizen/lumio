import AppKit
import IPTVCore
import SwiftUI

/// The light the main window is in: it follows the selected channel's logo, or the movie's poster.
@MainActor
@Observable
final class Room {
    private(set) var light = RoomLight.lumio
    @ObservationIgnored private var following: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Takes the color of `image`. Without one (or with a grey one) it's the steady color of `name`.
    func follow(name: String, image url: URL?) {
        let key = "\(name)|\(url?.absoluteString ?? "")"
        guard key != following else { return }
        following = key
        task?.cancel()
        guard let url else {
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

    var body: some View {
        let dark = colorScheme == .dark
        let near = Color(room.light.color(.near, dark: dark)), far = Color(room.light.color(.far, dark: dark))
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
