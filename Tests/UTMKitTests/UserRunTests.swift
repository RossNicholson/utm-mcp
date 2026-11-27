import Foundation
import Testing
@testable import UTMKit

@Test func userRunnerRunsPowerShellFromItsOwnFile() {
    let runner = UTM.userRunner(command: "Get-ChildItem", shell: .powershell, arguments: [], hasInput: false)
    #expect(runner.contains("FilePath = 'powershell.exe'"))
    #expect(runner.contains("Join-Path $here 'command.ps1'"))
    #expect(!runner.contains("Get-ChildItem"))  // the script itself goes in command.ps1
    #expect(runner.contains("Move-Item -LiteralPath (Join-Path $here 'code.tmp')"))
}

@Test func userRunnerQuotesCmdAndDirectPrograms() {
    let cmd = UTM.userRunner(command: "echo it's here", shell: .cmd, arguments: [], hasInput: true)
    #expect(cmd.contains("$a.ArgumentList = '/d /s /c \"echo it''s here\"'"))
    #expect(cmd.contains("RedirectStandardInput"))
    let direct = UTM.userRunner(command: "C:\\Tools\\app.exe", shell: .none, arguments: ["--name", "two words"], hasInput: false)
    #expect(direct.contains("FilePath = 'C:\\Tools\\app.exe'"))
    #expect(direct.contains("$a.ArgumentList = '--name \"two words\"'"))
}

@Test func userRunScriptCarriesFilesAndRunLevel() throws {
    let script = UTM.userRunScript(command: "whoami", shell: .powershell, arguments: [], input: "hello", elevated: true, wait: 30, id: "abc")
    #expect(script.contains("-RunLevel Highest"))
    #expect(script.contains("utm-mcp-abc"))
    #expect(script.contains("AddSeconds(30)"))
    #expect(script.contains("--headless powershell.exe"))
    // The input file is there, base64-encoded.
    #expect(script.contains("Put 'in' '\(Data("hello".utf8).base64EncodedString())'"))
    // command.ps1 holds the command with a UTF-8 BOM.
    let line = try #require(script.split(separator: "\n").first { $0.hasPrefix("Put 'command.ps1'") })
    let encoded = String(line.split(separator: "'")[3])
    let data = try #require(Data(base64Encoded: encoded))
    #expect(data.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
    #expect(String(decoding: data.dropFirst(3), as: UTF8.self).hasSuffix("whoami"))
    #expect(UTM.userRunScript(command: "x", shell: .cmd, arguments: [], input: nil, elevated: false, wait: 5).contains("-RunLevel Limited"))
}

@Test func asUserIsWindowsOnly() {
    #expect(throws: ScriptError.self) {
        try UTM(runner: FakeRunner()).runAsUser("id", shell: .sh, elevated: false, timeout: 5, in: windowsVM)
    }
}
