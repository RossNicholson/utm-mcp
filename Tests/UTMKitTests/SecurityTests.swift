import Foundation
import Testing
@testable import UTMKit

// The second review's security fixes (chunk J).

@Test func writesStayOutOfStartUpAndToolFiles() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID())").path
    let policy = Policy()
    for bad in [home + "/.gitconfig", home + "/.hammerspoon/init.lua", home + "/.pypirc", home + "/.config/fish/config.fish",
                home + "/Library/Application Support/Claude/claude_desktop_config.json", home + "/Library/anything",
                home + "/Applications/Evil.app/Contents/MacOS/Evil", "/opt/homebrew/bin/brew", "/usr/local/bin/x",
                "/Applications/Safari.app/x", "/Library/LaunchDaemons/x.plist",
                home + "/Code/app/.git/hooks/pre-commit", home + "/Code/app/.git/config", home + "/Code/app/.claude/settings.json",
                home + "/Code/app/.mcp.json", home + "/Code/app/.vscode/tasks.json", home + "/Code/app/.envrc",
                home + "/Code/app/.github/workflows/ci.yml"] {
        #expect(throws: ScriptError.self, "\(bad)") { try policy.checkHostPath(bad, writing: true, home: home) }
    }
    for fine in [home + "/Downloads/utm-mcp/log.txt", home + "/Code/app/.git/objects/ab/cd", home + "/Code/app/.gitignore",
                 home + "/Desktop/report.dmp", "/Volumes/T7/VMs/x.txt"] {
        _ = try policy.checkHostPath(fine, writing: true, home: home)
    }
    // Reading: credentials and app data stay private, ordinary dot files don't.
    #expect(throws: ScriptError.self) { try policy.checkHostPath(home + "/.config/gh/hosts.yml", writing: false, home: home) }
    #expect(throws: ScriptError.self) { try policy.checkHostPath(home + "/Library/Containers/com.apple.mail/x", writing: false, home: home) }
    _ = try policy.checkHostPath(home + "/.vimrc", writing: false, home: home)
}

@Test func guestFileNamesCantClimbOut() {
    #expect(UTM.guestFileName("C:\\Logs\\..") == "file")
    #expect(UTM.guestFileName("/tmp/.") == "file")
    #expect(UTM.guestFileName("/tmp/...") == "file")
    #expect(UTM.guestFileName("C:\\") == "file")
    #expect(UTM.guestFileName("C:\\Logs\\a:b\tc.txt") == "a-b-c.txt")
    #expect(UTM.guestFileName("/home/dev/.bashrc") == ".bashrc")  // the final path check decides
}

@Test func vmNamesThatMakePathsAreRefused() throws {
    for bad in ["../escape", "a/b", "x:y", ".hidden", "", "  ", "tab\there", "line\nbreak", String(repeating: "x", count: 201)] {
        #expect(throws: ScriptError.self, "\(bad)") { try UTM.checkName(bad) }
    }
    try UTM.checkName("Windows 11 Dev")
    try UTM.checkName("Test (copy) – 2")
    try UTM.checkName("before 1/2", what: "snapshot name", isPath: false)
    #expect(throws: ScriptError.self) { try UTM.checkName("a\tb", what: "snapshot name", isPath: false) }
}

@Test func awkwardExistingNamesBecomeSafeFileNames() {
    #expect(UTM.safeFileName("../escape") == "-escape")
    #expect(UTM.safeFileName("a/b:c") == "a-b-c")
    #expect(UTM.safeFileName("...") == "VM")
    #expect(UTM.safeFileName("Win\t11") == "Win-11")
    #expect(UTM.safeFileName("Windows 11 Dev") == "Windows 11 Dev")
}

@Test func sandboxLabelsLoseTabsAndNewLines() {
    #expect(Sandbox.snapshotName(label: "a\tb\nc") == "\(Sandbox.prefix): a b c")
}

@Test func protectedAndReadOnlyVMsGetNoInputOrScripts() throws {
    let protected = Policy(protected: ["Windows 11 Dev"])
    for tool in ["find_elements", "collect_diagnostics", "click_element", "mouse"] {
        #expect(throws: ScriptError.self, "\(tool)") { try protected.check(tool, on: dev) }
    }
    try protected.check("find_text", on: dev)
    #expect(!protected.mayWake(dev))
    #expect(protected.mayWake(scratch))
    #expect(!Policy(readOnly: true).mayWake(scratch))
    #expect(!Policy(readOnly: true).offers("find_elements"))
}

@Test func renamingAVMChecksTheName() {
    let utm = UTM(runner: FakeRunner())
    let stopped = VirtualMachine(id: scratch.id, name: "Scratch", status: "stopped", backend: "qemu")
    #expect(throws: ScriptError.self) { try utm.configure(stopped, name: "../x") }
}

@Test func quarantineMarksAFile() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("q-\(UUID())").path
    FileManager.default.createFile(atPath: file, contents: Data("x".utf8))
    defer { try? FileManager.default.removeItem(atPath: file) }
    UTM.quarantine(file)
    #expect(getxattr(file, "com.apple.quarantine", nil, 0, 0, 0) > 0)
}
