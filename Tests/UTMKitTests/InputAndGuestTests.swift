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
    try UTM(runner: runner).click(windowsVM, x: 10, y: 20, button: .right, count: 2)
    #expect(runner.scripts[0].components(separatedBy: "input mouse click vm at {10, 20} with mouse button right").count == 3)
}

@Test func powershellCommandIsEncoded() throws {
    let (path, args) = UTM.invocation("Write-Output \"hi\"", shell: .powershell, arguments: [])
    #expect(path == "powershell.exe")
    #expect(args.contains("-EncodedCommand"))
    let encoded = Data(base64Encoded: args.last!)!
    #expect(String(data: encoded, encoding: .utf16LittleEndian)!.contains("Create('Write-Output \"hi\"')"))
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
