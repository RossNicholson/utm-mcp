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
                set fs to character id 31
                set rs to character id 30
                repeat with vm in virtual machines
                    set out to out & (id of vm) & fs & (name of vm) & fs & (status of vm as text) & fs & (backend of vm as text) & rs
                end repeat
                return out
            end tell
            """)
        return Self.parseList(output)
    }

    /// Lists come back with ASCII unit and record separators between fields and records, which
    /// can't be in a name (tabs and new lines can). Tab-separated lines are still understood.
    static func records(_ output: String) -> [[String]] {
        let modern = output.contains("\u{1F}") || output.contains("\u{1E}")
        let lines = modern ? output.split(separator: "\u{1E}") : output.split(whereSeparator: \.isNewline)
        return lines.map { $0.split(separator: modern ? "\u{1F}" : "\t", omittingEmptySubsequences: false).map(String.init) }
    }

    static func parseList(_ output: String) -> [VirtualMachine] {
        records(output).compactMap { parts in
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
            try CallContext.pause(interval)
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
            try CallContext.pause(1.5)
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

    // MARK: Version

    /// The oldest UTM whose AppleScript has everything utm-mcp uses.
    public static let minimumVersion = "5.0.9"

    /// Throws if UTM is older than `minimumVersion`. Asks UTM once per process.
    public func checkVersion() throws {
        let version = try UTMVersion.shared.get { try runner.run(#"tell application "UTM" to get version"#) }
        if !Self.isAtLeast(version, Self.minimumVersion) {
            throw ScriptError("This UTM is version \(version); utm-mcp needs \(Self.minimumVersion) or later (brew upgrade --cask utm, or mac.getutm.app).")
        }
    }

    static func isAtLeast(_ version: String, _ minimum: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        let a = parts(version), b = parts(minimum)
        for i in 0 ..< max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return true
    }

    // MARK: Names

    /// Refuses a VM or snapshot name that would break things: one that becomes a path (a slash,
    /// "..", a leading dot), or holds tabs, new lines or other control characters (they split
    /// the lists read back from UTM).
    public static func checkName(_ name: String, what: String = "VM name", isPath: Bool = true) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw ScriptError("The \(what) can't be empty.") }
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
            throw ScriptError("The \(what) can't hold tabs, new lines or other control characters.")
        }
        guard name.count <= 200 else { throw ScriptError("The \(what) is too long (over 200 characters).") }
        if isPath {
            if name.contains("/") || name.contains(":") || name.contains("\\") {
                throw ScriptError("The \(what) \"\(name)\" can't contain /, \\ or : (it's used as a file name on the Mac).")
            }
            if trimmed.hasPrefix(".") { throw ScriptError("The \(what) can't start with a dot (it's used as a file name on the Mac).") }
        }
    }

    /// `name` made safe to use as one file or folder name on the Mac, for VMs that already have
    /// awkward names: slashes, colons and control characters become "-", leading dots go.
    public static func safeFileName(_ name: String, fallback: String = "VM") -> String {
        let cleaned = String(name.unicodeScalars.map { scalar -> Character in
            CharacterSet.controlCharacters.contains(scalar) || "/:\\".unicodeScalars.contains(scalar) ? "-" : Character(scalar)
        })
        var result = cleaned.trimmingCharacters(in: .whitespaces)
        while result.hasPrefix(".") { result.removeFirst() }
        result = String(result.prefix(200)).trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? fallback : result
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

/// UTM's version, asked for once.
final class UTMVersion: @unchecked Sendable {
    static let shared = UTMVersion()
    private let lock = NSLock()
    private var known: String?
    func get(_ ask: () throws -> String) throws -> String {
        if let known = lock.withLock({ known }) { return known }
        let version = try ask().trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock { known = version }
        return version
    }
}
