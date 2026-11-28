import Foundation

/// What the server is allowed to do, set on its command line so that Claude can't change it:
///
///     utm-mcp --protect "Windows 11 Dev" --protect 922E5465-…   # look, don't touch
///     utm-mcp --read-only                                         # look only, every VM
///     utm-mcp --host-dir ~/VMShare                                # Mac files only from/to here
public struct Policy: Equatable, Sendable {
    /// VM names (any capitalisation) or UUIDs that may only be looked at.
    public var protected: [String]
    /// Only tools that change nothing are offered.
    public var readOnly: Bool
    /// When set, every Mac path a tool reads or writes must be inside one of these folders.
    public var hostDirs: [String]
    /// The longest any one tool call may block, in seconds (for clients that give up after a
    /// minute). nil: as long as the tool needs.
    public var maxWait: Int?
    /// When set, only these tools are offered (--allow-tools).
    public var allowedTools: Set<String>?
    /// Never offered (--deny-tools).
    public var deniedTools: Set<String> = []
    /// When set, only these VMs (names or UUIDs) can be seen or used, plus any this server makes
    /// (--vm).
    public var onlyVMs: [String] = []
    /// Where the activity log goes; nil with logging off (--no-log).
    public var logFile: String? = Policy.defaultLogFile

    public static let defaultLogFile = NSHomeDirectory() + "/Library/Logs/utm-mcp/activity.jsonl"

    public init(protected: [String] = [], readOnly: Bool = false, hostDirs: [String] = [], maxWait: Int? = nil) {
        self.protected = protected
        self.readOnly = readOnly
        self.hostDirs = hostDirs
        self.maxWait = maxWait
    }

    /// Whether `vm` may be seen and used. `extra` holds the UUIDs of VMs this server made or that
    /// matched an --vm name when first seen.
    public func allowsVM(_ vm: VirtualMachine, extra: Set<String> = []) -> Bool {
        onlyVMs.isEmpty || extra.contains(vm.id.uppercased()) || onlyVMs.contains { entry in
            entry.caseInsensitiveCompare(vm.id) == .orderedSame || entry.caseInsensitiveCompare(vm.name) == .orderedSame
        }
    }

    /// `seconds`, cut to --max-wait.
    public func capped(_ seconds: Double) -> Double { maxWait.map { min(seconds, Double($0)) } ?? seconds }

    /// Tools that only look: they change nothing in UTM, the VM or on the Mac. The tools
    /// offered with --read-only.
    public static let lookingTools: Set<String> = [
        "list_vms", "get_vm", "screenshot", "list_snapshots",
        "read_guest_file", "check_command", "wait_for_vm", "find_text",
    ]

    /// Also allowed on a protected VM: they read it, or add something without changing what's
    /// there. (copy_from_guest writes on the Mac, so it isn't a looking tool, but it leaves the
    /// VM as it was.) A protected VM never gets input (keys, clicks, the wake tap) or scripts:
    /// only utm-mcp's own fixed queries (who's signed in, its IP addresses, file reads).
    public static let protectedAlsoAllows: Set<String> = ["copy_from_guest", "start_vm", "create_snapshot", "clone_vm"]

    /// Whether a VM may be sent the Ctrl tap that wakes an idle display.
    public func mayWake(_ vm: VirtualMachine, pinned: Set<String> = []) -> Bool {
        !readOnly && !isProtected(vm, pinned: pinned)
    }

    public static let usage = """
        utm-mcp: an MCP server (stdio) that drives UTM virtual machines.

        Usage: utm-mcp [--protect VM]... [--read-only] [--host-dir FOLDER]... [--max-wait SECONDS]
                       [--vm VM]... [--allow-tools LIST] [--deny-tools LIST] [--log FILE | --no-log]

          --protect VM       Let this VM (name or UUID) be looked at but not changed. Repeatable.
                             A name is pinned to the VM's UUID the first time it's seen, so
                             renaming the VM in UTM doesn't drop the protection.
          --read-only        Offer only the tools that look; change nothing anywhere.
          --host-dir FOLDER  Only read and write Mac files inside FOLDER. Repeatable. Without it,
                             any folder is allowed except private ones (~/.ssh, keychains, ...).
          --max-wait SECONDS Return from any tool call within about this long (5-3600), for apps
                             that give up on a tool after a minute (Claude Desktop, Cursor: use
                             50). Long jobs then say how to carry on (wait_for_vm, check_command).
                             Jobs that can't be split can take longer: big copies, full clones,
                             collect_diagnostics, and sandboxes that restart the VM.
          --vm VM            Only this VM (name or UUID) can be seen or used, plus VMs this server
                             makes. Repeatable. Without it, every VM in UTM.
          --allow-tools LIST Offer only these tools (comma-separated names).
          --deny-tools LIST  Never offer these tools, e.g. delete_vm,run_command.
          --log FILE         Where the activity log goes (one JSON line per tool call: time,
                             tool, VM, arguments with text and passwords left out, outcome).
                             Default ~/Library/Logs/utm-mcp/activity.jsonl.
          --no-log           Keep no activity log.
          --version          Print the version.

        The first four can also be set in the environment, which adds to the command line:
        UTM_MCP_READ_ONLY=true, UTM_MCP_PROTECT="VM 1, VM 2", UTM_MCP_HOST_DIR=FOLDER,
        UTM_MCP_MAX_WAIT=SECONDS (0 for none).
          --help             Print this.

        Environment: UTM_MCP_CACHE  folder for downloaded cloud images (default ~/Library/Caches/utm-mcp).
        """

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case missingValue(String)
        case unknown(String)
        case badValue(String, String)
        case unknownTool(String)
        public var description: String {
            switch self {
            case .unknownTool(let name): "there's no tool called \(name) (in --allow-tools or --deny-tools). It didn't start, so no limit was silently lost."
            case .badValue(let flag, let value): "\(flag) \(value) isn't a number of seconds from 5 to 3600."
            case .missingValue(let flag): "\(flag) needs a value after it."
            case .unknown(let flag): "unknown option \(flag). Run utm-mcp --help for the options. It didn't start, so no protection was silently lost."
            }
        }
    }

    /// Reads the command line. Anything it doesn't know is an error: a mistyped --read-only
    /// mustn't quietly start a server with full access.
    public static func parse(_ arguments: [String]) throws -> Policy {
        var policy = Policy()
        var index = 0
        func value(_ flag: String) throws -> String {
            guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--"), !arguments[index + 1].isEmpty else {
                throw ParseError.missingValue(flag)
            }
            index += 1
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--read-only": policy.readOnly = true
            case "--protect": policy.protected.append(try value(argument))
            case "--host-dir": policy.hostDirs.append(standardise(try value(argument)))
            case "--max-wait": policy.maxWait = try seconds(try value(argument), argument)
            case "--vm": policy.onlyVMs.append(try value(argument))
            case "--allow-tools": policy.allowedTools = (policy.allowedTools ?? []).union(try toolList(try value(argument)))
            case "--deny-tools": policy.deniedTools.formUnion(try toolList(try value(argument)))
            case "--log": policy.logFile = standardise(try value(argument))
            case "--no-log": policy.logFile = nil
            case "--help", "-h", "--version": break  // handled before parsing
            default:
                guard let (flag, rest) = split(argument), ["--protect", "--host-dir", "--max-wait", "--vm", "--allow-tools", "--deny-tools", "--log"].contains(flag) else {
                    throw ParseError.unknown(argument)
                }
                guard !rest.isEmpty else { throw ParseError.missingValue(flag) }
                switch flag {
                case "--protect": policy.protected.append(rest)
                case "--host-dir": policy.hostDirs.append(standardise(rest))
                case "--vm": policy.onlyVMs.append(rest)
                case "--allow-tools": policy.allowedTools = (policy.allowedTools ?? []).union(try toolList(rest))
                case "--deny-tools": policy.deniedTools.formUnion(try toolList(rest))
                case "--log": policy.logFile = standardise(rest)
                default: policy.maxWait = try seconds(rest, flag)
                }
            }
            index += 1
        }
        return policy
    }

    /// Every tool's name, so a mistyped one in --allow-tools or --deny-tools is caught.
    public static let allTools: Set<String> = [
        "list_vms", "get_vm", "start_vm", "stop_vm", "wait_for_vm", "screenshot", "find_text", "list_snapshots",
        "create_snapshot", "restore_snapshot", "rename_snapshot", "overwrite_snapshot", "delete_snapshot",
        "type_text", "press_keys", "click", "mouse", "find_elements", "click_element", "run_command", "check_command",
        "read_guest_file", "write_guest_file", "copy_to_guest", "copy_from_guest", "collect_diagnostics", "install_app",
        "start_sandbox", "end_sandbox", "share_folder", "unshare_folder", "launch_app", "create_vm", "clone_vm",
        "configure_vm", "set_iso", "install_guest_tools", "delete_vm",
    ]

    private static func toolList(_ text: String) throws -> Set<String> {
        let names = Set(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        if let bad = names.first(where: { !allTools.contains($0) }) { throw ParseError.unknownTool(bad) }
        return names
    }

    /// The options as environment variables, for hosts that set those more easily than
    /// arguments (an MCPB bundle's settings in Claude Desktop). They add to the command line;
    /// --max-wait on the command line wins. Unset, empty or unfilled ("${...}") values are ignored.
    public static let environmentNames = ["UTM_MCP_READ_ONLY", "UTM_MCP_PROTECT", "UTM_MCP_HOST_DIR", "UTM_MCP_MAX_WAIT"]

    public static func parse(_ arguments: [String], environment: [String: String]) throws -> Policy {
        var policy = try parse(arguments)
        func get(_ name: String) -> String? {
            guard let raw = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty, !raw.hasPrefix("${") else { return nil }
            return raw
        }
        if let text = get("UTM_MCP_READ_ONLY") {
            switch text.lowercased() {
            case "true", "1", "yes", "on": policy.readOnly = true
            case "false", "0", "no", "off": break
            default: throw ParseError.badValue("UTM_MCP_READ_ONLY", text)
            }
        }
        if let text = get("UTM_MCP_PROTECT") {
            policy.protected += text.split(whereSeparator: { $0 == "," || $0.isNewline })
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let text = get("UTM_MCP_HOST_DIR") {
            policy.hostDirs += text.split(whereSeparator: \.isNewline).map { standardise(String($0)) }
        }
        if let text = get("UTM_MCP_MAX_WAIT"), policy.maxWait == nil {
            // Number settings can arrive as "50" or "50.0"; 0 means no limit.
            guard let n = Double(text), n.rounded() == n else { throw ParseError.badValue("UTM_MCP_MAX_WAIT", text) }
            if n != 0 { policy.maxWait = try seconds(String(Int(n)), "UTM_MCP_MAX_WAIT") }
        }
        return policy
    }

    private static func seconds(_ text: String, _ flag: String) throws -> Int {
        guard let n = Int(text), (5...3600).contains(n) else { throw ParseError.badValue(flag, text) }
        return n
    }

    private static func split(_ argument: String) -> (String, String)? {
        guard argument.hasPrefix("--"), let equals = argument.firstIndex(of: "=") else { return nil }
        return (String(argument[..<equals]), String(argument[argument.index(after: equals)...]))
    }

    static func standardise(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
        return realPath(absolute)
    }

    /// The path with symlinks resolved as far as it exists (so a link can't lead out of a
    /// --host-dir or into a private folder), and the rest appended.
    static func realPath(_ path: String) -> String {
        var existing = URL(fileURLWithPath: path).standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path) && existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for part in rest { resolved.appendPathComponent(part) }
        return resolved.path
    }

    /// Whether the tool appears in the tool list at all.
    public func offers(_ tool: String) -> Bool {
        (!readOnly || Self.lookingTools.contains(tool)) && (allowedTools?.contains(tool) ?? true) && !deniedTools.contains(tool)
    }

    /// `pinned` holds the UUIDs of VMs that matched a protected name when first seen.
    public func isProtected(_ vm: VirtualMachine, pinned: Set<String> = []) -> Bool {
        pinned.contains(vm.id.uppercased()) || protected.contains { entry in
            entry.caseInsensitiveCompare(vm.id) == .orderedSame || entry.caseInsensitiveCompare(vm.name) == .orderedSame
        }
    }

    /// Throws if `tool` may not be used (on `vm`, when it acts on one).
    public func check(_ tool: String, on vm: VirtualMachine?, pinned: Set<String> = []) throws {
        if readOnly && !Self.lookingTools.contains(tool) {
            throw ScriptError("utm-mcp is running read-only (--read-only), so \(tool) isn't available. Only the tools that look (listed by tools/list) can be used.")
        }
        if !offers(tool) {
            throw ScriptError("\(tool) is switched off where utm-mcp was started (--allow-tools or --deny-tools).")
        }
        if let vm, isProtected(vm, pinned: pinned), !Self.lookingTools.contains(tool), !Self.protectedAlsoAllows.contains(tool) {
            throw ScriptError("\(vm.name) is protected (utm-mcp was started with --protect), so \(tool) can't be used on it. It can be looked at (screenshots, text on screen, snapshots list, reading and copying out files), started, snapshotted and cloned, but gets no input and runs no scripts. To change it, the person running utm-mcp has to remove --protect from its command line.")
        }
    }

    // MARK: Mac paths

    /// Private places on the Mac no tool reads from or writes to, whatever --host-dir says:
    /// credentials, keychains, mail and messages, browsers and AI apps' settings, and (for
    /// writing) anywhere that holds start-up files, settings or programs, which would run code
    /// from a guest later.
    static func privatePaths(home: String) -> (read: [String], write: [String]) {
        let read = [
            ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".netrc", ".npmrc", ".pypirc",
            ".config", ".git-credentials", ".claude", ".claude.json", ".cursor", ".codex", ".gemini",
            ".zsh_history", ".bash_history", ".python_history", ".password-store", ".local/share/keyrings",
            "Library/Keychains", "Library/Cookies", "Library/Mail", "Library/Messages",
            "Library/Application Support/com.apple.TCC", "Library/Safari", "Library/Containers",
            "Library/Group Containers", "Library/Application Support/Google/Chrome",
            "Library/Application Support/Firefox", "Library/Application Support/Claude",
            "Library/Application Support/Code/User", "Library/Application Support/Cursor/User",
            "Library/Application Support/1Password", "Library/Accounts",
        ].map { home + "/" + $0 }
        // For writing: every hidden file and folder in the home folder (shell start-up files, git
        // and tool settings, ~/.hammerspoon...), all of ~/Library, apps, and the system's folders.
        let write = read + [home + "/.", home + "/Library", home + "/Applications"]
            + ["/Applications", "/Library", "/System", "/etc", "/private/etc", "/private/var/root", "/usr", "/bin", "/sbin", "/opt", "/cores"]
        return (read, write)
    }

    /// Parts of a path, anywhere on the Mac, that are never written: they run code (git hooks and
    /// settings, editor and AI tool settings in a project, direnv) when someone works in that folder.
    static let codeRunningParts: [[String]] = [
        [".git", "hooks"], [".git", "config"], [".claude"], [".cursor"], [".vscode"], [".idea"],
        [".mcp.json"], [".envrc"], [".direnv"], [".github", "workflows"], [".husky"],
    ]

    static func runsCode(_ path: String) -> [String]? {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        for pattern in codeRunningParts where parts.count >= pattern.count {
            for start in 0...(parts.count - pattern.count) where Array(parts[start ..< start + pattern.count]) == pattern {
                return pattern
            }
        }
        return nil
    }

    /// Whether `path` is `folder` or inside it. A folder ending in "/." stands for every hidden
    /// entry in its parent (~/. is ~/.zshrc, ~/.config, ...).
    static func isInside(_ path: String, _ folder: String) -> Bool {
        if folder.hasSuffix("/.") { return path.hasPrefix(String(folder)) }
        return path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Checks a Mac path a tool is about to read (`writing` false) or write, and returns it with
    /// symlinks resolved. Text on a VM's screen or in its files can talk an AI into things, so
    /// private folders are always off limits, and --host-dir narrows everything to its folders.
    public func checkHostPath(_ path: String, writing: Bool, home: String = NSHomeDirectory()) throws -> String {
        let real = Self.realPath(path)
        let realHome = Self.realPath(home)
        let (read, write) = Self.privatePaths(home: realHome)
        if let hit = (writing ? write : read).first(where: { Self.isInside(real, $0) }) {
            let place = hit.hasSuffix("/.") ? "a hidden folder or file in the home folder" : hit.replacingOccurrences(of: realHome, with: "~")
            throw ScriptError("\(path) is in \(place), which utm-mcp never \(writing ? "writes to" : "reads from"): it holds private or start-up files. Use another folder.")
        }
        if writing, let parts = Self.runsCode(real) {
            throw ScriptError("\(path) is in a \(parts.joined(separator: "/")) folder or file, which utm-mcp never writes to: it runs code or sets up tools when someone works in that folder. Use another folder.")
        }
        if !hostDirs.isEmpty && !hostDirs.contains(where: { Self.isInside(real, $0) }) {
            throw ScriptError("\(path) is outside the Mac folders utm-mcp may use (--host-dir \(hostDirs.joined(separator: ", "))). Use a path inside one of them.")
        }
        return real
    }
}
