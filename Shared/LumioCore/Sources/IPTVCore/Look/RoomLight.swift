import Foundation

/// A color on screen, each part 0 to 1 (sRGB).
public struct ScreenColor: Hashable, Sendable {
    public var red, green, blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let white = ScreenColor(red: 1, green: 1, blue: 1)
    public static let black = ScreenColor(red: 0, green: 0, blue: 0)

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    /// Contrast with `other`, as accessibility guidelines measure it: 1 (the same) to 21.
    public func contrast(with other: ScreenColor) -> Double {
        func luminance(_ c: ScreenColor) -> Double {
            0.2126 * Self.linear(c.red) + 0.7152 * Self.linear(c.green) + 0.0722 * Self.linear(c.blue)
        }
        let (a, b) = (luminance(self), luminance(other))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The color in OKLab, where equal steps look equally big: lightness, then two color axes.
    var lab: (l: Double, a: Double, b: Double) {
        let (r, g, b) = (Self.linear(red), Self.linear(green), Self.linear(blue))
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// Color with this lightness (0 to 1), strength and hue (degrees). Strengths no screen can show
    /// are weakened until one can.
    static func color(lightness: Double, strength: Double, hue: Double) -> ScreenColor {
        func attempt(_ strength: Double) -> [Double] {
            let a = strength * cos(hue * .pi / 180), b = strength * sin(hue * .pi / 180)
            let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
            return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s]
        }
        var strength = strength
        var parts = attempt(strength)
        while strength > 0.001, parts.contains(where: { $0 < -0.0001 || $0 > 1.0001 }) {
            strength *= 0.94
            parts = attempt(strength)
        }
        let shown = parts.map { encoded(min(1, max(0, $0))) }
        return ScreenColor(red: shown[0], green: shown[1], blue: shown[2])
    }
}

/// The light the window is in: a hue and how strong it is, taken from the logo or poster of what's
/// selected. The shades it gives are always readable under text, whatever the picture was.
public struct RoomLight: Hashable, Sendable {
    /// Degrees around the color wheel, 0 up to 360.
    public let hue: Double
    /// 0 (grey) to 0.2 (as strong as the app goes).
    public let strength: Double

    public init(hue: Double, strength: Double) {
        let turned = hue.truncatingRemainder(dividingBy: 360)
        self.hue = turned < 0 ? turned + 360 : turned
        self.strength = min(0.2, max(0, strength))
    }

    /// The blue-green of Lumio's icon, for when nothing is selected.
    public static let lumio = RoomLight(hue: 215, strength: 0.09)

    /// A steady color for something without a colorful picture: the same name always gets the same one.
    public init(name: String) {
        // Not Swift's own hash, which changes with every launch.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name.lowercased().utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        hash ^= hash >> 29
        self.init(hue: Double(hash % 360), strength: 0.11)
    }

    /// The main color of a picture, or nil if it's all but black, white and grey.
    /// - Parameter pixels: red, green, blue and opacity (0 to 255) for each pixel in turn.
    public init?(pixels: [UInt8]) {
        // Each colorful pixel votes for its hue, 10° at a time; stronger colors count for more.
        typealias Votes = (count: Double, weight: Double, a: Double, b: Double)
        var votes = [Votes](repeating: (0, 0, 0, 0), count: 36)
        var solid = 0, colorful = 0
        for start in stride(from: 0, to: pixels.count - pixels.count % 4, by: 4) where pixels[start + 3] >= 128 {
            solid += 1
            let lab = ScreenColor(red: Double(pixels[start]) / 255, green: Double(pixels[start + 1]) / 255,
                                  blue: Double(pixels[start + 2]) / 255).lab
            let strength = hypot(lab.a, lab.b)
            guard strength > 0.05 else { continue }
            colorful += 1
            let degrees = atan2(lab.b, lab.a) * 180 / .pi
            let slot = min(35, Int((degrees + 180) / 10))
            votes[slot].count += 1
            votes[slot].weight += strength
            votes[slot].a += lab.a
            votes[slot].b += lab.b
        }
        // A few colored pixels at the edge of a white logo aren't its color.
        guard colorful * 25 >= solid, colorful > 0 else { return nil }
        // Neighbours count too, so a hue that straddles two slots isn't beaten by a smaller one.
        // (Written out step by step: as one expression, older compilers give up on it.)
        func total(_ slot: Int) -> Votes {
            var sum = votes[slot]
            for neighbour in [(slot + 35) % 36, (slot + 1) % 36] {
                sum.count += votes[neighbour].count
                sum.weight += votes[neighbour].weight
                sum.a += votes[neighbour].a
                sum.b += votes[neighbour].b
            }
            return sum
        }
        let best = (0..<36).map(total).max { $0.weight < $1.weight }!
        self.init(hue: atan2(best.b, best.a) * 180 / .pi, strength: min(0.16, max(0.07, best.weight / best.count)))
    }

    public enum Shade: CaseIterable, Sendable {
        /// Right behind the picture, like the glow behind a TV. No text goes on it.
        case glow
        /// The wall nearest the picture.
        case near
        /// The far corners of the room.
        case far
    }

    public func color(_ shade: Shade, dark: Bool) -> ScreenColor {
        switch (shade, dark) {
        case (.glow, true): .color(lightness: 0.56, strength: strength * 1.25, hue: hue)
        case (.near, true): .color(lightness: 0.30, strength: strength * 0.75, hue: hue)
        case (.far, true): .color(lightness: 0.17, strength: strength * 0.22, hue: hue)
        case (.glow, false): .color(lightness: 0.78, strength: strength, hue: hue)
        case (.near, false): .color(lightness: 0.89, strength: strength * 0.45, hue: hue)
        case (.far, false): .color(lightness: 0.96, strength: strength * 0.12, hue: hue)
        }
    }

    /// A solid block of this color that white text reads well on (guide cells, missing posters).
    public var block: ScreenColor { .color(lightness: 0.49, strength: max(0.09, strength), hue: hue) }
}
