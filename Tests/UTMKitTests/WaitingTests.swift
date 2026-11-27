import Foundation
import Testing
@testable import UTMKit

/// Answers list scripts with a status from `statuses` (the last repeats) and guest scripts from `guest`.
final class StatusRunner: ScriptRunner, @unchecked Sendable {
    var statuses: [String]
    var guest: [Result<String, ScriptError>]
    var scripts: [String] = []
    init(statuses: [String], guest: [Result<String, ScriptError>] = []) { self.statuses = statuses; self.guest = guest }
    func run(_ script: String) throws -> String {
        scripts.append(script)
        if script.contains("query ip") || script.contains("execute vm") {
            return try (guest.count > 1 ? guest.removeFirst() : guest[0]).get()
        }
        let status = statuses.count > 1 ? statuses.removeFirst() : statuses[0]
        return "922E5465-E21B-4263-910C-2A6A602048D7\tWindows 11 Dev\t\(status)\tqemu\n"
    }
}

@Test func waitsForAStatus() throws {
    let runner = StatusRunner(statuses: ["starting", "starting", "started"])
    let result = try UTM(runner: runner).waitFor(windowsVM, until: .started, timeout: 5, every: 0)
    #expect(result.reached && result.status == "started")
}

@Test func givesUpAtTheTimeout() throws {
    let result = try UTM(runner: StatusRunner(statuses: ["stopping"])).waitFor(windowsVM, until: .stopped, timeout: 0.05, every: 0.01)
    #expect(!result.reached && result.status == "stopping")
}

@Test func agentWaitFailsAtOnceForAStoppedVM() {
    #expect(throws: ScriptError.self) {
        try UTM(runner: StatusRunner(statuses: ["stopped"])).waitFor(windowsVM, until: .agent, timeout: 60, every: 0)
    }
}

@Test func waitsUntilTheAgentAnswers() throws {
    let runner = StatusRunner(statuses: ["starting", "started"],
                              guest: [.failure(ScriptError("Timed out waiting for RPC")), .success("192.168.64.2\nfe80::1")])
    let result = try UTM(runner: runner).waitFor(windowsVM, until: .agent, timeout: 5, every: 0)
    #expect(result.reached)
    #expect(result.detail == "192.168.64.2, fe80::1")
    // No guest call while UTM still says starting
    #expect(runner.scripts.filter { $0.contains("query ip") }.count == 2)
}

@Test func signedInNeedsAUser() throws {
    let nobody = Data("\r\n".utf8).base64EncodedString()
    let dev = Data("WIN-1\\dev\r\n".utf8).base64EncodedString()
    let runner = StatusRunner(statuses: ["started"], guest: [
        .success("192.168.64.2"), .success("5\ttrue\t0\t\(nobody)\t"),
        .success("192.168.64.2"), .success("6\ttrue\t0\t\(dev)\t"),
    ])
    let result = try UTM(runner: runner).waitFor(windowsVM, until: .signedIn, timeout: 5, every: 0)
    #expect(result.reached && result.detail == "WIN-1\\dev")
}

@Test func reportsWhyItGaveUp() throws {
    let runner = StatusRunner(statuses: ["started"], guest: [.failure(ScriptError("Timed out waiting for RPC"))])
    let result = try UTM(runner: runner).waitFor(windowsVM, until: .agent, timeout: 0.05, every: 0.01)
    #expect(!result.reached)
    #expect(result.detail?.contains("Timed out") == true)
}

@Test func guestShutdownNeedsTheAgent() throws {
    let runner = StatusRunner(statuses: ["started"], guest: [.failure(ScriptError("Timed out waiting for RPC"))])
    #expect(try UTM(runner: runner).requestGuestShutdown(windowsVM) == false)
    #expect(!runner.scripts.contains { $0.contains("shutdown") })
}

@Test func guestShutdownUsesTheGuestsOwnCommand() throws {
    // query ip answers, then the Windows probe (win.ini opens), then the shutdown itself
    let runner = StatusRunner(statuses: ["started"], guest: [.success("192.168.64.2")])
    final class Probe: ScriptRunner, @unchecked Sendable {
        var scripts: [String] = []
        func run(_ script: String) throws -> String {
            scripts.append(script)
            if script.contains("win.ini") { return "windows" }
            return "192.168.64.2"
        }
    }
    _ = runner
    let probe = Probe()
    #expect(try UTM(runner: probe).requestGuestShutdown(windowsVM))
    #expect(probe.scripts.last!.contains("execute vm at \"shutdown.exe\" with arguments {\"/s\", \"/t\", \"0\"}"))
    #expect(!probe.scripts.last!.contains("output capturing"))
}
