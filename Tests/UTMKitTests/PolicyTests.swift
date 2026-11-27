import Foundation
import Testing
@testable import UTMKit

let dev = VirtualMachine(id: "922E5465-E21B-4263-910C-2A6A602048D7", name: "Windows 11 Dev", status: "started", backend: "qemu")
let scratch = VirtualMachine(id: "11111111-2222-3333-4444-555555555555", name: "Scratch", status: "started", backend: "qemu")

@Test func parsesProtectAndReadOnly() throws {
    let policy = try Policy.parse(["--protect", "Windows 11 Dev", "--protect=ABC", "--read-only"])
    #expect(policy == Policy(protected: ["Windows 11 Dev", "ABC"], readOnly: true))
    #expect(try Policy.parse([]) == Policy())
}

@Test func protectNeedsAValue() {
    #expect(throws: Policy.ParseError.missingValue("--protect")) { try Policy.parse(["--protect"]) }
    #expect(throws: Policy.ParseError.missingValue("--protect")) { try Policy.parse(["--protect", "--read-only"]) }
}

@Test func protectedMatchesByNameOrID() {
    #expect(Policy(protected: ["windows 11 DEV"]).isProtected(dev))
    #expect(Policy(protected: ["922e5465-e21b-4263-910c-2a6a602048d7"]).isProtected(dev))
    #expect(!Policy(protected: ["Windows"]).isProtected(dev))
}

@Test func protectedVMCanBeLookedAtNotChanged() throws {
    let policy = Policy(protected: ["Windows 11 Dev"])
    for tool in ["screenshot_vm", "list_snapshots", "read_guest_file", "copy_from_guest", "start_vm", "create_snapshot", "clone_vm"] {
        try policy.check(tool, on: dev)
    }
    for tool in ["stop_vm", "suspend_vm", "restore_snapshot", "delete_snapshot", "overwrite_snapshot", "delete_vm",
                 "configure_vm", "set_iso", "type_text", "press_keys", "click", "run_command", "write_guest_file",
                 "copy_to_guest", "launch_app", "install_guest_tools", "rename_snapshot"] {
        #expect(throws: ScriptError.self, "\(tool) should be refused") { try policy.check(tool, on: dev) }
    }
    // Other VMs are unaffected
    try policy.check("delete_vm", on: scratch)
}

@Test func readOnlyOffersOnlyLookingTools() throws {
    let policy = Policy(readOnly: true)
    #expect(policy.offers("screenshot_vm"))
    #expect(!policy.offers("create_vm"))
    #expect(!policy.offers("start_vm"))
    #expect(throws: ScriptError.self) { try policy.check("create_vm", on: nil) }
    try policy.check("list_vms", on: nil)
}

@Test func refusalExplainsHowToChangeIt() {
    let error = #expect(throws: ScriptError.self) { try Policy(protected: ["Windows 11 Dev"]).check("stop_vm", on: dev) }
    #expect(error?.message.contains("--protect") == true)
}

@Test func unknownOptionsAreRefused() {
    for bad in ["--readonly", "--protec", "-p", "--protect-vm", "Windows", "--host-dirs=/tmp"] {
        #expect(throws: Policy.ParseError.unknown(bad), "\(bad)") { try Policy.parse([bad]) }
    }
    #expect(throws: Policy.ParseError.missingValue("--host-dir")) { try Policy.parse(["--host-dir"]) }
    #expect(throws: Policy.ParseError.missingValue("--protect")) { try Policy.parse(["--protect="]) }
    #expect((try? Policy.parse(["--help", "--version"])) == Policy())
}

@Test func pinnedProtectionSurvivesARename() {
    let renamed = VirtualMachine(id: dev.id, name: "Renamed", status: "started", backend: "qemu")
    let policy = Policy(protected: ["Windows 11 Dev"])
    #expect(!policy.isProtected(renamed))
    #expect(policy.isProtected(renamed, pinned: [dev.id.uppercased()]))
    #expect(throws: ScriptError.self) { try policy.check("stop_vm", on: renamed, pinned: [dev.id.uppercased()]) }
}

@Test func readOnlyDoesNotWriteToTheMac() {
    let policy = Policy(readOnly: true)
    #expect(!policy.offers("copy_from_guest"))
    // Every looking tool really is one: none may be marked as changing anything.
    #expect(!Policy.lookingTools.contains("copy_from_guest"))
}

@Test func privateMacFoldersAreNeverUsed() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID())").path
    let policy = Policy()
    #expect(throws: ScriptError.self) { try policy.checkHostPath(home + "/.ssh/id_ed25519", writing: false, home: home) }
    #expect(throws: ScriptError.self) { try policy.checkHostPath(home + "/.zshrc", writing: true, home: home) }
    #expect(throws: ScriptError.self) { try policy.checkHostPath(home + "/Library/LaunchAgents/x.plist", writing: true, home: home) }
    #expect(throws: ScriptError.self) { try policy.checkHostPath("/etc/hosts", writing: true, home: home) }
    _ = try policy.checkHostPath(home + "/.zshrc", writing: false, home: home)  // reading it is fine
    _ = try policy.checkHostPath(home + "/Downloads/app.exe", writing: true, home: home)
}

@Test func hostDirsLimitEverything() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID())")
    try FileManager.default.createDirectory(at: base.appendingPathComponent("in"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let policy = try Policy.parse(["--host-dir", base.appendingPathComponent("in").path])
    _ = try policy.checkHostPath(base.appendingPathComponent("in/new/file.txt").path, writing: true)
    #expect(throws: ScriptError.self) { try policy.checkHostPath(base.appendingPathComponent("out.txt").path, writing: false) }
    #expect(throws: ScriptError.self) { try policy.checkHostPath(base.appendingPathComponent("in/../out.txt").path, writing: true) }
    // A symlink inside can't lead outside.
    try FileManager.default.createSymbolicLink(atPath: base.appendingPathComponent("in/link").path, withDestinationPath: base.path)
    #expect(throws: ScriptError.self) { try policy.checkHostPath(base.appendingPathComponent("in/link/out.txt").path, writing: true) }
}
