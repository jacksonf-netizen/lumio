import IPTVCore
import Testing
@testable import IPTVPlayback

@Suite("System events")
struct SystemEventsTests {
    /// A multiview tile opened while offline has to know, or it uses up its tries instead of waiting.
    @Test(.timeLimit(.minutes(1))) func aLateListenerIsToldWhetherTheNetworkIsThere() async {
        let events = MacSystemEvents()
        var first = events.events().makeAsyncIterator()
        let known = await first.next()
        let late = await withTaskGroup(of: SystemEvent?.self) { group in
            group.addTask {
                for await event in events.events() { return event }
                return nil
            }
            group.addTask { try? await Task.sleep(for: .seconds(2)); return nil }
            let answer = await group.next() ?? nil
            group.cancelAll()
            return answer
        }
        #expect(known != nil)
        #expect(late == known)
    }
}
