import Foundation
import Testing
@testable import UTMKit

@Test func cancellingStopsARunningProcess() throws {
    let call = CallContext()
    let started = Date()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { call.cancel() }
    #expect(throws: CallContext.Cancelled.self) {
        try CallContext.run(call) { _ = try UTM.tool("/bin/sleep", ["30"]) }
    }
    #expect(Date().timeIntervalSince(started) < 15)  // well under the 30s sleep; CI runners are slow
}

@Test func cancellingEndsAWait() {
    let call = CallContext()
    let started = Date()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { call.cancel() }
    #expect(throws: CallContext.Cancelled.self) { try CallContext.run(call) { try CallContext.pause(30) } }
    #expect(Date().timeIntervalSince(started) < 10)  // well under the 30s wait; CI runners are slow
}

@Test func cancelledCallsStartNothing() {
    let call = CallContext()
    call.cancel()
    #expect(throws: CallContext.Cancelled.self) { try CallContext.run(call) { _ = try UTM.tool("/bin/echo", ["hi"]) } }
}

@Test func withoutACallNothingChanges() throws {
    #expect(try UTM.tool("/bin/echo", ["hi"]) == "hi\n")
    try CallContext.pause(0.01)
}

@Test func maxWaitCapsWaits() throws {
    let policy = try Policy.parse(["--max-wait", "50"])
    #expect(policy.maxWait == 50)
    #expect(policy.capped(900) == 50 && policy.capped(10) == 10)
    #expect(Policy().capped(900) == 900)
    #expect(try Policy.parse(["--max-wait=120"]).maxWait == 120)
    #expect(throws: Policy.ParseError.badValue("--max-wait", "2")) { try Policy.parse(["--max-wait", "2"]) }
    #expect(throws: Policy.ParseError.badValue("--max-wait", "soon")) { try Policy.parse(["--max-wait=soon"]) }
}
