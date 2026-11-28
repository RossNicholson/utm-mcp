import Foundation
import Testing
@testable import UTMKit

// The second review's bug fixes (chunk L).

@Test func namesWithTabsAndNewLinesSurviveTheList() {
    let output = "ID-1\u{1F}Odd\tname\nhere\u{1F}started\u{1F}qemu\u{1E}ID-2\u{1F}Plain\u{1F}stopped\u{1F}qemu\u{1E}"
    let vms = UTM.parseList(output)
    #expect(vms.count == 2)
    #expect(vms[0].name == "Odd\tname\nhere")
    #expect(vms[1].status == "stopped")
}

@Test func snapshotNamesWithTabsSurviveTheList() {
    let output = "S1\u{1F}a\tb\u{1F}-60\u{1F}-30\u{1F}1024\u{1F}true\u{1F}false\u{1F}\u{1E}"
    let snaps = UTM.parseSnapshots(output, now: Date())
    #expect(snaps.count == 1)
    #expect(snaps[0].name == "a\tb")
}

@Test func onlyPlainUSAndUKLayoutsType() {
    #expect(UTM.layout(forWindowsID: "00000409") == .us)
    #expect(UTM.layout(forWindowsID: "00000809") == .gb)
    #expect(UTM.layout(forWindowsID: "00010409") == nil)  // Dvorak
    #expect(UTM.layout(forWindowsID: "00020409") == nil)  // US International
    #expect(UTM.layout(forWindowsID: "d0010409") == nil)  // a substitute id, not resolved
}

@Test func appleScriptErrorsReadPlainly() {
    #expect(UTMErrors.friendly("145:184: execution error: UTM got an error: failed to open file '/tmp/x' (mode: 'r'): No such file or directory (-2700)")
        == "UTM: failed to open file '/tmp/x' (mode: 'r'): No such file or directory")
    #expect(UTMErrors.friendly("10:20: execution error: UTM got an error: Can’t get virtual machine id \"X\". (-1728)").hasPrefix("UTM no longer has that VM"))
    #expect(UTMErrors.friendly("").contains("no message"))
}

@Test func utmVersionsCompare() {
    #expect(UTM.isAtLeast("5.0.9", "5.0.9"))
    #expect(UTM.isAtLeast("5.1", "5.0.9"))
    #expect(UTM.isAtLeast("10.0.0", "5.0.9"))
    #expect(!UTM.isAtLeast("5.0.8", "5.0.9"))
    #expect(!UTM.isAtLeast("4.7.4", "5.0.9"))
}

@Test func spoolOutputThatCantBeReadIsKept() throws {
    final class FailingReads: ScriptRunner, @unchecked Sendable {
        var scripts: [String] = []
        func run(_ script: String) throws -> String {
            scripts.append(script)
            if script.contains("output capturing true") { return "7\ttrue\t0\t\t" }
            if script.contains("for reading") { throw ScriptError("Timed out waiting for RPC") }
            return ""
        }
    }
    let runner = FailingReads()
    let vm = VirtualMachine(id: UUID().uuidString, name: "W", status: "started", backend: "qemu")
    let result = try UTM(runner: runner).run("dir", shell: .cmd, timeout: 5, in: vm)
    #expect(result.note?.contains("kept in") == true)
}

@Test func installersGetNamesOfTheirOwn() {
    let a = UTM.guestInstallerPath(for: "/x/setup.exe"), b = UTM.guestInstallerPath(for: "/x/setup.exe")
    #expect(a != b)
    #expect(a.hasSuffix("-setup.exe"))
}

@Test func ejectingAfterSetupKeepsOtherISOs() throws {
    let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("eject-\(UUID()).utm")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bundle) }
    FileManager.default.createFile(atPath: bundle.appendingPathComponent(UTM.setupDoneName).path, contents: nil)
    try Data("/isos/Win11.iso".utf8).write(to: bundle.appendingPathComponent(UTM.setupInstallerName))
    let id = UUID().uuidString
    // bundlePath, find (status), then the eject script.
    let runner = FakeRunner(bundle.path, "\(id)\u{1F}W\u{1F}stopped\u{1F}qemu\u{1E}", "")
    let vm = VirtualMachine(id: id, name: "W", status: "stopped", backend: "qemu")
    #expect(try UTM(runner: runner).ejectFinishedSetup(vm))
    let script = runner.scripts.last ?? ""
    #expect(script.contains("\"/isos/Win11.iso\""))
    #expect(script.contains("ours contains s"))
    #expect(!FileManager.default.fileExists(atPath: bundle.appendingPathComponent(UTM.setupDoneName).path))
}
