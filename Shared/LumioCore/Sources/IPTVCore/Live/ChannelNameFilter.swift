import Foundation

/// Finds the channels of a list whose name contains what's typed (or whose number is it), for the
/// filter above the channel list.
///
/// It runs on every key press, so the names are made ready once (lowercased, accents in one form)
/// and then compared byte by byte: about 2 ms for 55,000 channels, where asking Foundation to compare
/// each name without regard to case took 60. Build it again when the list changes.
public struct ChannelNameFilter: Sendable {
    private let channels: [ChannelListItem]
    private let names: [[UInt8]]

    public init(_ channels: [ChannelListItem]) {
        self.channels = channels
        names = channels.map { Self.ready($0.name) }
    }

    /// The matching channels, in the list's order; all of them when nothing is typed.
    public func matching(_ text: String) -> [ChannelListItem] {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return channels }
        let needle = Self.ready(query)
        let number = Int(query).flatMap { String($0) == query ? $0 : nil }
        var found: [ChannelListItem] = []
        for index in channels.indices
        where Self.contains(names[index], needle) || (number != nil && channels[index].number == number) {
            found.append(channels[index])
        }
        return found
    }

    /// Lowercased UTF-8, with accented letters written one way ("é" can be one character or two).
    private static func ready(_ text: String) -> [UInt8] {
        let lowered = text.lowercased()
        return Array(lowered.utf8.allSatisfy { $0 < 0x80 } ? lowered.utf8 : lowered.precomposedStringWithCanonicalMapping.utf8)
    }

    private static func contains(_ text: [UInt8], _ needle: [UInt8]) -> Bool {
        guard let first = needle.first else { return true }
        guard text.count >= needle.count else { return false }
        return text.withUnsafeBufferPointer { text in
            needle.withUnsafeBufferPointer { needle in
                for start in 0...(text.count - needle.count) where text[start] == first {
                    var offset = 1
                    while offset < needle.count, text[start + offset] == needle[offset] { offset += 1 }
                    if offset == needle.count { return true }
                }
                return false
            }
        }
    }
}
