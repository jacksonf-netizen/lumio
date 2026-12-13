import Foundation
import Testing
@testable import IPTVCore

// Property tests: instead of one example, a rule that must hold for every input, tried on many
// random ones. A failing input is cut down to a small one before it's reported.
//
// Runs are the same every time (fixed seed). To search harder than CI does:
//   LUMIO_PROPERTY_RUNS=50 LUMIO_PROPERTY_SEED=7 swift test --filter Propert

enum Property {
    private static let environment = ProcessInfo.processInfo.environment
    /// Multiplies every property's number of runs.
    static let effort = max(1, environment["LUMIO_PROPERTY_RUNS"].flatMap { Int($0) } ?? 1)
    static let seed = environment["LUMIO_PROPERTY_SEED"].flatMap { UInt64($0) } ?? 1
}

/// Checks `rule` on `runs` random inputs from `make`. `rule` returns nil when it holds, or what went
/// wrong. `shrink` lists smaller versions of an input, used to report the smallest that still fails.
func forAll<Input>(_ runs: Int = 300, _ make: (inout SeededGenerator) -> Input, shrink: (Input) -> [Input] = { _ in [] },
                   sourceLocation: SourceLocation = #_sourceLocation, _ rule: (Input) throws -> String?) rethrows {
    for run in 0..<(runs * Property.effort) {
        var random = SeededGenerator(seed: Property.seed &* 1_000_003 &+ UInt64(run))
        var input = make(&random)
        guard var problem = try rule(input) else { continue }
        var budget = 2_000
        search: while budget > 0 {
            for smaller in shrink(input) {
                budget -= 1
                if let still = try rule(smaller) {
                    (input, problem) = (smaller, still)
                    continue search
                }
                if budget <= 0 { break }
            }
            break
        }
        Issue.record("run \(run): \(problem)\n  smallest failing input: \(String(reflecting: input))", sourceLocation: sourceLocation)
        return
    }
}

/// The same for rules that wait (the player, the database).
func forAll<Input: Sendable>(_ runs: Int, _ make: (inout SeededGenerator) -> Input, isolation: isolated (any Actor)? = #isolation,
                             sourceLocation: SourceLocation = #_sourceLocation, _ rule: (Input) async throws -> String?) async rethrows {
    for run in 0..<(runs * Property.effort) {
        var random = SeededGenerator(seed: Property.seed &* 1_000_003 &+ UInt64(run))
        let input = make(&random)
        if let problem = try await rule(input) {
            Issue.record("run \(run): \(problem)\n  input: \(String(reflecting: input))", sourceLocation: sourceLocation)
            return
        }
    }
}

/// `array` with one element left out, in every way.
func dropOne<Element>(_ array: [Element]) -> [[Element]] {
    array.indices.map { index in
        var copy = array
        copy.remove(at: index)
        return copy
    }
}

func dropOne(_ text: String) -> [String] { dropOne(Array(text)).map { String($0) } }

extension SeededGenerator {
    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func chance(_ percent: Int) -> Bool { int(1...100) <= percent }
    mutating func pick<T>(_ options: [T]) -> T { options[int(0...(options.count - 1))] }
    mutating func list<T>(_ count: ClosedRange<Int>, _ make: (inout SeededGenerator) -> T) -> [T] {
        (0..<int(count)).map { _ in make(&self) }
    }
    /// Random pieces put together.
    mutating func text(_ count: ClosedRange<Int>, of pieces: [String]) -> String { list(count) { $0.pick(pieces) }.joined() }

    /// Any characters at all: letters, accents, emoji, control characters, quotes.
    mutating func anyText(_ count: ClosedRange<Int> = 0...12) -> String {
        text(count, of: ["a", "Z", "7", " ", "\t", "\n", "\r", "\0", "\u{1}", "é", "e\u{301}", "ß", "İ", "ᴴᴰ", "日", "ق", "👨‍👩‍👧", "&", "<", ">", "\"", "'",
                         "%", "_", "/", "\\", "+", "-", ".", ":", ";", "|", "#", "=", "?", "@", "[", "]", "(", ")", "{", "}", "\u{FEFF}", "\u{A0}"])
    }
}
