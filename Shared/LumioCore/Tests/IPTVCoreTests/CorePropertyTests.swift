import Foundation
import Testing
@testable import IPTVCore

/// Rules the core's plain functions rely on without saying so. Each names the bug or assumption it
/// stands for. The ones with a small enough input are checked for every input, not a sample.
@Suite("Properties: names and matching")
struct MatchingPropertyTests {
    static let providers = ["p0", "p1", "p2"].map { ProviderID($0) }

    static func channels(_ random: inout SeededGenerator) -> [ChannelMatcher.Input] {
        var used: Set<String> = []
        return random.list(0...14) { random in
            let provider = random.int(0...2)
            let channel = Channel(
                providerID: providers[provider], streamID: random.int(1...30),
                name: random.pick(["BBC One", "UK: BBC One HD", "BBC One SD", "BBC OneᵁᴴᴰX", "BBC ONE FHD", "ITV", "ITV +1", "HD", "", "ITV ᴴᴰ"]),
                epgChannelID: random.pick([nil, nil, "", "bbc1", "BBC1 ", "bbc1|hd", "bbc1|sd", "bbc1#2", "itv"]), sortIndex: random.int(0...3))
            return ChannelMatcher.Input(channel: channel, providerPriority: provider)
        }.filter { used.insert("\($0.channel.providerID)|\($0.channel.streamID)").inserted }
    }

    /// Rule 3 of `ChannelMatcher`. Breaking it hides a channel: lists show one row per group.
    @Test func aMergedChannelNeverHoldsOneProviderTwice() {
        forAll(3_000, Self.channels, shrink: dropOne) { inputs in
            let output = ChannelMatcher.match(inputs)
            let keys = output.members.map { "\($0.logicalChannelID) ← \($0.providerID)" }
            return Set(keys).count == keys.count ? nil : "a group holds a provider twice: \(keys)"
        }
    }

    @Test func everyChannelIsInOneGroupWhateverTheOrder() {
        forAll(1_000, { ($0.int(0...9_999), Self.channels(&$0)) }, shrink: { input in dropOne(input.1).map { (input.0, $0) } }) { seed, inputs in
            let output = ChannelMatcher.match(inputs)
            let members = output.members.map { "\($0.providerID)|\($0.streamID)" }
            guard members.count == inputs.count, Set(members).count == inputs.count else { return "\(members.count) members for \(inputs.count) channels" }
            guard Set(output.logicalChannels.map(\.id)).count == output.logicalChannels.count else { return "a group is listed twice" }
            guard Set(output.members.map(\.logicalChannelID)) == Set(output.logicalChannels.map(\.id)) else { return "groups and members disagree" }
            var random = SeededGenerator(seed: UInt64(seed))
            return ChannelMatcher.match(inputs.shuffled(using: &random)) == output ? nil : "the result depends on the order"
        }
    }

    /// Raised quality marks joined to a word ("SportᵁᴴᴰX"): "ᵁᴴᴰ" contains "ᴴᴰ", so looking the marks
    /// up in no fixed order gave UHD or HD by luck, differently each launch.
    @Test func joinedQualityMarksAreReadTheLongestFirst() {
        for (mark, quality) in [("ᵁᴴᴰ", "uhd"), ("ᶠᴴᴰ", "fhd"), ("ᴴᴰ", "hd"), ("ʰᵈ", "hd")] {
            for name in ["Sport\(mark)X", "Sport\(mark)", "Sport \(mark)", "\(mark)Sport"] {
                #expect(ChannelMatcher.qualityTag(name) == quality, "\(name)")
            }
        }
    }

    static let nameParts = ["UK", "USA", "BEE", "fr", "[", "(", "|", ":", " ", "-", "►", "]", ")", "ESPN", "HD", "ᴴᴰ", "+1", "+", "é", "1", "tv", "#"]

    @Test func cleanedNamesStayClean() {
        forAll(3_000, { $0.text(0...7, of: Self.nameParts) }, shrink: dropOne) { name in
            let clean = ChannelMatcher.normalizedName(name)
            if clean != clean.trimmingCharacters(in: .whitespaces) || clean.contains("  ") { return "stray spaces in “\(clean)”" }
            if ChannelMatcher.displayName(name).isEmpty, !name.isEmpty { return "no name left to show" }
            return RegionPrefix.strip(name).isEmpty && !name.isEmpty ? "no group name left to show" : nil
        }
    }

    /// The check for IDs that are already clean must agree with cleaning them.
    @Test func guideIDsNormaliseTheSameEitherWay() {
        forAll(3_000, { $0.chance(50) ? $0.anyText() : $0.text(0...5, of: ["a", "B", "1", ".", " ", "é", "|"]) }, shrink: dropOne) { id in
            let key = EPGKey.normalize(id)
            if key != id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() { return "“\(key)” isn't the cleaned ID" }
            return EPGKey.normalize(key) == key ? nil : "cleaning it twice changes it"
        }
    }

    /// The filter was rewritten for speed, so it's held to the plain definition: the same letters in a
    /// row, capitals aside. (Not to Foundation's search, which it replaced: that finds "1é" in "1ESPN"
    /// and misses "éр" in "éÉР". An ordinary test compares the two on real-looking names.)
    @Test func theChannelFilterFindsWhatWasTyped() {
        func finds(_ text: String, in name: String) -> Bool {
            let name = Array(name.lowercased()), text = Array(text.lowercased())
            return name.indices.contains { name[$0...].starts(with: text) }
        }
        let parts = ["espn", "ESPN", "é", "E\u{301}", "ç", "Ö", " ", "HD", "1", "р", "Р", "日", "+", "|", "a"]
        forAll(1_500, { (names: $0.list(1...5) { $0.text(0...5, of: parts) }, query: $0.text(1...3, of: parts)) }) { names, query in
            let wanted = query.trimmingCharacters(in: .whitespaces)
            let channels = names.enumerated().map { ChannelListSpeedTests.item($1, number: $0) }
            let right = wanted.isEmpty ? channels : channels.filter { finds(wanted, in: $0.name) || $0.number.map(String.init) == wanted }
            let new = ChannelNameFilter(channels).matching(query)
            return new == right ? nil : "found \(new.map(\.name)), not \(right.map(\.name))"
        }
    }
}

@Suite("Properties: following a renumbered provider")
struct RelinkPropertyTests {
    typealias Item = CatalogRelinker.Item
    static func show(_ items: [Item]) -> String { items.map { "\($0.id)=\($0.name)" }.joined(separator: ", ") }

    /// Nothing changed at the provider, so nothing in the library may move. Names that clean up to
    /// nothing ("HD", "#####") once made an item differ from itself.
    @Test func anUnchangedListLeavesTheLibraryAlone() {
        forAll(2_000, { random in
            (0..<random.int(1...16)).map { id in
                Item(id: String(id), name: random.pick(["#####", "HD", "VIP | 4K", "ESPN", "ESPN HD", "BBC One", "", "Channel \(id)"]),
                     epgID: random.pick([nil, nil, "", "espn.us"]), group: random.pick([nil, "US | Sports", "Other"]), year: random.pick([nil, 2001]))
            }
        }, shrink: dropOne) { items in
            let plan = CatalogRelinker.plan(old: items, new: items, referenced: Set(items.map(\.id)))
            return plan.isEmpty && plan.reused.isEmpty ? nil : "moves \(plan.moves), drops \(plan.drops), reused \(plan.reused) for \(Self.show(items))"
        }
    }

    @Test func everyChannelFollowsItsNewNumber() {
        forAll(500, { random -> [Int] in Array(0..<random.int(10...40)).shuffled(using: &random) }) { numbers in
            let old = numbers.indices.map { Item(id: String($0), name: "UK: Channel Number\($0)") }
            let new = numbers.indices.map { Item(id: String(numbers[$0]), name: "UK| CHANNEL NUMBER\($0) HD") }
            let plan = CatalogRelinker.plan(old: old, new: new, referenced: Set(old.map(\.id)))
            let stable = numbers.indices.filter { numbers[$0] == $0 }.count
            guard stable * 2 < numbers.count else { return nil }
            for index in numbers.indices where (plan.moves[String(index)] ?? String(index)) != String(numbers[index]) {
                return "channel \(index) is now \(numbers[index]) but went to \(plan.moves[String(index)] ?? "nowhere")"
            }
            return plan.drops.isEmpty ? nil : "dropped \(plan.drops)"
        }
    }

    @Test func movesOnlyLeadToItemsThatExist() {
        func items(_ random: inout SeededGenerator) -> [Item] {
            var seen: Set<String> = []
            return random.list(0...25) { random in
                Item(id: String(random.int(0...30)), name: random.pick(["US: ", "UK: ", ""]) + random.pick(["ESPN", "CNN", "HBO", "Fox", "HD", "ITV"]) + random.pick(["", " HD", " 2"]),
                     epgID: random.pick([nil, "espn", "cnn", "fox"]), year: random.pick([nil, nil, 1999, 2000]))
            }.filter { seen.insert($0.id).inserted }
        }
        forAll(2_000, { (items(&$0), items(&$0)) }) { old, new in
            let ids = Set(new.map(\.id)), referenced = Set(old.map(\.id))
            let plan = CatalogRelinker.plan(old: old, new: new, referenced: referenced)
            if !ids.isSuperset(of: plan.moves.values) { return "moved to an ID the provider doesn't have" }
            if !plan.drops.isDisjoint(with: plan.moves.keys) { return "an entry is both moved and dropped" }
            if !ids.isSuperset(of: plan.drops) { return "dropped an item that only disappeared" }
            for (a, b) in zip(old, new) where CatalogRelinker.same(a, b) != CatalogRelinker.same(b, a) { return "“same” depends on the order" }
            return nil
        }
    }
}

@Suite("Properties: guide files")
struct GuidePropertyTests {
    static func clean(_ bytes: [UInt8], cuts: [Int]) -> [UInt8] {
        var sanitizer = XMLSanitizer(), output: [UInt8] = [], start = 0
        for cut in cuts.map({ min($0, bytes.count) }).sorted() + [bytes.count] where cut >= start {
            output += sanitizer.process(bytes[start..<cut])
            start = cut
        }
        return output + sanitizer.finish()
    }

    static let pieces = ["&", "amp;", "&amp;", "&nbsp;", "&hellip;", "&#38;", "&#x1F;", "&#x10FFFF;", "&bogus;", "&verylongentityname;", "<", ">", "]]>", "<![CDATA[",
                         "]", "[", "!", "\u{1}", "\u{8}", "é", "日", " ", "a", ";", "#", "CDATA"]

    /// A guide is cleaned in blocks; where they fall mustn't matter. (Guides dropping halfway was a bug.)
    @Test func cleaningAGuideDoesntDependOnWhereItsCut() {
        forAll(5_000, { ($0.text(0...14, of: Self.pieces), $0.list(0...8) { $0.int(0...80) }) }, shrink: { input in
            dropOne(input.0).map { ($0, input.1) } + dropOne(input.1).map { (input.0, $0) }
        }) { text, cuts in
            let whole = Self.clean(Array(text.utf8), cuts: [])
            if Self.clean(Array(text.utf8), cuts: cuts) != whole { return "cut up: “\(String(decoding: Self.clean(Array(text.utf8), cuts: cuts), as: UTF8.self))”, whole: “\(String(decoding: whole, as: UTF8.self))”" }
            if whole.contains(where: { $0 < 0x20 && ![9, 10, 13].contains($0) }) { return "left a control character in" }
            return Self.clean(whole, cuts: []) == whole ? nil : "cleaning it twice changes it"
        }
    }

    static func titles(_ xml: String) throws -> [String] {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("property-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let staged = try XMLTVStaging.stage(source, chunkSize: 7)
        defer { try? FileManager.default.removeItem(at: staged) }
        var titles: [String] = []
        _ = XMLTVParser(onChannel: { _ in }, onProgramme: { titles.append($0.title) }).parse(fileAt: staged)
        return titles
    }

    /// However a correct guide writes a title, it's read as it was meant: escaped, or in a CDATA
    /// block, where "&" stands for itself.
    @Test func titlesAreReadAsWritten() throws {
        let pieces = ["Tom", " & ", "&amp;", "&nbsp;", "<b>", "Jerry", "é", "&", ";", "]", "\"", "R&B", "&#233;"]
        try forAll(400, { ($0.chance(50), $0.text(1...6, of: pieces)) }, shrink: { input in dropOne(input.1).map { (input.0, $0) } }) { cdata, title in
            let wanted = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wanted.isEmpty else { return nil }
            let body = cdata ? "<![CDATA[\(title)]]>"
                : title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            let read = try Self.titles("<tv><programme start=\"20260101000000\" stop=\"20260101010000\" channel=\"a\"><title>\(body)</title></programme></tv>")
            return read == [wanted] ? nil : "\(cdata ? "CDATA" : "escaped") “\(wanted)” was read as \(read)"
        }
    }

    /// Every day from 1900 to 2100 (32-bit boxes once crashed outside 1901–2038), against Foundation.
    @Test func everyDateMatchesTheCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        for year in 1900...2100 {
            for month in 1...12 {
                let first = try #require(calendar.date(from: DateComponents(year: year, month: month, day: 1)))
                let days = try #require(calendar.range(of: .day, in: .month, for: first)).count
                for day in 1...31 {
                    let parsed = XMLTVDate.parse(String(format: "%04d%02d%02d000000 +0000", year, month, day))
                    let wanted = day <= days ? first.addingTimeInterval(Double(day - 1) * 86_400) : nil
                    guard parsed == wanted else {
                        Issue.record("\(year)-\(month)-\(day): \(String(describing: parsed)), the calendar says \(String(describing: wanted))")
                        return
                    }
                }
            }
        }
    }

    @Test func offsetsShiftTheTime() {
        forAll(1_000, { ($0.int(0...23), $0.int(0...59), $0.int(0...59), $0.int(-14...14), $0.int(0...59)) }) { hour, minute, second, offset, offsetMinutes in
            let text = String(format: "20260615%02d%02d%02d %@%02d%02d", hour, minute, second, offset < 0 ? "-" : "+", abs(offset), offsetMinutes)
            let day = XMLTVDate.parse("20260615")!
            let shift = (offset < 0 ? -1 : 1) * (abs(offset) * 3600 + offsetMinutes * 60)
            return XMLTVDate.parse(text) == day.addingTimeInterval(Double(hour * 3600 + minute * 60 + second - shift)) ? nil : "\(text) is off"
        }
    }

    @Test func noTextCrashesTheDateOrEpisodeReader() {
        forAll(3_000, { $0.text(0...16, of: ["0", "1", "9", "99999999999999999999", "+", "-", " ", ".", "/", "é"]) }) { text in
            _ = XMLTVDate.parse(text)
            return XMLTVDate.readableEpisode(fromXMLTVNS: text).isEmpty && !text.isEmpty ? "no episode text" : nil
        }
    }
}

@Suite("Properties: addresses, logins and provider data")
struct InputPropertyTests {
    static let hosts = ["a.test", "B.Example.com", "203.0.113.7", "cdn-1.example.org"]
    static let paths = ["", "/", "//", "/c", "/c/", "/player_api.php", "/get.php/", "/c/xmltv.php", "/get.php/player_api.php", "/PLAYER_API.PHP//"]

    /// What's stored is read again later (editing a provider), so it has to come out unchanged.
    @Test func aCleanedServerAddressStaysTheSame() throws {
        try forAll(1_500, { random in
            random.pick(["", "http://", "HTTPS://", " http://"]) + random.pick(Self.hosts) + random.pick(["", ":8080", ":80"])
                + random.pick(Self.paths) + random.pick(["", "?type=m3u_plus", "#x"])
        }, shrink: dropOne) { text in
            guard let once = try? ServerURL.normalize(text) else { return nil }
            let twice = try ServerURL.normalize(once.absoluteString)
            return twice == once ? nil : "\(once), then \(twice)"
        }
    }

    /// Only the first link on a line used to be kept.
    @Test func everyPastedLinkIsKept() throws {
        try forAll(1_000, { random in
            let count = random.int(1...6)
            return ((0..<count).map { "\(random.pick(["http", "https"]))://s\($0).example.test:\(random.int(1...65_535))" },
                    random.pick([" ", ", ", "\n", "\r\n", " ; ", "  or  ", "\n\n"]))
        }) { links, separator in
            let read = try ServerURL.parseList(links.joined(separator: separator)).urls.map(\.absoluteString)
            return read == links ? nil : "\(links) joined by \(String(reflecting: separator)) read as \(read)"
        }
    }

    static func secret(_ random: inout SeededGenerator) -> String {
        "Q" + random.text(6...12, of: ["x", "7", "K", "+", "&", "%", "@", " ", "é", "/", "-", "=", "#", "?", "$", "\\", "."]) + "Q9"
    }

    /// A login never reaches the screen or the log, however the address around it is written.
    @Test func loginsNeverSurviveRedaction() {
        forAll(2_000, { (Self.secret(&$0), Self.secret(&$0), $0.int(0...5)) }) { username, password, style in
            let login = ProviderCredentials(username: username, password: password)
            let client = XtreamClient(serverURL: URL(string: "http://h.test:8080")!, credentials: login, transport: StubTransport())
            let stream = client.liveURL(streamID: 5, format: .ts).absoluteString
            let strict = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            let text = switch style {
            case 0: stream
            case 1: "failed to open \(stream) (HTTP 404)"
            case 2: "wrong login: \(username) / \(password)"
            case 3: #"{"username":"\#(username)","password":"\#(password)"}"#
            // An address inside another one, as a redirect or a proxy writes it.
            case 4: "redirected to http://proxy.test/?to=" + stream.addingPercentEncoding(withAllowedCharacters: strict)!
            default: "http://proxy.test/go%2F" + password.addingPercentEncoding(withAllowedCharacters: strict)! + "%2Findex"
            }
            let shown = CredentialRedactor.redact(text, credentials: [login])
            for secret in style == 5 ? [password] : [username, password] {
                let once = [strict, .urlPathAllowed, .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))].map { secret.addingPercentEncoding(withAllowedCharacters: $0)! }
                for form in [secret] + once + once.map({ $0.addingPercentEncoding(withAllowedCharacters: strict)! }) where shown.contains(form) { return "“\(form)” is still in: \(shown)" }
            }
            return CredentialRedactor.redact(shown, credentials: [login]) == shown ? nil : "masking it twice changes it"
        }
    }

    @Test func anyLoginReachesTheProviderUnchanged() throws {
        try forAll(1_000, { ($0.anyText(1...10), $0.anyText(1...10)) }) { username, password in
            // A login field can't hold these.
            guard ![username, password].contains(where: { [".", ".."].contains($0) || $0.contains("\0") }) else { return nil }
            let client = XtreamClient(serverURL: URL(string: "http://h.test")!, credentials: .init(username: username, password: password), transport: StubTransport())
            let parts = client.movieURL(streamID: 7, containerExtension: "mkv").absoluteString.components(separatedBy: "/")
            guard parts.count == 7 else { return "the address has \(parts.count) parts: \(parts)" }
            // The server gets bytes, so compare those. (Foundation's own decoding loses a byte order mark
            // at the start on some macOS versions.)
            func bytes(_ part: String) -> [UInt8] {
                var rest = Array(part.utf8)[...], bytes: [UInt8] = []
                while let byte = rest.popFirst() {
                    if byte == UInt8(ascii: "%"), let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) {
                        bytes.append(value)
                        rest = rest.dropFirst(2)
                    } else {
                        bytes.append(byte)
                    }
                }
                return bytes
            }
            return bytes(parts[4]) == Array(username.utf8) && bytes(parts[5]) == Array(password.utf8) && parts[6] == "7.mkv" ? nil : "\(parts)"
        }
    }

    @Test func headersNeverCarryControlCharacters() {
        forAll(2_000, { $0.anyText(0...30) }) { text in
            let value = HTTPHeader.sanitized(text, fallback: "x")
            return value.isEmpty || value.count > 512 || value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } ? "“\(value)”" : nil
        }
    }

    static let json = ["null", "1", "-5", "3000000000", "1e300", "-1e300", "1.5", "99999999999999999999999", "true", "false", "\"\"", "\"null\"", "\"12\"", "\"1,5\"",
                       "\"abc\"", "[]", "{}", "[1,\"a\",null]", "{\"a\":[1]}", "\"http://x.test/a b.png\"", "\"file:///etc/passwd\"", "\"NaN\"", "\"1e999\""]

    /// One odd field mustn't lose the other channels, or the channel it's on if its ID is fine.
    @Test func oddFieldsDontLoseChannels() async throws {
        let fields = ["num", "name", "stream_icon", "epg_channel_id", "added", "is_adult", "category_id", "tv_archive", "tv_archive_duration", "direct_source", "custom_sid"]
        try await forAll(400, { random in fields.filter { _ in random.chance(60) }.map { ($0, random.pick(Self.json)) } }) { odd in
            let transport = StubTransport()
            let extra = odd.map { ", \"\($0.0)\": \($0.1)" }.joined()
            transport.set("get_live_streams", body: "[{\"stream_id\": 1, \"name\": \"First\"}, {\"stream_id\": 2\(extra)}, {\"stream_id\": 3, \"name\": \"Last\"}]")
            let channels = try await XtreamSourceProvider(provider: TestData.provider(), credentials: .init(username: "u", password: "p"), transport: transport).fetchChannels()
            if channels.contains(where: { $0.logoURL.map { !$0.isWebURL } ?? false }) { return "kept a link that isn't a web link" }
            return channels.map(\.streamID) == [1, 2, 3] ? nil : "kept \(channels.map(\.streamID)) of 1, 2, 3"
        }
    }

    /// The hand-written scan for the year in a title, against the pattern it replaced.
    @Test func yearsAreReadAsThePatternDid() {
        forAll(4_000, { $0.text(0...8, of: ["(", ")", "19", "20", "18", "99", "05", "é", " ", "2024", "(1999)"]) }, shrink: dropOne) { title in
            let old = title.firstMatch(of: /\(((?:19|20)[0-9]{2})\)/).flatMap { Int($0.output.1) }
            return XtreamSourceProvider.year(fromTitle: title) == old ? nil : "\(String(describing: XtreamSourceProvider.year(fromTitle: title))), not \(String(describing: old))"
        }
    }
}

@Suite("Properties: players and updates")
struct RulePropertyTests {
    struct Tiles: Sendable {
        var tiles: [[SourceCandidate]]
        var capacity: [ProviderID: Int]
        var playing: [Int: ProviderID]
    }

    static func tiles(_ random: inout SeededGenerator) -> Tiles {
        let all = ["a", "b", "c"].map { ProviderID($0) }
        let tiles = random.list(1...4) { random in
            all.enumerated().filter { _ in random.chance(65) }.map {
                SourceCandidate(providerID: $1, streamID: 1, providerPriority: $0, reliability: random.pick([0.1, 0.5, 0.9]))
            }
        }
        let capacity = Dictionary(uniqueKeysWithValues: all.map { ($0, random.int(0...2)) })
        // What's playing now fits the connections.
        var left = capacity, playing: [Int: ProviderID] = [:]
        for (index, sources) in tiles.enumerated() where random.chance(60) {
            if let source = sources.first(where: { left[$0.providerID]! > 0 }) {
                playing[index] = source.providerID
                left[source.providerID]! -= 1
            }
        }
        return Tiles(tiles: tiles, capacity: capacity, playing: playing)
    }

    @Test func multiviewFillsEveryTileItCanWithinTheLimits() {
        forAll(3_000, Self.tiles) { world in
            let result = SourceSelector.assignTiles(world.tiles, capacity: world.capacity, playing: world.playing)
            for (provider, limit) in world.capacity where result.filter({ $0.source?.providerID == provider }).count > limit { return "\(provider) is over its limit" }
            for (index, tile) in result.enumerated() { if let source = tile.source, !world.tiles[index].contains(source) { return "tile \(index) got a source it doesn't have" } }
            // The most tiles that could play, found by trying everything.
            func most(_ index: Int, _ left: [ProviderID: Int]) -> Int {
                guard index < world.tiles.count else { return 0 }
                return world.tiles[index].reduce(most(index + 1, left)) { best, source in
                    guard left[source.providerID]! > 0 else { return best }
                    var left = left
                    left[source.providerID]! -= 1
                    return max(best, 1 + most(index + 1, left))
                }
            }
            let count = result.filter { $0.source != nil }.count
            return count == most(0, world.capacity) ? nil : "\(count) tiles play, \(most(0, world.capacity)) could"
        }
    }

    /// 0.2.0: a newly filled tile stopped one that was playing.
    @Test func aPlayingTileIsNeverStoppedForANewOne() {
        forAll(20_000, Self.tiles) { world in
            let result = SourceSelector.assignTiles(world.tiles, capacity: world.capacity, playing: world.playing)
            let stopped = world.playing.keys.filter { result[$0].source == nil }
            return stopped.isEmpty ? nil : "stopped tile(s) \(stopped): \(result.map { $0.source?.providerID.rawValue ?? "-" })"
        }
    }

    enum Step: Sendable { case limit(Int), take(ConnectionPurpose), release(Int) }

    /// "Too many connections" from opening a stream before another closed.
    @Test func noStreamOpensOverTheProvidersLimit() async {
        let provider = ProviderID("p")
        await forAll(1_500, { $0.list(1...14) { random -> Step in
            switch random.int(0...5) {
            case 0: .limit(random.int(0...3))
            case 1: .release(random.int(0...5))
            default: .take(random.pick([.main, .preview, .preview, .tile(0), .tile(1)]))
            }
        } }) { steps in
            let manager = ConnectionManager()
            var leases: [ConnectionLease] = []
            for step in steps {
                switch step {
                case .limit(let limit): await manager.setLimit(limit, for: provider)
                case .release(let index): if index < leases.count { await manager.release(leases[index]) }
                case .take(let purpose):
                    let available = await manager.available(on: provider), free = await manager.free(on: provider)
                    let lease = try? await manager.acquire(provider, purpose: purpose)
                    if let lease { leases.append(lease) }
                    let usage = await manager.usage(for: provider)
                    if lease != nil, usage.inUse > usage.limit { return "opened \(usage.inUse) of \(usage.limit)" }
                    if (lease != nil) != ((purpose == .preview ? free : available) > 0) { return "\(purpose): \(lease == nil ? "refused" : "given") with \(available) available" }
                }
            }
            return nil
        }
    }

    @Test func everyFallbackIsPlayableAndTriedOnce() {
        forAll(2_000, { random -> (PlaybackItem, [EngineKind]) in
            let sources = (0..<random.int(0...3)).map { index in
                PlaybackSource(providerID: ProviderID("p\(index)"), itemID: "1", allowedFormats: random.pick([[], [.ts], [.m3u8], [.m3u8, .ts]]),
                               preferredFormat: random.pick([nil, .ts, .m3u8]), engineOverride: random.pick([nil, nil, .mpv, .avPlayer]),
                               containerExtension: random.pick([nil, "mkv", "mp4"]), lastWorkingFormat: random.pick([nil, .ts, .m3u8]),
                               lastWorkingEngine: random.pick([nil, .mpv, .avPlayer]))
            }
            return (PlaybackItem(id: "x", title: "x", content: random.pick([.live, .movie]), sources: sources), random.pick([[.mpv, .avPlayer], [.mpv]]))
        }) { item, engines in
            let plans = FallbackLadder.plans(for: item, engines: engines)
            if Set(plans).count != plans.count { return "a fallback is tried twice" }
            if Set(plans.map(\.source)) != Set(item.sources) { return "a source is never tried" }
            for plan in plans {
                if !engines.contains(plan.engine) { return "uses an engine this app doesn't have" }
                guard item.isLive else { continue }
                if let format = plan.format, !plan.source.allowedFormats.isEmpty, !plan.source.allowedFormats.contains(format) { return "uses a format the provider doesn't allow" }
                if plan.engine == .avPlayer, plan.format != .m3u8 { return "gives AVPlayer a format it can't play" }
            }
            return nil
        }
    }

    @Test func waitsBetweenRetriesStayWithinBounds() {
        let settings = PlaybackSettings()
        forAll(1_000, { ($0.int(-3...2_000), Double($0.int(-10...20)) / 10) }) { attempt, jitter in
            let wait = settings.backoff(attempt: attempt, jitter: jitter)
            return wait > 0 && wait <= settings.backoffCap ? nil : "waits \(wait) s"
        }
        forAll(500, { $0.list(0...40) { $0.chance(50) } }) { outcomes in
            let score = outcomes.reduce(0.5) { SourceSelector.updatedReliability($0, success: $1) }
            return (0...1).contains(score) ? nil : "reliability \(score)"
        }
    }

    struct Numbered: Identifiable, Sendable { let id: Int }

    @Test func zappingUpThenDownComesBack() {
        forAll(1_000, { ($0.int(1...12), $0.list(1...10) { $0.int(0...11) }, $0.int(-40...40)) }) { count, watched, offset in
            var list = ZapList<Numbered>()
            for id in watched { list.watch(Numbered(id: id % count), in: (0..<count).map { Numbered(id: $0) }) }
            if let previous = list.previous, previous.id == list.current?.id { return "previous is the current channel" }
            guard let moved = list.channel(by: offset), let start = list.current else { return "no channel" }
            list.watch(moved)
            return list.channel(by: -offset)?.id == start.id ? nil : "\(offset) and back isn't where it started"
        }
    }

    @Test func versionsSortOneWay() {
        func version(_ random: inout SeededGenerator) -> SemanticVersion {
            SemanticVersion("\(random.int(0...2)).\(random.int(0...2)).\(random.int(0...11))" + random.pick(["", "", "-beta.2", "-beta.10", "-beta", "-alpha.1", "-1", "-2"]))!
        }
        forAll(5_000, { (version(&$0), version(&$0), version(&$0)) }) { a, b, c in
            if [a < b, b < a, a == b].filter({ $0 }).count != 1 { return "\(a) and \(b) don't compare one way" }
            if a < b, b < c, !(a < c) { return "\(a) < \(b) < \(c), but not \(a) < \(c)" }
            return SemanticVersion(a.description) == a ? nil : "\(a) doesn't read back"
        }
    }

    /// Update links are opened and downloaded, so look-alikes of GitHub's address mustn't pass.
    @Test func onlyGitHubsOwnPagesCountAsUpdates() {
        let schemes = ["https", "HTTPS", "http", "file", "javascript"], ends = ["", ".evil.test", "/", "@evil.test", ":443", "?x=github.com"]
        for scheme in schemes {
            for before in ["", "api.", "evil", "evil.test/", "evil.test?", "github.com@", "user:pw@"] {
                for site in ["github.com", "objects.githubusercontent.com", "githubusercontent.com", "GitHub.com"] {
                    for end in ends {
                        guard let url = URL(string: "\(scheme)://\(before)\(site)\(end)"), UpdateChecker.isGitHubPage(url) else { continue }
                        let host = url.host?.lowercased() ?? ""
                        let labels = host.split(separator: ".").suffix(2).joined(separator: ".")
                        #expect(url.scheme?.lowercased() == "https" && ["github.com", "githubusercontent.com"].contains(labels), "\(url)")
                    }
                }
            }
        }
        #expect(UpdateChecker.isGitHubPage(URL(string: "https://github.com/a/b/releases")!))
    }

    @Test func refreshProblemsReadBackAsWritten() {
        let parts: [SyncStep] = [.account, .live, .movies, .series, .guide, .guideLinks, .matching]
        forAll(1_000, { random in parts.filter { _ in random.chance(40) }.map { ($0, random.pick(["timed out", "HTTP 404", "guide: odd", "a: b"])) } }) { failed in
            let problems = RefreshProblems(lastError: failed.map { "\($0.0.rawValue): \($0.1)" }.joined(separator: "\n"))
            if problems.failedParts != failed.map(\.0.rawValue) { return "read \(problems.failedParts)" }
            if problems.guide != failed.first(where: { $0.0 == .guide })?.1 { return "guide: \(problems.guide ?? "nil")" }
            return (problems.serious == nil) == failed.allSatisfy { [.guide, .guideLinks].contains($0.0) } ? nil : "a guide problem counts as serious, or a serious one doesn't"
        }
    }
}
