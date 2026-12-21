import Foundation
import Testing
@testable import ZugbarCore

/// Transitous answering the same request with a delay, and seconds later with the bare timetable.
struct LiveAnswersTests {
    func answer(live: Bool, arrival: String) -> Data {
        Data(#"""
        {"legs":[{"mode":"HIGHSPEED_RAIL","displayName":"ICE 9703","realTime":\#(live),
          "from":{"name":"Ahornstadt","departure":"2099-01-01T10:00:00Z","scheduledDeparture":"2099-01-01T10:00:00Z"},
          "to":{"name":"Buchenweiler","arrival":"\#(arrival)","scheduledArrival":"2099-01-01T11:00:00Z"}}]}
        """#.utf8)
    }

    @Test func keepsTheLastLiveTimesThroughAGap() async throws {
        let late = answer(live: true, arrival: "2099-01-01T11:15:00Z"), bare = answer(live: false, arrival: "2099-01-01T11:00:00Z")
        let first = try await Transitous(tripID: "live-gap", label: "ICE 9703") { _ in late }.fetch()
        #expect(first.stops.last?.delayMinutes == 15)
        let second = try await Transitous(tripID: "live-gap", label: "ICE 9703") { _ in bare }.fetch()
        #expect(second.stops.last?.delayMinutes == 15)
        #expect(second.hasLiveData == true)
        // Another train never had any.
        let other = try await Transitous(tripID: "never-live", label: "ICE 9704") { _ in bare }.fetch()
        #expect(other.stops.last?.delayMinutes == 0)
        #expect(other.hasLiveData == false)
    }

    @Test func forgetsThemAfterAWhile() async {
        let answers = LiveAnswers(), now = utc("2099-01-01T10:00:00Z")
        await answers.store(Data([1]), for: "a", at: now)
        #expect(await answers.lookup("a", at: now.addingTimeInterval(14 * 60)) == Data([1]))
        #expect(await answers.lookup("a", at: now.addingTimeInterval(15 * 60)) == nil)
        #expect(await answers.lookup("b", at: now) == nil)
    }
}
