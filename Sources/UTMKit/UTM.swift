import Foundation

public struct VirtualMachine: Equatable, Sendable, Codable {
    public let id: String
    public let name: String
    public let status: String
    public let backend: String

    public init(id: String, name: String, status: String, backend: String) {
        self.id = id
        self.name = name
        self.status = status
        self.backend = backend
    }
}

public enum StopMethod: String, CaseIterable, Sendable {
    /// Ask the guest OS to shut down (it may ignore it).
    case request
    /// Tell the emulator to stop the VM straight away.
    case force
    /// Terminate the emulator process.
    case kill
}

/// Drives UTM through its AppleScript dictionary (UTM 5.0.9 or later).
public struct UTM: Sendable {
    let runner: ScriptRunner

    public init(runner: ScriptRunner = OsascriptRunner()) {
        self.runner = runner
    }

    // MARK: Listing

    public func listVMs() throws -> [VirtualMachine] {
        let output = try runner.run("""
            tell application "UTM"
                set out to ""
                repeat with vm in virtual machines
                    set out to out & (id of vm) & tab & (name of vm) & tab & (status of vm as text) & tab & (backend of vm as text) & linefeed
                end repeat
                return out
            end tell
            """)
        return Self.parseList(output)
    }

    static func parseList(_ output: String) -> [VirtualMachine] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4 else { return nil }
            return VirtualMachine(id: parts[0], name: parts[1], status: parts[2], backend: parts[3])
        }
    }

    /// Finds a VM by UUID or by name (case-insensitive). Errors list the VMs that do exist.
    public func find(_ nameOrID: String) throws -> VirtualMachine {
        let vms = try listVMs()
        if let match = vms.first(where: { $0.id.caseInsensitiveCompare(nameOrID) == .orderedSame }) {
            return match
        }
        let byName = vms.filter { $0.name.caseInsensitiveCompare(nameOrID) == .orderedSame }
        if byName.count == 1 { return byName[0] }
        if byName.count > 1 {
            throw ScriptError("More than one VM is named \"\(nameOrID)\". Use its id instead: \(byName.map(\.id).joined(separator: ", "))")
        }
        let known = vms.isEmpty ? "UTM has no VMs." : "VMs: " + vms.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
        throw ScriptError("No VM called \"\(nameOrID)\". \(known)")
    }

    // MARK: Power

    public func start(_ vm: VirtualMachine) throws {
        if vm.status == "stopped" { SpoolRegistry.shared.forget(vm: vm) }
        _ = try runner.run(tell(vm, "start vm"))
    }

    public func stop(_ vm: VirtualMachine, method: StopMethod = .request) throws {
        _ = try runner.run(tell(vm, "stop vm by \(method.rawValue)"))
    }

    /// Polls until the VM reaches `status` or `timeout` seconds pass. Returns the VM as last seen.
    public func wait(for vm: VirtualMachine, status: String, timeout: TimeInterval, every interval: TimeInterval = 2) throws -> VirtualMachine {
        let deadline = Date().addingTimeInterval(timeout)
        var current = try find(vm.id)
        while current.status != status && Date() < deadline {
            Thread.sleep(forTimeInterval: interval)
            current = try find(vm.id)
        }
        return current
    }

    public func suspend(_ vm: VirtualMachine) throws {
        _ = try runner.run(tell(vm, "suspend vm"))
    }

    // MARK: Screen

    /// Captures the VM's main display as PNG data. On QEMU VMs the window doesn't need to be visible.
    ///
    /// With `wake`, it first taps Ctrl, which wakes a display the guest has turned off for being idle
    /// (otherwise UTM keeps returning the last frame from before it went dark) without typing anything.
    public func screenshot(_ vm: VirtualMachine, wake: Bool = true) throws -> Data {
        if wake && vm.status == "started" {
            _ = try? runner.run(tell(vm, "input scan code vm codes {29, 157}"))
            Thread.sleep(forTimeInterval: 1.5)
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("utm-mcp-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try runner.run(tell(vm, "capture screen vm to POSIX file \(appleScriptLiteral(file.path))"))
        guard let data = try? Data(contentsOf: file), !data.isEmpty else {
            throw ScriptError("UTM didn't save a screenshot. Is \"\(vm.name)\" running? (status: \(vm.status))")
        }
        return data
    }

    // MARK: Helpers

    /// Wraps a command in a tell block with `vm` bound to the VM, addressed by UUID.
    func tell(_ vm: VirtualMachine, _ command: String) -> String {
        """
        tell application "UTM"
            set vm to virtual machine id \(appleScriptLiteral(vm.id))
            \(command)
        end tell
        """
    }
}
