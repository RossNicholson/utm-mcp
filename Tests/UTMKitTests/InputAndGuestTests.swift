import Foundation
import Testing
@testable import UTMKit

@Test func typesLowercaseWithoutShift() throws {
    #expect(try ScanCode.codes(forText: "ab", layout: .us) == [0x1E, 0x9E, 0x30, 0xB0])
}

@Test func typesCapitalsWithShift() throws {
    #expect(try ScanCode.codes(forText: "A", layout: .us) == [0x2A, 0x1E, 0x9E, 0xAA])
}

@Test func usAndUKLayoutsDifferOnSymbols() throws {
    // " is Shift+' on US but Shift+2 on UK; @ is the other way round
    #expect(try ScanCode.codes(forText: "\"", layout: .us) == [0x2A, 0x28, 0xA8, 0xAA])
    #expect(try ScanCode.codes(forText: "\"", layout: .gb) == [0x2A, 0x03, 0x83, 0xAA])
    #expect(try ScanCode.codes(forText: "@", layout: .gb) == [0x2A, 0x28, 0xA8, 0xAA])
    #expect(try ScanCode.codes(forText: "\\", layout: .gb) == [0x56, 0xD6])
    #expect(try ScanCode.codes(forText: "#", layout: .gb) == [0x2B, 0xAB])
    #expect(try ScanCode.codes(forText: "£", layout: .gb) == [0x2A, 0x04, 0x84, 0xAA])
}

@Test func newlinesPressEnter() throws {
    #expect(try ScanCode.codes(forText: "\r\n", layout: .us) == [0x1C, 0x9C])
}

@Test func refusesCharactersTheLayoutLacks() {
    let error = #expect(throws: ScriptError.self) { try ScanCode.codes(forText: "café £", layout: .us) }
    #expect(error?.message.contains("\"é\"") == true)
    #expect(error?.message.contains("\"£\"") == true)
}

@Test func combosPressInOrderAndReleaseInReverse() throws {
    // ctrl down, shift down, esc down, esc up, shift up, ctrl up
    #expect(try ScanCode.codes(forCombo: "Ctrl+Shift+Esc") == [0x1D, 0x2A, 0x01, 0x81, 0xAA, 0x9D])
    #expect(try ScanCode.codes(forCombo: "win+r") == [0xE05B, 0x13, 0x93, 0xE0DB])
    #expect(try ScanCode.codes(forCombo: "f12") == [0x58, 0xD8])
}

@Test func unknownKeyIsExplained() {
    let error = #expect(throws: ScriptError.self) { try ScanCode.codes(forCombo: "ctrl+banana") }
    #expect(error?.message.contains("banana") == true)
}

@Test func sendsScanCodesInChunks() throws {
    let runner = FakeRunner()
    try UTM(runner: runner).sendScanCodes(Array(repeating: 0x1E, count: 1001), to: windowsVM)
    #expect(runner.scripts.count == 3)
    #expect(runner.scripts[0].contains("input scan code vm codes {30, 30"))
}

@Test func doubleClickSendsTwoClicks() throws {
    let runner = FakeRunner()
    ScreenSizes.shared.set(windowsVM, ScreenScale(width: 800, height: 600))
    try UTM(runner: runner).click(windowsVM, x: 10, y: 20, button: .right, count: 2)
    #expect(runner.scripts[0].components(separatedBy: "input mouse click vm at {10, 20} with mouse button right").count == 3)
}

@Test func clicksAreInScreenshotPixels() throws {
    let runner = FakeRunner()
    let big = VirtualMachine(id: "BIG-SCREEN", name: "Big", status: "started", backend: "qemu")
    ScreenSizes.shared.set(big, ScreenScale(width: 2560, height: 1440))
    try UTM(runner: runner).click(big, x: 640, y: 360)
    #expect(runner.scripts[0].contains("input mouse click vm at {1280, 720}"))
}

@Test func powershellCommandIsEncoded() throws {
    let (path, args) = UTM.invocation("Write-Output \"hi\"", shell: .powershell, arguments: [])
    #expect(path == "powershell.exe")
    #expect(args.contains("-EncodedCommand"))
    let encoded = Data(base64Encoded: args.last!)!
    let script = String(data: encoded, encoding: .utf16LittleEndian)!
    let inner = Data("Write-Output \"hi\"".utf8).base64EncodedString()
    #expect(script.contains("FromBase64String('\(inner)')"))
}

@Test func powershellLiteralsDoubleEveryKindOfSingleQuote() {
    #expect(psLiteral("It's") == "'It''s'")
    #expect(psLiteral("It\u{2019}s") == "'It\u{2019}\u{2019}s'")
    #expect(psLiteral("\u{2018}a\u{201A}b\u{201B}") == "'\u{2018}\u{2018}a\u{201A}\u{201A}b\u{201B}\u{201B}'")
    #expect(psLiteral("\"plain\"") == "'\"plain\"'")
}

@Test func guestFileNamesAndFreePaths() throws {
    #expect(UTM.guestFileName("C:\\Windows\\Temp\\app.log") == "app.log")
    #expect(UTM.guestFileName("/var/log/syslog") == "syslog")
    #expect(UTM.guestFileName("C:") == "file")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("free-\(UUID())").path
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    #expect(UTM.freePath(for: "log.txt", in: folder) == folder + "/log.txt")
    FileManager.default.createFile(atPath: folder + "/log.txt", contents: nil)
    #expect(UTM.freePath(for: "log.txt", in: folder) == folder + "/log 2.txt")
    #expect(UTM.freePath(for: "log.txt", in: folder, taken: [folder + "/log 2.txt"]) == folder + "/log 3.txt")
}

@Test func parsesGuestCommandResult() throws {
    let out = Data("héllo\r\nworld\r\n".utf8).base64EncodedString()
    let result = try UTM.parseResult("1234\ttrue\t0\t\(out)\t")
    #expect(result == GuestCommandResult(pid: 1234, exited: true, exitCode: 0, stdout: "héllo\nworld\n", stderr: ""))
}

@Test func parsesStillRunningCommand() throws {
    let result = try UTM.parseResult("99\tfalse\t\t\t")
    #expect(!result.exited)
    #expect(result.exitCode == nil)
}

@Test func decodesWindowsCodePageOutput() {
    // "£" in Windows-1252 is 0xA3, which isn't valid UTF-8
    #expect(UTM.decodeGuestText(Data([0xA3, 0x35]).base64EncodedString()) == "£5")
}

struct AgentDownRunner: ScriptRunner {
    func run(_ script: String) throws -> String {
        throw ScriptError("UTM got an error: The QEMU guest agent is not running or not installed on the guest. (-2700)")
    }
}

@Test func explainsMissingGuestAgent() {
    let error = #expect(throws: ScriptError.self) {
        try UTM(runner: AgentDownRunner()).ipAddresses(of: windowsVM)
    }
    #expect(error?.message.contains("guest tools") == true)
}

@Test func turnsCLIXMLErrorsIntoText() {
    let raw = #"#< CLIXML"# + "\r\n" + #"<Objs Version="1.1.0.1" xmlns="http://schemas.microsoft.com/powershell/2004/04"><Obj S="progress" RefId="0"><TN RefId="0"><T>System.Management.Automation.PSCustomObject</T></TN></Obj><S S="Error">Write-Error "boom" : _x000D__x000A_</S><S S="Error">boom &amp; &lt;more&gt;_x000D__x000A_</S></Objs>"#
    #expect(UTM.plainCLIXML(raw) == "Write-Error \"boom\" : \r\nboom & <more>\r\n")
}

@Test func launchScriptQuotesForPowerShell() {
    let script = UTM.launchScript(program: #"C:\Program Files\It's\app.exe"#, arguments: #"--name "x" 'y'"#, workingDirectory: nil, elevated: false)
    #expect(script.contains(#"-Execute 'C:\Program Files\It''s\app.exe'"#))
    #expect(script.contains(#"-Argument '--name "x" ''y'''"#))
    #expect(script.contains("-LogonType Interactive -RunLevel Limited"))
    #expect(!script.contains("-WorkingDirectory"))
    #expect(script.contains("Unregister-ScheduledTask"))
}

@Test func launchScriptCanElevate() {
    #expect(UTM.launchScript(program: "a.exe", arguments: nil, workingDirectory: #"C:\w"#, elevated: true).contains("-RunLevel Highest"))
}

@Test func screenshotWakesTheDisplayFirst() {
    let runner = FakeRunner()
    let running = VirtualMachine(id: "A", name: "x", status: "started", backend: "qemu")
    _ = try? UTM(runner: runner).screenshot(running)
    #expect(runner.scripts.first?.contains("input scan code vm codes {29, 157}") == true)
    let quiet = FakeRunner()
    _ = try? UTM(runner: quiet).screenshot(running, wake: false)
    #expect(quiet.scripts.first?.contains("capture screen") == true)
}

// MARK: - Output through guest files (big output jams the agent)

@Test func windowsQuotingFollowsCRuntimeRules() {
    #expect(UTM.windowsQuote("plain") == "plain")
    #expect(UTM.windowsQuote("") == "\"\"")
    #expect(UTM.windowsQuote("C:\\Program Files\\x.exe") == "\"C:\\Program Files\\x.exe\"")
    #expect(UTM.windowsQuote("say \"hi\"") == "\"say \\\"hi\\\"\"")
    #expect(UTM.windowsQuote("ends in slash\\") == "\"ends in slash\\\\\"")
}

private func runnerScript(_ invocation: (path: String, arguments: [String])) -> String {
    String(data: Data(base64Encoded: invocation.arguments.last!)!, encoding: .utf16LittleEndian)!
}

@Test func windowsCommandsRunThroughAFileRunner() {
    let spool = GuestSpool(windows: true, hasInput: true, id: "abc")
    #expect(spool.stdout == "C:\\Windows\\Temp\\utm-mcp-abc.out")
    let cmd = UTM.spooledInvocation("echo \"it's\" & dir", shell: .cmd, arguments: [], spool: spool)
    #expect(cmd.path == "powershell.exe")
    let script = runnerScript(cmd)
    #expect(script.contains("FilePath = 'cmd.exe'"))
    #expect(script.contains("$a.ArgumentList = '/d /s /c \"echo \"it''s\" & dir\"'"))
    #expect(script.contains("RedirectStandardOutput = 'C:\\Windows\\Temp\\utm-mcp-abc.out'"))
    #expect(script.contains("$a.RedirectStandardInput = 'C:\\Windows\\Temp\\utm-mcp-abc.in'"))
    #expect(script.contains("exit $p.ExitCode"))

    let none = runnerScript(UTM.spooledInvocation("C:\\Tools\\app.exe", shell: .none, arguments: ["a b", "c"], spool: GuestSpool(windows: true, hasInput: false, id: "x")))
    #expect(none.contains("FilePath = 'C:\\Tools\\app.exe'"))
    #expect(none.contains("$a.ArgumentList = '\"a b\" c'"))
    #expect(!none.contains("RedirectStandardInput"))
}

@Test func linuxCommandsRedirectInTheShell() {
    let spool = GuestSpool(windows: false, hasInput: false, id: "q")
    let sh = UTM.spooledInvocation("ls -la", shell: .sh, arguments: [], spool: spool)
    #expect(sh.path == "/bin/sh")
    #expect(sh.arguments == ["-c", "umask 077; exec >'/tmp/utm-mcp-q.out' 2>'/tmp/utm-mcp-q.err'\nls -la"])
    let none = UTM.spooledInvocation("/usr/bin/env", shell: .none, arguments: ["x y"], spool: spool)
    #expect(none.arguments == ["-c", "umask 077; exec >'/tmp/utm-mcp-q.out' 2>'/tmp/utm-mcp-q.err'; exec \"$0\" \"$@\"", "/usr/bin/env", "x y"])
}

/// Answers each script by what it does, so the order of guest calls doesn't matter.
final class GuestFilesRunner: ScriptRunner, @unchecked Sendable {
    var files: [String: Data]
    var scripts: [String] = []
    let result: String
    init(files: [String: Data], result: String) { self.files = files; self.result = result }
    func run(_ script: String) throws -> String {
        scripts.append(script)
        if script.contains("output capturing true") { return result }
        if script.contains("for reading") {
            for (path, data) in files where script.contains(path.replacingOccurrences(of: "\\", with: "\\\\")) {
                return data.prefix(UTM.outputLimit + UTM.chunkSize).base64EncodedString()
            }
            throw ScriptError("no such file")
        }
        return ""
    }
}

@Test func runReadsOutputFilesAndCleansUp() throws {
    let runner = GuestFilesRunner(files: [:], result: "7\ttrue\t0\t\t")
    let utm = UTM(runner: runner)
    // Find the spool name the run picks by letting it run once, then answer with files.
    _ = try utm.run("dir", shell: .cmd, timeout: 5, in: windowsVM)
    let id = runner.scripts.first { $0.contains("output capturing") }.flatMap { script -> String? in
        let b64 = script.components(separatedBy: "\"-EncodedCommand\", \"").last!.components(separatedBy: "\"").first!
        let text = String(data: Data(base64Encoded: b64)!, encoding: .utf16LittleEndian)!
        return text.components(separatedBy: "utm-mcp-").dropFirst().first?.components(separatedBy: ".").first
    }!
    #expect(runner.scripts.last!.contains("del"))

    let big = Data(repeating: UInt8(ascii: "x"), count: 70_000)
    let second = GuestFilesRunner(files: ["C:\\Windows\\Temp\\utm-mcp-\(id).out": big], result: "8\ttrue\t0\t\t")
    let spool = GuestSpool(windows: true, hasInput: false, id: id)
    let result = UTM(runner: second).collect(GuestCommandResult(pid: 8, exited: true, exitCode: 0, stdout: "", stderr: ""), spool: spool, in: windowsVM)
    #expect(result.stdout.count == UTM.outputLimit)
    #expect(result.note?.contains("utm-mcp-\(id).out") == true)
    #expect(!second.scripts.contains { $0.contains("del") && $0.contains(".out") }, "long output must be kept")
}

@Test func runningCommandsSurviveARestart() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-test-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let spool = GuestSpool(windows: true, hasInput: false, id: "keep")
    SpoolRegistry(file: file).set(spool, vm: windowsVM, pid: 42)
    // A new registry on the same file, as after utm-mcp restarts
    #expect(SpoolRegistry(file: file).take(vm: windowsVM, pid: 42) == spool)
    #expect(SpoolRegistry(file: file).take(vm: windowsVM, pid: 42) == nil)
}

@Test func runnerSaysPlainlyWhenAProgramIsMissing() {
    let script = runnerScript(UTM.spooledInvocation("C:\\it's\\missing.exe", shell: .none, arguments: [], spool: GuestSpool(windows: true, hasInput: false, id: "m")))
    #expect(script.contains("WriteLine('Couldn''t start ' + 'C:\\it''s\\missing.exe' + ': '"))
}

@Test func keepsPlainTextBetweenCLIXMLBlocks() {
    let text = "#< CLIXML\r\nCouldn't start: file not found\r\n<Objs Version=\"1.1.0.1\" xmlns=\"x\"><Obj S=\"progress\" RefId=\"0\"><MS><I64 N=\"SourceId\">1</I64></MS></Obj></Objs>"
    #expect(UTM.plainCLIXML(text) == "Couldn't start: file not found\n")
}

@Test func explorerExitCodeOneCountsAsOpened() {
    #expect(UTM.launchScript(program: "C:\\Windows\\explorer.exe", arguments: "ms-settings:", workingDirectory: nil, elevated: false).contains("elseif ($true -and $result -eq 1)"))
    #expect(UTM.launchScript(program: "notepad.exe", arguments: nil, workingDirectory: nil, elevated: false).contains("elseif ($false -and $result -eq 1)"))
}

@Test func cutTextDecodesCleanly() {
    let text = "héllo wörld ✓ 😀"
    let utf8 = Data(text.utf8)
    for cut in 1..<utf8.count {
        let decoded = UTM.decodeText(utf8.prefix(cut), cut: true)
        #expect(text.hasPrefix(decoded), "cut at \(cut): \(decoded)")
    }
    var utf16 = Data([0xFF, 0xFE]); utf16.append(text.data(using: .utf16LittleEndian)!)
    for cut in 2..<utf16.count {
        let decoded = UTM.decodeText(utf16.prefix(cut), cut: true)
        #expect(text.hasPrefix(decoded), "utf16 cut at \(cut): \(decoded)")
    }
    #expect(UTM.decodeText(Data([0xEF, 0xBB, 0xBF]) + Data("bom".utf8)) == "bom")
    #expect(UTM.decodeText(Data([0x63, 0x61, 0x66, 0xE9])) == "café")  // Windows-1252
}

@Test func linuxOutputIsPrivate() {
    let spool = GuestSpool(windows: false, hasInput: true, id: "x")
    let (_, args) = UTM.spooledInvocation("echo hi", shell: .sh, arguments: [], spool: spool)
    #expect(args[1].hasPrefix("umask 077; exec >"))
}

@Test func spoolRegistryForgetsOldAndRestartedCommands() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("spools-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let registry = SpoolRegistry(file: file)
    let vm = VirtualMachine(id: "A", name: "A", status: "started", backend: "qemu")
    let spool = GuestSpool(windows: true, hasInput: false, id: "1")
    registry.set(spool, vm: vm, pid: 1, now: Date().addingTimeInterval(-8 * 86_400))
    registry.set(spool, vm: vm, pid: 2)
    #expect(registry.take(vm: vm, pid: 1) == nil)  // pruned: over a week old
    registry.set(spool, vm: vm, pid: 3)
    registry.forget(vm: vm)
    #expect(registry.take(vm: vm, pid: 2) == nil && registry.take(vm: vm, pid: 3) == nil)
}
