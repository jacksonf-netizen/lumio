import Foundation
import Testing
@testable import IPTVCore

@Suite("Room light")
struct RoomLightTests {
    private func picture(_ parts: [(count: Int, rgba: [UInt8])]) -> [UInt8] {
        parts.flatMap { part in (0..<part.count).flatMap { _ in part.rgba } }
    }

    @Test func aLogoGivesItsOwnColor() throws {
        // Mostly white, with a red name on it.
        let red = try #require(RoomLight(pixels: picture([(700, [255, 255, 255, 255]), (200, [204, 0, 0, 255]), (50, [0, 90, 200, 255])])))
        #expect((10...45).contains(red.hue))
        let blue = try #require(RoomLight(pixels: picture([(100, [20, 80, 220, 255])])))
        #expect((240...280).contains(blue.hue))
    }

    @Test func greyPicturesHaveNoColor() {
        #expect(RoomLight(pixels: []) == nil)
        #expect(RoomLight(pixels: picture([(400, [255, 255, 255, 255]), (400, [0, 0, 0, 255]), (100, [128, 128, 128, 255])])) == nil)
        // See-through pixels don't count, whatever color they hide; nor do a few stray ones.
        #expect(RoomLight(pixels: picture([(400, [255, 255, 255, 255]), (400, [255, 0, 0, 0])])) == nil)
        #expect(RoomLight(pixels: picture([(400, [255, 255, 255, 255]), (3, [255, 0, 0, 255])])) == nil)
    }

    @Test func aNameKeepsItsColor() {
        // Fixed numbers: the color must be the same after a relaunch, not just within one.
        #expect(RoomLight(name: "ESPN") == RoomLight(name: "espn"))
        #expect(Set(["ESPN", "News 24", "Cinema One", "Wild Earth", "Pulse"].map { RoomLight(name: $0).hue }).count == 5)
    }

    @Test func textIsReadableInEveryRoom() {
        func picture(_ random: inout SeededGenerator) -> [UInt8] {
            var pixels: [UInt8] = []
            for _ in 0..<random.int(0...60) {
                for _ in 0..<3 { pixels.append(UInt8(random.int(0...255))) }
                pixels.append(255)
            }
            return pixels
        }
        func withoutOnePixel(_ pixels: [UInt8]) -> [[UInt8]] {
            stride(from: 0, to: pixels.count, by: 4).map { start in
                var fewer = pixels
                fewer.removeSubrange(start..<start + 4)
                return fewer
            }
        }
        forAll(2_000, { picture(&$0) }, shrink: { withoutOnePixel($0) }) { pixels in
            guard let light = RoomLight(pixels: pixels) else { return nil }
            return unreadable(light)
        }
        for hue in 0..<360 {
            for strength in [0, 0.05, 0.1, 0.2] {
                let problem = unreadable(RoomLight(hue: Double(hue), strength: strength))
                #expect(problem == nil, "hue \(hue), strength \(strength): \(problem ?? "")")
            }
        }
    }

    /// What can't be read in this light, if anything.
    private func unreadable(_ light: RoomLight) -> String? {
        for shade in [RoomLight.Shade.near, .far] {
            let (dark, pale) = (light.color(shade, dark: true), light.color(shade, dark: false))
            if dark.contrast(with: .white) < 7 { return "white on dark \(shade): \(dark.contrast(with: .white))" }
            if pale.contrast(with: .black) < 7 { return "black on pale \(shade): \(pale.contrast(with: .black))" }
        }
        let contrast = light.block.contrast(with: .white)
        return contrast < 4.5 ? "white on a block: \(contrast)" : nil
    }

    @Test(arguments: [("Sports", GuideGenre.sports), ("US | ESPN 2 HD", .sports), ("News / Current affairs", .news), ("Movie / Drama", .movies),
                      ("Children's / Youth programmes", .kids), ("Education / Science / Factual topics", .nature), ("MÚSICA", .music),
                      ("Sports news", .sports)])
    func genresAreFoundByName(text: String, genre: GuideGenre) {
        #expect(GuideGenre(text) == genre)
    }

    @Test(arguments: ["", "Transport", "Entertainment", "Drama", "###", "Skids"])
    func otherThingsHaveNoGenre(text: String) {
        #expect(GuideGenre(text) == nil)
    }

    @Test func genreColorsAreReadableAndApart() {
        let hues = GuideGenre.allCases.map(\.light.hue).sorted()
        for (a, b) in zip(hues, hues.dropFirst() + [hues[0] + 360]) { #expect(b - a >= 40) }
        for genre in GuideGenre.allCases { #expect(genre.light.block.contrast(with: .white) >= 4.5) }
    }
}
