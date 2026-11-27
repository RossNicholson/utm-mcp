import Foundation

/// What the server is allowed to do, set on its command line so that Claude can't change it:
///
///     utm-mcp --protect "Windows 11 Dev" --protect 922E5465-…   # look, don't touch
///     utm-mcp --read-only                                         # look only, every VM
public struct Policy: Equatable, Sendable {
    /// VM names (any capitalisation) or UUIDs that may only be looked at.
    public var protected: [String]
    /// Only tools that change nothing are offered.
    public var readOnly: Bool

    public init(protected: [String] = [], readOnly: Bool = false) {
        self.protected = protected
        self.readOnly = readOnly
    }

    /// Tools that only look: they change nothing in UTM or the VM.
    public static let lookingTools: Set<String> = [
        "list_vms", "screenshot_vm", "list_snapshots", "get_vm_ip",
        "read_guest_file", "copy_from_guest", "check_command", "wait_for_vm", "find_text", "wait_for_text",
    ]

    /// Also allowed on a protected VM: they add something without changing what's there.
    public static let protectedAlsoAllows: Set<String> = ["start_vm", "create_snapshot", "clone_vm"]

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case missingValue(String)
        public var description: String {
            switch self {
            case .missingValue(let flag): "\(flag) needs a VM name or UUID after it."
            }
        }
    }

    /// Reads --protect NAME (repeatable, also --protect=NAME) and --read-only.
    public static func parse(_ arguments: [String]) throws -> Policy {
        var policy = Policy()
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--read-only" {
                policy.readOnly = true
            } else if argument == "--protect" {
                guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else {
                    throw ParseError.missingValue(argument)
                }
                policy.protected.append(arguments[index + 1])
                index += 1
            } else if argument.hasPrefix("--protect=") {
                let value = String(argument.dropFirst("--protect=".count))
                guard !value.isEmpty else { throw ParseError.missingValue("--protect") }
                policy.protected.append(value)
            }
            index += 1
        }
        return policy
    }

    /// Whether the tool appears in the tool list at all.
    public func offers(_ tool: String) -> Bool {
        !readOnly || Self.lookingTools.contains(tool)
    }

    public func isProtected(_ vm: VirtualMachine) -> Bool {
        protected.contains { entry in
            entry.caseInsensitiveCompare(vm.id) == .orderedSame || entry.caseInsensitiveCompare(vm.name) == .orderedSame
        }
    }

    /// Throws if `tool` may not be used (on `vm`, when it acts on one).
    public func check(_ tool: String, on vm: VirtualMachine?) throws {
        if readOnly && !Self.lookingTools.contains(tool) {
            throw ScriptError("utm-mcp is running read-only (--read-only), so \(tool) isn't available. Only the tools that look (listed by tools/list) can be used.")
        }
        if let vm, isProtected(vm), !Self.lookingTools.contains(tool), !Self.protectedAlsoAllows.contains(tool) {
            throw ScriptError("\(vm.name) is protected (utm-mcp was started with --protect), so \(tool) can't be used on it. It can be looked at (screenshots, snapshots list, reading and copying out files), started, snapshotted and cloned. To change it, the person running utm-mcp has to remove --protect from its command line.")
        }
    }
}
