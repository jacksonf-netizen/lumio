import Foundation

/// What kind of programme something is, for the colors in the guide.
public enum GuideGenre: String, CaseIterable, Sendable {
    case sports, news, movies, kids, nature, music

    /// The color programmes of this kind have in the guide.
    public var light: RoomLight {
        switch self {
        case .sports: RoomLight(hue: 152, strength: 0.12)
        case .news: RoomLight(hue: 258, strength: 0.16)
        case .movies: RoomLight(hue: 302, strength: 0.16)
        case .kids: RoomLight(hue: 62, strength: 0.11)
        case .nature: RoomLight(hue: 205, strength: 0.09)
        case .music: RoomLight(hue: 2, strength: 0.16)
        }
    }

    /// The starts of words that give a kind away. (Starts, so "sport" finds "Sports" but not "Transport".)
    private static let words: [(GuideGenre, [String])] = [
        (.sports, ["sport", "espn", "football", "soccer", "basketball", "baseball", "hockey", "tennis", "golf", "racing", "boxing",
                   "nfl", "nba", "mlb", "nhl", "ufc"]),
        (.news, ["news", "weather", "current affairs", "nachrichten", "noticias"]),
        (.movies, ["movie", "film", "cinema", "cine"]),
        (.kids, ["kid", "child", "cartoon", "animation", "toon", "junior", "kinder"]),
        (.nature, ["nature", "wildlife", "documentar", "factual", "science", "discovery", "doku"]),
        (.music, ["music", "concert", "musik", "musica"]),
    ]

    /// The kind named first in a guide category, a group or a channel name, or nil if none is.
    public init?(_ text: String) {
        let text = " " + String(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .map { $0.isLetter || $0.isNumber ? $0 : " " })
        var first: (GuideGenre, String.Index)?
        for (genre, starts) in Self.words {
            for start in starts {
                guard let found = text.range(of: " " + start)?.lowerBound, found < first?.1 ?? text.endIndex else { continue }
                first = (genre, found)
            }
        }
        guard let first else { return nil }
        self = first.0
    }
}
