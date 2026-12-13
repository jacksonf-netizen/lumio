import Foundation

/// Groups channels from different providers that are "the same channel" into logical channels.
///
/// Rules, in order:
/// 1. Channels with the same EPG id belong together (`epg:<id>`).
/// 2. Channels without an EPG id join a group whose normalised name matches, or form a name group
///    (`name:<normalised>`).
/// 3. A logical channel never holds two channels from the same provider. When a provider has
///    several channels sharing a key (e.g. "BBC One HD" and "BBC One SD" with one EPG id), they are
///    split by quality (`…|hd`, `…|sd`) and then by position.
/// 4. Manual overrides win: `unlink` makes a channel stand alone; `link` forces it into a target.
///
/// The function is pure and deterministic: same input, same output, regardless of input order.
public enum ChannelMatcher {
    public struct Input: Sendable {
        public var channel: Channel
        /// Provider priority (lower = preferred); decides whose name and logo a group shows.
        public var providerPriority: Int

        public init(channel: Channel, providerPriority: Int) {
            self.channel = channel
            self.providerPriority = providerPriority
        }
    }

    /// A channel with what its name says, worked out once.
    struct Named: Sendable {
        var channel: Channel
        var name: String
        var quality: String
        var display: String
    }

    public struct Output: Sendable, Equatable {
        public var logicalChannels: [LogicalChannel]
        public var members: [LogicalChannelMember]
    }

    public static func match(_ inputs: [Input], overrides: [ChannelLinkOverride] = []) -> Output {
        // Stable order: preferred providers first, then provider order, then stream id.
        let ordered = inputs.sorted {
            ($0.providerPriority, $0.channel.providerID.rawValue, $0.channel.sortIndex, $0.channel.streamID)
                < ($1.providerPriority, $1.channel.providerID.rawValue, $1.channel.sortIndex, $1.channel.streamID)
        }
        // Cleaning up the names is most of the work, and each is independent of the rest.
        let sorted = ordered.concurrentMap { Named(channel: $0.channel, name: normalizedName($0.channel.name), quality: qualityTag($0.channel.name),
                                                     display: displayName($0.channel.name)) }
        let overrideByChannel = Dictionary(
            overrides.map { (SourceKey($0.providerID, $0.streamID), $0) }, uniquingKeysWith: { _, last in last })

        var groups: [String: Group] = [:]
        var order: [String] = []
        // Groups the user linked a channel into: any channel may join those, that's what linking is for.
        let linked = Set(overrides.compactMap { $0.action == .link ? $0.targetLogicalChannelID : nil })
        func group(_ id: String) -> Group? { groups[id] }
        func add(_ input: Named, to id: String) {
            if groups[id] == nil {
                groups[id] = Group(id: id)
                order.append(id)
            }
            groups[id]!.members.append(input)
        }

        // Name key → group ids created from EPG ids, so EPG-less channels can join them.
        var nameIndex: [String: [String]] = [:]
        // Base key → the base group and its variants, in creation order.
        var families: [String: [String]] = [:]
        var deferredByName: [Named] = []

        // Pass 1: overrides and EPG-keyed channels.
        for input in sorted {
            let source = SourceKey(input.channel.providerID, input.channel.streamID)
            if let override = overrideByChannel[source] {
                switch override.action {
                case .unlink:
                    add(input, to: "solo:\(input.channel.providerID.rawValue):\(input.channel.streamID)")
                case .link:
                    if let target = override.targetLogicalChannelID, !target.isEmpty {
                        add(input, to: target)
                    } else {
                        add(input, to: "solo:\(input.channel.providerID.rawValue):\(input.channel.streamID)")
                    }
                }
                continue
            }
            guard let epg = input.channel.epgChannelID.map(EPGKey.normalize), !epg.isEmpty else {
                deferredByName.append(input)
                continue
            }
            let base = "epg:\(epg)"
            let id = slot(for: input, base: base, groups: groups, linked: linked, families: &families)
            add(input, to: id)
            let name = input.name
            if !name.isEmpty, !(nameIndex[name]?.contains(id) ?? false) {
                nameIndex[name, default: []].append(id)
            }
        }

        // Pass 2: channels without an EPG id.
        for input in deferredByName {
            let name = input.name
            guard !name.isEmpty else {
                add(input, to: "solo:\(input.channel.providerID.rawValue):\(input.channel.streamID)")
                continue
            }
            let quality = input.quality
            // Prefer an existing group with the same name that this provider isn't in yet,
            // matching quality when there is a choice.
            let candidates = (nameIndex[name] ?? []) + (families["name:\(name)"] ?? [])
            let joinable = candidates.filter { id in
                guard let g = group(id) else { return false }
                return !g.contains(provider: input.channel.providerID)
            }
            if let id = joinable.first(where: { groups[$0]?.quality == quality }) ?? joinable.first {
                add(input, to: id)
            } else {
                let id = slot(for: input, base: "name:\(name)", groups: groups, linked: linked, families: &families)
                add(input, to: id)
                nameIndex[name, default: []].append(id)
            }
        }

        var logical: [LogicalChannel] = []
        var members: [LogicalChannelMember] = []
        for id in order {
            guard let g = groups[id], let lead = g.members.first else { continue }
            logical.append(LogicalChannel(
                id: id,
                name: lead.display,
                logoURL: g.members.lazy.compactMap(\.channel.logoURL).first))
            for member in g.members {
                members.append(LogicalChannelMember(logicalChannelID: id, providerID: member.channel.providerID,
                                                    streamID: member.channel.streamID))
            }
        }
        return Output(logicalChannels: logical, members: members)
    }

    /// Picks the group for `input` among `base` and its variants ("base|hd", "base#2"…):
    /// a group this provider isn't in yet, preferring one with the same quality tag.
    private static func slot(for input: Named, base: String, groups: [String: Group], linked: Set<String>,
                             families: inout [String: [String]]) -> String {
        let provider = input.channel.providerID
        let quality = input.quality
        let family = families[base] ?? []
        let free = family.filter { !(groups[$0]?.contains(provider: provider) ?? false) }

        func compatible(_ id: String) -> Bool {
            let other = groups[id]?.quality ?? ""
            return other == quality || other.isEmpty || quality.isEmpty
        }
        if let exact = free.first(where: { groups[$0]?.quality == quality }) { return exact }
        if let loose = free.first(where: compatible) { return loose }

        var id = family.isEmpty ? base : (quality.isEmpty ? base : "\(base)|\(quality)")
        var n = 2
        // The ID may also be in use outside this family: one channel's guide ID can be "bbc1|hd", the
        // name a variant of "bbc1" gets.
        while family.contains(id) || (!linked.contains(id) && groups[id]?.contains(provider: provider) == true) {
            id = "\(base)#\(n)"
            n += 1
        }
        families[base, default: []].append(id)
        return id
    }

    struct Group {
        let id: String
        var members: [Named] = []

        func contains(provider: ProviderID) -> Bool {
            members.contains { $0.channel.providerID == provider }
        }

        var quality: String { members.first?.quality ?? "" }
    }

    struct SourceKey: Hashable {
        let providerID: ProviderID
        let streamID: Int
        init(_ providerID: ProviderID, _ streamID: Int) {
            self.providerID = providerID
            self.streamID = streamID
        }
    }

    // MARK: Name normalisation

    private static let qualityTokens: [String: String] = [
        "4k": "uhd", "uhd": "uhd", "2160p": "uhd", "ᵁᴴᴰ": "uhd",
        "fhd": "fhd", "1080p": "fhd", "1080i": "fhd", "ᶠᴴᴰ": "fhd",
        "hd": "hd", "720p": "hd", "ᴴᴰ": "hd", "ʰᵈ": "hd",
        "sd": "sd", "576p": "sd", "480p": "sd",
    ]
    /// Raised marks, also found joined to a word ("SportᵁᴴᴰX"). In this order, as "ᵁᴴᴰ" contains "ᴴᴰ".
    private static let raisedMarks = [("ᵁᴴᴰ", "uhd"), ("ᶠᴴᴰ", "fhd"), ("ᴴᴰ", "hd"), ("ʰᵈ", "hd")]
    private static let noiseTokens: Set<String> = [
        "hevc", "h265", "h264", "x265", "x264", "50fps", "60fps", "25fps", "fps", "raw", "vip", "backup",
        "multi", "multisub", "live", "tv", "channel", "hdr", "dolby", "ac3", "eac3",
    ]

    /// Lowercased, quality/noise tags and country prefixes removed, punctuation stripped.
    /// Keeps "+1" style timeshift markers so "ITV +1" never merges with "ITV".
    public static func normalizedName(_ name: String) -> String {
        var text = stripCountryPrefix(name)
        // Bracketed tags: "[VIP]", "(Backup)", "{UK}".
        text = removingBracketed(text)
        text = text.replacingOccurrences(of: "+", with: " plus")
        text = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        text = text.lowercased()
        let tokens = text
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { qualityTokens[$0] == nil && !noiseTokens.contains($0) }
        // Glue "plus" to the following number: "plus 1" → "plus1".
        var result: [String] = []
        for token in tokens {
            if let last = result.last, last == "plus", token.allSatisfy(\.isNumber) {
                result[result.count - 1] = "plus\(token)"
            } else {
                result.append(token)
            }
        }
        return result.joined(separator: " ")
    }

    /// "uhd", "fhd", "hd", "sd" or "" (unknown).
    public static func qualityTag(_ name: String) -> String {
        let lowered = name.lowercased()
        let tokens = lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for preferred in ["uhd", "fhd", "hd", "sd"] {
            if tokens.contains(where: { qualityTokens[$0] == preferred }) { return preferred }
        }
        return raisedMarks.first { name.contains($0.0) }?.1 ?? ""
    }

    /// A tidy display name: country prefix removed, original casing kept.
    static func displayName(_ name: String) -> String {
        let stripped = stripCountryPrefix(name).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? name : stripped
    }

    /// 3–4 letter region prefixes seen in IPTV channel names. Any 2-letter code is also accepted.
    private static let longRegionPrefixes: Set<String> = [
        "USA", "CAN", "GER", "DEU", "FRA", "ITA", "ESP", "NED", "NLD", "POR", "POL", "TUR", "IND", "PAK",
        "AUS", "IRL", "SWE", "NOR", "DEN", "FIN", "GRE", "ROM", "BUL", "HUN", "CZE", "SRB", "CRO", "SUI",
        "AUT", "RUS", "UKR", "BRA", "MEX", "LAT", "ARA", "ARB", "AFR", "EXYU", "ASIA", "CARI",
    ]

    /// Removes "UK:", "UK |", "US - ", "|UK|", "[UK] ", "UK► ", "USA: " style region prefixes.
    /// Broadcaster names such as "BBC: One" are left alone.
    static func stripCountryPrefix(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        // An optional "[", "(" or "|", 2–4 capital letters, then at least one of "]", ")", "|", ":",
        // "-", "►", "»", and spaces. Scanned by hand: a Regex here took minutes over a big provider's
        // channels on a TV box.
        var index = trimmed.startIndex
        func skipSpaces() { while index < trimmed.endIndex, trimmed[index].isWhitespace { index = trimmed.index(after: index) } }
        if index < trimmed.endIndex, "[(|".contains(trimmed[index]) { index = trimmed.index(after: index) }
        skipSpaces()
        let codeStart = index
        while index < trimmed.endIndex, let ascii = trimmed[index].asciiValue, (65...90).contains(ascii) {
            index = trimmed.index(after: index)
        }
        let code = String(trimmed[codeStart..<index])
        guard (2...4).contains(code.count) else { return trimmed }
        skipSpaces()
        let separatorsStart = index
        while index < trimmed.endIndex, "])|:-►»".contains(trimmed[index]) { index = trimmed.index(after: index) }
        guard index > separatorsStart else { return trimmed }
        skipSpaces()
        guard code.count == 2 || longRegionPrefixes.contains(code) else { return trimmed }
        let rest = trimmed[index...]
        return rest.isEmpty ? trimmed : String(rest)
    }

    /// Each "[…]", "(…)" or "{…}" (to the first closing bracket of any kind) becomes a space.
    static func removingBracketed(_ text: String) -> String {
        let openers: Set<Character> = ["[", "(", "{"], closers: Set<Character> = ["]", ")", "}"]
        guard text.contains(where: openers.contains) else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if openers.contains(character),
               let close = text[text.index(after: index)...].firstIndex(where: closers.contains) {
                result.append(" ")
                index = text.index(after: close)
            } else {
                result.append(character)
                index = text.index(after: index)
            }
        }
        return result
    }
}

extension Array where Element: Sendable {
    /// `map` on all of the Mac's cores, for work where each element takes a while.
    func concurrentMap<T: Sendable>(_ transform: @Sendable (Element) -> T) -> [T] {
        let chunk = 512
        guard count > chunk else { return map(transform) }
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            nonisolated(unsafe) let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (count + chunk - 1) / chunk) { part in
                for index in (part * chunk)..<Swift.min((part + 1) * chunk, count) {
                    (base + index).initialize(to: transform(self[index]))
                }
            }
            initialized = count
        }
    }
}
