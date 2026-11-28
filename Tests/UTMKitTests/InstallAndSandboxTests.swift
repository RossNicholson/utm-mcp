import Foundation
import Testing
@testable import UTMKit

// MARK: install_app

@Test func readsAnInstallReportWithPowerShellsJSONShapes() throws {
    // ConvertTo-Json: a one-item array becomes an object, an empty one null.
    let json = #"{"kind":"msi","command":"\"msiexec.exe\" /i \"C:\\Windows\\Temp\\7z.msi\" /qn","seconds":12,"timedOut":false,"exitCode":0,"added":{"key":"{23170F69}","name":"7-Zip 24.09 (x64)","version":"24.09.00.0","publisher":"Igor Pavlov","location":null,"uninstall":"MsiExec.exe /X{23170F69}"},"updated":[],"removed":null,"log":"C:\\Windows\\Temp\\utm-mcp-install-1.log"}"#
    let report = try JSONDecoder().decode(InstallReport.self, from: Data(json.utf8))
    #expect(report.added.map(\.name) == ["7-Zip 24.09 (x64)"])
    #expect(report.updated.isEmpty && report.removed.isEmpty)
    #expect(report.succeeded)
}

@Test func installSuccessDependsOnTheKind() throws {
    func report(_ kind: String, _ code: Int) throws -> InstallReport {
        try JSONDecoder().decode(InstallReport.self, from: Data(#"{"kind":"\#(kind)","exitCode":\#(code)}"#.utf8))
    }
    #expect(try report("msi", 3010).succeeded)
    #expect(try !report("msi", 1603).succeeded)
    #expect(try report("inno", 8).succeeded)
    #expect(try !report("nsis", 2).succeeded)
    #expect(InstallReport.meaning(of: 1633, kind: "msi")?.contains("processor") == true)
    #expect(InstallReport.meaning(of: 5, kind: "inno")?.contains("cancelled") == true)
}

@Test func timedOutOrFailedToStartIsNotSuccess() throws {
    let timedOut = try JSONDecoder().decode(InstallReport.self, from: Data(#"{"kind":"nsis","timedOut":true,"seconds":900}"#.utf8))
    #expect(!timedOut.succeeded)
    let unknown = try JSONDecoder().decode(InstallReport.self, from: Data(#"{"kind":"exe","error":"Couldn't tell"}"#.utf8))
    #expect(!unknown.succeeded)
}

@Test func installScriptQuotesThePathAndUsesTheRightSwitches() {
    let script = UTM.installScript(path: "C:\\Users\\dev\\Bob's setup.msi", kind: .auto, arguments: "ADDLOCAL=ALL", timeout: 600, deleteAfter: true)
    #expect(script.contains("$path = 'C:\\Users\\dev\\Bob''s setup.msi'"))
    #expect(script.contains("$userArgs = 'ADDLOCAL=ALL'"))
    #expect(script.contains("/qn /norestart /l*v"))
    #expect(script.contains("/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-"))
    #expect(script.contains("$p.WaitForExit(600 * 1000)"))
    #expect(script.contains("Remove-Item -LiteralPath $path"))
    #expect(!UTM.installScript(path: "C:\\a.exe", kind: .nsis, arguments: nil, timeout: 60, deleteAfter: false).contains("Remove-Item"))
}

@Test func installersFromTheMacGoToTheGuestsTemp() {
    #expect(UTM.guestInstallerPath(for: "/Users/ross/Downloads/My App Setup.exe", id: "ab12cd34") == "C:\\Windows\\Temp\\utm-mcp-ab12cd34-My App Setup.exe")
}

@Test func installScriptIsValidPowerShellSyntax() throws {
    // Skipped where there's no pwsh (it isn't needed to build or run utm-mcp).
    guard let pwsh = ["/opt/homebrew/bin/pwsh", "/usr/local/bin/pwsh"].first(where: FileManager.default.isExecutableFile) else { return }
    let script = UTM.installScript(path: "C:\\x.msi", kind: .auto, arguments: nil, timeout: 60, deleteAfter: true)
    let check = "$e = $null; [void][Management.Automation.Language.Parser]::ParseInput([Console]::In.ReadToEnd(), [ref]$null, [ref]$e); $e.Count"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: pwsh)
    p.arguments = ["-NoProfile", "-Command", check]
    let input = Pipe(), output = Pipe()
    p.standardInput = input; p.standardOutput = output
    try p.run()
    input.fileHandleForWriting.write(Data(script.utf8)); try input.fileHandleForWriting.close()
    p.waitUntilExit()
    #expect(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "0")
}

// MARK: sandboxes

/// Answers snapshot listings with `snapshots`, VM listings with `status`, and records the rest.
final class SandboxRunner: ScriptRunner, @unchecked Sendable {
    var snapshots: String
    var status: String
    var scripts: [String] = []
    init(snapshots: String, status: String) { self.snapshots = snapshots; self.status = status }
    func run(_ script: String) throws -> String {
        scripts.append(script)
        if script.contains("repeat with s in snapshots") { return snapshots }
        if script.contains("create snapshot") { return "5A5A5A5A-0000-0000-0000-000000000001" }
        if script.contains("delete snapshot") { snapshots = ""; return "" }
        if script.contains("restore snapshot") { return "" }
        return "922E5465-E21B-4263-910C-2A6A602048D7\tWindows 11 Dev\t\(status)\tqemu\n"
    }
}

let sandboxListing = snapshotListing.trimmingCharacters(in: .newlines)
    + "\n5A5A5A5A-0000-0000-0000-000000000001\tutm-mcp sandbox: Installer test\t-30\t-30\t2.0E+9\ttrue\tfalse\t\n"

@Test func findsTheSandboxSnapshot() throws {
    #expect(try UTM(runner: SandboxRunner(snapshots: sandboxListing, status: "started")).activeSandbox(of: windowsVM)?.name == "utm-mcp sandbox: Installer test")
    #expect(try UTM(runner: SandboxRunner(snapshots: snapshotListing, status: "started")).activeSandbox(of: windowsVM) == nil)
}

@Test func sandboxNames() {
    #expect(Sandbox.snapshotName(label: nil) == "utm-mcp sandbox")
    #expect(Sandbox.snapshotName(label: "  ") == "utm-mcp sandbox")
    #expect(Sandbox.snapshotName(label: "7-Zip test") == "utm-mcp sandbox: 7-Zip test")
}

@Test func onlyOneSandboxAtATime() {
    let error = #expect(throws: ScriptError.self) {
        try UTM(runner: SandboxRunner(snapshots: sandboxListing, status: "started")).startSandbox(windowsVM, label: nil)
    }
    #expect(error?.message.contains("already in a sandbox") == true)
}

@Test func endingWithKeepOnlyDeletesTheSnapshot() throws {
    let runner = SandboxRunner(snapshots: sandboxListing, status: "started")
    let ended = try UTM(runner: runner).endSandbox(windowsVM, keep: true)
    #expect(ended.kept)
    #expect(runner.scripts.contains { $0.contains("delete snapshot snapshot id \"5A5A5A5A-0000-0000-0000-000000000001\"") })
    #expect(!runner.scripts.contains { $0.contains("restore snapshot") })
}

@Test func endingRestoresThenDeletes() throws {
    let runner = SandboxRunner(snapshots: sandboxListing, status: "started")
    let ended = try UTM(runner: runner).endSandbox(windowsVM, keep: false)
    #expect(!ended.kept)
    let restore = runner.scripts.firstIndex { $0.contains("restore snapshot id \"5A5A5A5A") }
    let delete = runner.scripts.firstIndex { $0.contains("delete snapshot snapshot id \"5A5A5A5A") }
    #expect(restore != nil && delete != nil && restore! < delete!)
    // A running-state snapshot needs no stop.
    #expect(!runner.scripts.contains { $0.contains("stop vm") })
}

@Test func endingWithoutASandboxSaysSo() {
    #expect(throws: ScriptError.self) {
        try UTM(runner: SandboxRunner(snapshots: snapshotListing, status: "started")).endSandbox(windowsVM, keep: false)
    }
}

@Test func longPowerShellScriptsRunFromAFile() throws {
    let runner = GuestFilesRunner(files: [:], result: "7\ttrue\t0\t\t")
    let script = String(repeating: "Write-Output 'é'\n", count: 200)
    _ = try UTM(runner: runner).run(script, shell: .powershell, timeout: 5, in: windowsVM)
    let ps1 = try #require(runner.scripts.first { $0.contains(".ps1") && $0.contains("for writing") })
    #expect(ps1.contains("utm-mcp-"))
    let execute = try #require(runner.scripts.first { $0.contains("execute vm") })
    #expect(execute.count < 20_000)
    #expect(UTM.scriptFile("x").prefix(3) == Data([0xEF, 0xBB, 0xBF]))
}

@Test func sandboxesStopTheVMForGPUAndNVMeRefusals() {
    #expect(UTM.needsStoppedSnapshot(ScriptError("Failed to save VM snapshot. Usually this means at least one device does not support snapshots. Suspend is not supported when an emulated NVMe device is active.")))
    #expect(UTM.needsStoppedSnapshot(ScriptError("Cannot snapshot with GPU acceleration enabled")))
    #expect(!UTM.needsStoppedSnapshot(ScriptError("The disk is full")))
}
