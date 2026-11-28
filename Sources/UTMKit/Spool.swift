import Foundation

/// A PowerShell single-quoted string. PowerShell treats the curly quotes ‘ ’ ‚ ‛ as single quotes
/// too, so they're doubled as well, or text like "It’s" would end the string early.
func psLiteral(_ s: String) -> String {
    var out = "'"
    for c in s.unicodeScalars {
        if c == "'" || (0x2018...0x201B).contains(c.value) { out.unicodeScalars.append(c) }
        out.unicodeScalars.append(c)
    }
    return out + "'"
}

/// Files in the guest that a command's stdout and stderr (and stdin, if given) go through.
///
/// The guest agent returns a command's whole output in one message, and much over ~20 KB jams
/// the Windows agent until the VM restarts (UTM 5.0.9), just like a big single file read. So
/// run_command sends output to these files and reads them back in `chunkSize` pieces.
public struct GuestSpool: Equatable, Sendable, Codable {
    public let windows: Bool
    public let stdout: String
    public let stderr: String
    public let stdin: String?
    /// A long PowerShell script, run from this file (see `UTM.longScriptLimit`).
    public let script: String?

    public init(windows: Bool, hasInput: Bool, hasScript: Bool = false, id: String = UUID().uuidString.prefix(12).lowercased()) {
        self.windows = windows
        let base = windows ? "C:\\Windows\\Temp\\utm-mcp-\(id)" : "/tmp/utm-mcp-\(id)"
        stdout = base + ".out"
        stderr = base + ".err"
        stdin = hasInput ? base + ".in" : nil
        script = hasScript && windows ? base + ".ps1" : nil
    }

    var files: [String] { [stdout, stderr] + [stdin, script].compactMap { $0 } }
}

/// Spools of commands still running when run_command returned, for check_command. Kept in a
/// file on the Mac so a restarted utm-mcp (or another one) can still find the output.
final class SpoolRegistry: @unchecked Sendable {
    static let shared = SpoolRegistry(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("utm-mcp/running-commands.json"))

    let file: URL
    private let lock = NSLock()

    init(file: URL) { self.file = file }

    /// Several utm-mcp processes (one per AI app session) share the file, so changes are made
    /// under a file lock as well as the in-process one.
    private func locked<T>(_ body: () -> T) -> T {
        lock.withLock {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(file.path + ".lock", O_CREAT | O_RDWR, 0o600)
            if fd >= 0 { flock(fd, LOCK_EX) }
            defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
            return body()
        }
    }

    struct Entry: Codable { let spool: GuestSpool; let created: Date; var purpose: String? }

    private func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        if let entries = try? JSONDecoder().decode([String: Entry].self, from: data) { return entries }
        // Before 0.16: spools without a date.
        let old = (try? JSONDecoder().decode([String: GuestSpool].self, from: data)) ?? [:]
        return old.mapValues { Entry(spool: $0, created: Date()) }
    }

    private func save(_ entries: [String: Entry]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }

    /// Commands nobody checked on are forgotten after a week.
    static let keepFor: TimeInterval = 7 * 86_400

    func set(_ spool: GuestSpool, vm: VirtualMachine, pid: Int, now: Date = Date()) {
        locked {
            var entries = load().filter { now.timeIntervalSince($0.value.created) < Self.keepFor }
            entries["\(vm.id)#\(pid)"] = Entry(spool: spool, created: now)
            save(entries)
        }
    }

    func take(vm: VirtualMachine, pid: Int) -> GuestSpool? {
        locked {
            var entries = load()
            let entry = entries.removeValue(forKey: "\(vm.id)#\(pid)")
            if entry != nil { save(entries) }
            return entry?.spool
        }
    }

    /// Marks a running command as one whose output needs reading a particular way (an install).
    func tag(vm: VirtualMachine, pid: Int, purpose: String) {
        locked {
            var entries = load()
            entries["\(vm.id)#\(pid)"]?.purpose = purpose
            save(entries)
        }
    }

    func purpose(vm: VirtualMachine, pid: Int) -> String? {
        locked { load()["\(vm.id)#\(pid)"]?.purpose }
    }

    /// Forgets a VM's commands when it starts: they ended with it, and its pids start again.
    func forget(vm: VirtualMachine) {
        locked {
            var entries = load()
            let before = entries.count
            entries = entries.filter { !$0.key.hasPrefix(vm.id + "#") }
            if entries.count != before { save(entries) }
        }
    }
}

extension UTM {
    /// Output shown per stream. More than this stays in the guest file, which the result names.
    static let outputLimit = 60_000

    /// PowerShell scripts longer than this (UTF-8 bytes) run from a .ps1 file in the guest. Passed
    /// inline, a script is base64-encoded twice (once itself, once inside the runner that sends
    /// output to files), about 7 characters per character, and Windows refuses command lines over
    /// 32,767 characters: UTM says "Failed to execute helper program (Invalid argument)" (seen live
    /// with a 5 KB script).
    static let longScriptLimit = 1500

    /// What a long script's .ps1 holds: a UTF-8 BOM (Windows PowerShell 5.1 reads files without
    /// one as the ANSI code page) and the settings `invocation` gives inline scripts.
    static func scriptFile(_ script: String) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(("$ProgressPreference = 'SilentlyContinue'; [Console]::OutputEncoding = [Text.Encoding]::UTF8; [Console]::InputEncoding = [Text.Encoding]::UTF8\r\n" + script).utf8)
    }

    /// powershell.exe arguments running `script`, passed as UTF-16LE base64 so nothing needs quoting.
    static func encodedPowerShell(_ script: String) -> [String] {
        var utf16 = Data()
        for unit in script.utf16 { utf16.append(contentsOf: [UInt8(unit & 0xFF), UInt8(unit >> 8)]) }
        return ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand", utf16.base64EncodedString()]
    }

    /// cmd writes text in the console's code page, the OEM one (850/437) unless it's changed, which
    /// loses accents and anything outside it ("héllo ✓" came back as "h‚llo û"). It reads the code
    /// page when it starts (a `chcp 65001 &` in the same command line doesn't help, seen live), so
    /// runners set the console to UTF-8 before starting anything.
    static let consoleUTF8 = "try { [Console]::OutputEncoding = [Text.Encoding]::UTF8; [Console]::InputEncoding = [Text.Encoding]::UTF8 } catch { }"

    /// One argument quoted for a Windows command line (the rules CommandLineToArgvW and the C runtime use).
    public static func windowsQuote(_ argument: String) -> String {
        if !argument.isEmpty && !argument.contains(where: { " \t\n\u{0B}\"".contains($0) }) { return argument }
        var quoted = "\""
        var slashes = 0
        for character in argument {
            if character == "\\" { slashes += 1; continue }
            if character == "\"" {
                quoted += String(repeating: "\\", count: slashes * 2 + 1) + "\""
            } else {
                quoted += String(repeating: "\\", count: slashes) + String(character)
            }
            slashes = 0
        }
        return quoted + String(repeating: "\\", count: slashes * 2) + "\""
    }

    /// Executable and arguments that run `command` with its output going to `spool`'s files.
    static func spooledInvocation(_ command: String, shell: GuestShell, arguments: [String], spool: GuestSpool) -> (path: String, arguments: [String]) {
        func sh(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        guard spool.windows else {
            // umask 077: the output files are readable only by root, like the input.
            let redirect = "umask 077; exec >\(sh(spool.stdout)) 2>\(sh(spool.stderr))" + (spool.stdin.map { " <\(sh($0))" } ?? "")
            if shell == .none {
                return ("/bin/sh", ["-c", redirect + "; exec \"$0\" \"$@\"", command] + arguments)
            }
            return ("/bin/sh", ["-c", redirect + "\n" + command])
        }

        // A small PowerShell runner starts the real command with its output redirected to files.
        // The command line is built exactly as the guest agent would have, and cmd gets its
        // command verbatim (cmd /s /c strips only the outer quotes).
        let child = invocation(command, shell: shell, arguments: arguments)
        let commandLine = shell == .cmd
            ? "/d /s /c \"\(command)\""
            : child.arguments.map(windowsQuote).joined(separator: " ")
        func ps(_ s: String) -> String { psLiteral(s) }
        var lines = [
            "$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'",
            consoleUTF8,
            "$a = @{ FilePath = \(ps(child.path)); RedirectStandardOutput = \(ps(spool.stdout)); RedirectStandardError = \(ps(spool.stderr)); NoNewWindow = $true; PassThru = $true }",
        ]
        if !commandLine.isEmpty { lines.append("$a.ArgumentList = \(ps(commandLine))") }
        if let stdin = spool.stdin { lines.append("$a.RedirectStandardInput = \(ps(stdin))") }
        lines += [
            "try { $p = Start-Process @a } catch { [Console]::Error.WriteLine('Couldn''t start ' + \(ps(child.path)) + ': ' + ($_.Exception.Message -replace '^This command cannot be run due to the error: ', '')); exit 1 }",
            "$null = $p.Handle",  // keeps the handle so ExitCode is still readable after it exits
            "$p.WaitForExit()",
            "exit $p.ExitCode",
        ]
        return ("powershell.exe", encodedPowerShell(lines.joined(separator: "\n")))
    }

    /// The shell to use when none is given: PowerShell in Windows, sh otherwise.
    public func defaultShell(for vm: VirtualMachine) throws -> GuestShell {
        try guestIsWindows(shell: .none, command: "probe", in: vm) ? .powershell : .sh
    }

    /// Whether the command runs in a Windows guest. Only shell none needs to look.
    func guestIsWindows(shell: GuestShell, command: String, in vm: VirtualMachine) throws -> Bool {
        if Self.usesSSH(vm) { return false }  // macOS (Apple backend): no Windows there
        switch shell {
        case .powershell, .cmd: return true
        case .sh: return false
        case .none:
            let lower = command.lowercased()
            if command.contains("\\") || command.dropFirst().hasPrefix(":")
                || [".exe", ".com", ".bat", ".cmd"].contains(where: lower.hasSuffix) { return true }
            if command.hasPrefix("/") { return false }
            let answer = try guestScript(vm, timeout: 60, """
                try
                            set f to open file vm at "C:\\\\Windows\\\\win.ini" for reading
                            close f
                            return "windows"
                        on error
                            return "other"
                        end try
                """)
            return answer == "windows"
        }
    }

    /// Reads a finished command's output files into its result, then deletes them unless the
    /// output was too long to show in full.
    func collect(_ result: GuestCommandResult, spool: GuestSpool, in vm: VirtualMachine) -> GuestCommandResult {
        var notes: [String] = []
        var keep = false
        func read(_ path: String, _ name: String) -> String {
            let data: Data
            do {
                data = try readGuestFile(path, maxBytes: Self.outputLimit, in: vm)
            } catch let error as ScriptError where ["no such file", "cannot find", "not found", "does not exist"].contains(where: error.message.lowercased().contains) {
                return ""  // nothing was written to it
            } catch {
                // Never lose output: the files stay, and the result says where.
                keep = true
                notes.append("Couldn't read \(name) back (\((error as? ScriptError)?.message ?? "\(error)")). It's kept in \(path) in the guest: read_guest_file or copy_from_guest it.")
                return ""
            }
            guard !data.isEmpty else { return "" }
            if data.count > Self.outputLimit {
                keep = true
                notes.append("\(name) is longer than \(Self.outputLimit / 1000) KB: the start is shown. All of it is in \(path) in the guest (copy_from_guest it to read the rest).")
                return Self.plainCLIXML(Self.decodeText(data.prefix(Self.outputLimit), cut: true)).replacingOccurrences(of: "\r\n", with: "\n")
            }
            return Self.decodeGuestData(data)
        }
        let stdout = read(spool.stdout, "stdout")
        let stderr = read(spool.stderr, "stderr")
        removeGuestFiles(keep ? [spool.stdin, spool.script].compactMap { $0 } : spool.files, windows: spool.windows, in: vm)
        // The runner's own output, e.g. PowerShell saying the program wasn't found.
        func join(_ a: String, _ b: String) -> String { a.isEmpty ? b : b.isEmpty ? a : a + "\n" + b }
        return GuestCommandResult(pid: result.pid, exited: result.exited, exitCode: result.exitCode,
                                  stdout: join(stdout, result.stdout), stderr: join(stderr, result.stderr),
                                  note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }

    /// Deletes guest files without waiting for it to finish.
    func removeGuestFiles(_ paths: [String], windows: Bool, in vm: VirtualMachine) {
        guard !paths.isEmpty else { return }
        if Self.usesSSH(vm) {
            _ = try? ssh(vm, Self.rootCommand(#"rm -f "$@""#, arguments: paths), timeout: 60)
            return
        }
        let (path, arguments) = windows
            ? ("cmd.exe", ["/d", "/c", "del", "/q"] + paths)
            : ("/bin/rm", ["-f"] + paths)
        _ = try? guestScript(vm, timeout: 60, "execute vm at \(appleScriptLiteral(path)) with arguments {\(arguments.map(appleScriptLiteral).joined(separator: ", "))}")
    }
}
