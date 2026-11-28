import Foundation
import Testing
@testable import UTMKit

// The second review's new controls (chunk M).

@Test func networkSettingsReadFromThePlist() {
    let plist: [String: Any] = [
        "Network": [["Mode": "Emulated", "IsolateFromHost": false,
                     "PortForward": [["Protocol": "TCP", "HostPort": 2222, "GuestPort": 22, "HostAddress": "127.0.0.1", "GuestAddress": ""]]]],
        "Sharing": ["ClipboardSharing": true, "DirectoryShareMode": "WebDAV"],
    ]
    let s = UTM.networkSettings(fromPlist: plist)
    #expect(s.mode == "emulated")
    #expect(s.portForwards == [PortForward(hostPort: 2222, guestPort: 22, hostAddress: "127.0.0.1")])
    #expect(s.clipboard && s.folderSharing == "WebDAV")
    #expect(UTM.networkSettings(fromPlist: [:]).mode == "none")
    #expect(UTM.networkSettings(fromPlist: ["Network": [["Mode": "Host"]], "Sharing": ["DirectoryShareMode": "None"]]).folderSharing == "none")
}

@Test func networkRecordsQuoteAddresses() {
    let s = NetworkSettings(mode: "emulated", isolated: false,
                            portForwards: [PortForward(proto: "udp", hostPort: 5353, guestPort: 53, hostAddress: "127.0.0.1\" & x")],
                            clipboard: false, folderSharing: "none")
    let record = UTM.networkRecord(s)
    #expect(record.hasPrefix("{index:0, mode:emulated, isolate from host:false"))
    #expect(record.contains("protocol:UDP, host port:5353, guest port:53"))
    #expect(record.contains("host address:\"127.0.0.1\\\" & x\""))
}

@Test func portForwardsNeedTheEmulatedNetwork() {
    let utm = UTM(runner: FakeRunner())
    let vm = VirtualMachine(id: scratch.id, name: "Scratch", status: "stopped", backend: "qemu")
    var s = NetworkSettings.lockdown
    s.portForwards = [PortForward(hostPort: 2222, guestPort: 22)]
    #expect(throws: ScriptError.self) { try utm.setNetwork(vm, to: s) }
    #expect(throws: ScriptError.self) { try utm.setNetwork(VirtualMachine(id: "A", name: "Mac", status: "stopped", backend: "apple"), to: .lockdown) }
}

@Test func toolAndVMLimitsParse() throws {
    let p = try Policy.parse(["--vm", "Scratch", "--deny-tools", "delete_vm, run_command", "--allow-tools=list_vms,get_vm,run_command", "--no-log"])
    #expect(p.offers("list_vms"))
    #expect(!p.offers("run_command"))   // denied wins
    #expect(!p.offers("screenshot"))    // not allowed
    #expect(p.logFile == nil)
    #expect(p.allowsVM(scratch))
    #expect(!p.allowsVM(dev))
    #expect(p.allowsVM(dev, extra: [dev.id.uppercased()]))
    #expect(throws: (any Error).self) { try Policy.parse(["--deny-tools", "delete_vms"]) }
    #expect(throws: ScriptError.self) { try p.check("run_command", on: scratch) }
    #expect(Policy().logFile == Policy.defaultLogFile)
}

@Test func optionsCanComeFromTheEnvironment() throws {
    let p = try Policy.parse([], environment: [
        "UTM_MCP_READ_ONLY": "true", "UTM_MCP_PROTECT": "Windows 11 Dev, Scratch\nOther",
        "UTM_MCP_HOST_DIR": "/Volumes/T7/VMs", "UTM_MCP_MAX_WAIT": "50.0",
    ])
    #expect(p.readOnly)
    #expect(p.protected == ["Windows 11 Dev", "Scratch", "Other"])
    #expect(p.hostDirs == ["/Volumes/T7/VMs"])
    #expect(p.maxWait == 50)
    // Unfilled bundle settings and "off" values change nothing; the command line wins.
    let q = try Policy.parse(["--max-wait", "30"], environment: [
        "UTM_MCP_READ_ONLY": "false", "UTM_MCP_PROTECT": "${user_config.protect}", "UTM_MCP_HOST_DIR": "", "UTM_MCP_MAX_WAIT": "50",
    ])
    #expect(!q.readOnly && q.protected.isEmpty && q.hostDirs.isEmpty && q.maxWait == 30)
    #expect(try Policy.parse([], environment: ["UTM_MCP_MAX_WAIT": "0"]).maxWait == nil)
    #expect(throws: (any Error).self) { try Policy.parse([], environment: ["UTM_MCP_READ_ONLY": "maybe"]) }
    #expect(throws: (any Error).self) { try Policy.parse([], environment: ["UTM_MCP_MAX_WAIT": "2"]) }
}
