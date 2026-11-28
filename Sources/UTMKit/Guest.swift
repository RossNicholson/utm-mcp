import Foundation

/// How run_command starts the command in the guest.
public enum GuestShell: String, CaseIterable, Sendable {
    /// Windows PowerShell, with the script passed as -EncodedCommand so no quoting can break it.
    case powershell
    /// Windows cmd.exe /c
    case cmd
    /// /bin/sh -c on Linux and other Unix guests.
    case sh
    /// `command` is the executable itself, with `arguments` passed as they are.
    case none
}

public struct GuestCommandResult: Equatable, Sendable, Codable {
    public let pid: Int
    public let exited: Bool
    public let exitCode: Int?
    public let stdout: String
    public let stderr: String
    /// Anything else worth saying, e.g. that output was too long and where the rest is.
    public var note: String? = nil
}

extension UTM {
    /// Executable and arguments for a command in a shell.
    static func invocation(_ command: String, shell: GuestShell, arguments: [String]) -> (path: String, arguments: [String]) {
        switch shell {
        case .powershell:
            // UTF-8 output and no progress bars, which PowerShell otherwise writes to stderr as CLIXML.
            // The user's script runs as its own script block so error messages quote only their code.
            // Passed as base64 so no character in it can end the string early.
            let encoded = Data(command.utf8).base64EncodedString()
            let script = "$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; [Console]::InputEncoding=[Text.Encoding]::UTF8; . ([ScriptBlock]::Create([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('\(encoded)'))))"
            return ("powershell.exe", encodedPowerShell(script))
        case .cmd:
            return ("cmd.exe", ["/d", "/s", "/c", command])
        case .sh:
            return ("/bin/sh", ["-c", command])
        case .none:
            return (command, arguments)
        }
    }

    /// Runs a command through the guest agent and waits up to `timeout` seconds for it to finish.
    /// Output goes through files in the guest (see `GuestSpool`), so any amount of it is safe.
    public func run(_ command: String, shell: GuestShell, arguments: [String] = [], input: String? = nil,
                    timeout: TimeInterval, in vm: VirtualMachine) throws -> GuestCommandResult {
        if Self.usesSSH(vm) { return try macRun(command, shell: shell, arguments: arguments, input: input, timeout: timeout, in: vm) }
        let long = shell == .powershell && command.utf8.count > Self.longScriptLimit
        let spool = GuestSpool(windows: try guestIsWindows(shell: shell, command: command, in: vm), hasInput: input != nil, hasScript: long)
        if let input, let path = spool.stdin {
            try writeGuestFile(path, data: Data(input.utf8), append: false, private: true, in: vm)
        }
        var (command, shell, arguments) = (command, shell, arguments)
        if let script = spool.script {
            try writeGuestFile(script, data: Self.scriptFile(command), append: false, in: vm)
            (command, shell, arguments) = ("powershell.exe", .none, ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script])
        }
        let (path, args) = Self.spooledInvocation(command, shell: shell, arguments: arguments, spool: spool)
        let argList = args.isEmpty ? "" : " with arguments {\(args.map(appleScriptLiteral).joined(separator: ", "))}"
        let output: String
        do {
            output = try guestScript(vm, timeout: timeout + 60, """
                set p to execute vm at \(appleScriptLiteral(path))\(argList) output capturing true
                        set pid to id of p
                        \(Self.pollScript(timeout: timeout))
                """)
        } catch let cancelled as CallContext.Cancelled {
            // Nobody will ask for this output: delete its files (away from the cancelled call;
            // ones the command still has open in Windows stay until the next tidy-up).
            let utm = self, files = spool.files, windows = spool.windows
            Thread.detachNewThread { utm.removeGuestFiles(files, windows: windows, in: vm) }
            throw cancelled
        }
        let result = try Self.parseResult(output)
        guard result.exited else {
            SpoolRegistry.shared.set(spool, vm: vm, pid: result.pid)
            return result
        }
        return collect(result, spool: spool, in: vm)
    }

    /// Checks on a command that was still running when run_command returned.
    public func commandResult(pid: Int, timeout: TimeInterval, in vm: VirtualMachine) throws -> GuestCommandResult {
        if Self.usesSSH(vm) { return try macCommandResult(pid: pid, timeout: timeout, in: vm) }
        let output: String
        do {
            output = try guestScript(vm, timeout: timeout + 60, """
            set pid to \(pid)
                    set p to guest process id pid of vm
                    \(Self.pollScript(timeout: timeout))
            """)
        } catch let error as ScriptError where error.message.contains("does not exist") {
            throw ScriptError("The guest has no command with pid \(pid) waiting. Its result was already returned once (the guest forgets it then), or the VM restarted. (\(error.message))")
        }
        let result = try Self.parseResult(output)
        guard result.exited else { return result }
        if let spool = SpoolRegistry.shared.take(vm: vm, pid: pid) {
            return collect(result, spool: spool, in: vm)
        }
        var lost = result
        lost.note = "utm-mcp has no record of where this command's output went: look for C:\\Windows\\Temp\\utm-mcp-*.out (Windows) or /tmp/utm-mcp-*.out (Linux) in the guest."
        return lost
    }

    /// Polls `p` until it exits or `timeout` passes, then returns pid, exited, exit code, stdout, stderr (base64).
    static func pollScript(timeout: TimeInterval) -> String {
        """
        set deadline to (current date) + \(Int(timeout.rounded(.up)))
                set r to get result p
                repeat while not (exited of r) and (current date) < deadline
                    delay 0.25
                    set r to get result p
                end repeat
                set code to ""
                try
                    set code to (exit code of r) as text
                end try
                set out to ""
                try
                    set out to output data of r
                end try
                set err to ""
                try
                    set err to error data of r
                end try
                return (pid as text) & tab & ((exited of r) as text) & tab & code & tab & out & tab & err
        """
    }

    static func parseResult(_ output: String) throws -> GuestCommandResult {
        let p = output.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 5, let pid = Int(p[0]) else {
            throw ScriptError("Unexpected reply from UTM: \(output.prefix(200))")
        }
        return GuestCommandResult(pid: pid, exited: p[1] == "true", exitCode: Int(p[2]),
                                  stdout: decodeGuestText(p[3]), stderr: decodeGuestText(p[4]))
    }

    /// Base64 from the guest agent as text: UTF-8 if it is, otherwise Windows-1252 (cmd's usual output).
    static func decodeGuestText(_ base64: String) -> String {
        guard let data = Data(base64Encoded: base64) else { return "" }
        return decodeGuestData(data)
    }

    /// Guest output bytes as text, the same way as `decodeGuestText`.
    static func decodeGuestData(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        return plainCLIXML(decodeText(data)).replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Text from a guest file or output that may have been cut at any byte: UTF-16 (with a byte
    /// order mark), UTF-8, or else Windows-1252. A character split by the cut is dropped, not
    /// allowed to turn the whole text into mojibake or nothing.
    public static func decodeText(_ data: Data, cut: Bool = false) -> String {
        var bytes = data
        func utf16(_ body: Data, little: Bool) -> String {
            var body = body
            if body.count % 2 == 1 { body = body.dropLast() }
            if body.count >= 2 {
                // A cut between the two halves of a surrogate pair leaves a lone high surrogate.
                let last = little ? UInt16(body[body.endIndex - 1]) << 8 | UInt16(body[body.endIndex - 2])
                                  : UInt16(body[body.endIndex - 2]) << 8 | UInt16(body[body.endIndex - 1])
                if (0xD800...0xDBFF).contains(last) { body = body.dropLast(2) }
            }
            return String(data: body, encoding: little ? .utf16LittleEndian : .utf16BigEndian)
                ?? String(decoding: body, as: UTF8.self)
        }
        if bytes.starts(with: [0xFF, 0xFE]) { return utf16(bytes.dropFirst(2), little: true) }
        if bytes.starts(with: [0xFE, 0xFF]) { return utf16(bytes.dropFirst(2), little: false) }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        if let text = String(data: bytes, encoding: .utf8) { return text }
        // Cut in the middle of a character: drop up to three trailing bytes.
        for trim in 1...3 where cut && bytes.count > trim {
            if let text = String(data: bytes.dropLast(trim), encoding: .utf8) { return text }
        }
        return String(data: bytes, encoding: .windowsCP1252) ?? String(decoding: bytes, as: UTF8.self)
    }

    /// PowerShell without a console writes errors as CLIXML ("#< CLIXML" then <Objs>…). Returns the plain text.
    static func plainCLIXML(_ text: String) -> String {
        guard let start = text.range(of: "#< CLIXML") else { return text }
        let before = String(text[..<start.lowerBound])
        let xml = String(text[start.upperBound...])
        // Plain text written straight to stderr ([Console]::Error) sits between the <Objs> blocks.
        let objs = try! NSRegularExpression(pattern: "<Objs[ >].*?</Objs>", options: [.dotMatchesLineSeparators])
        let plain = objs.stringByReplacingMatches(in: xml, range: NSRange(xml.startIndex..., in: xml), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = plain.isEmpty ? "" : plain + "\n"
        // Each <S S="Error">…</S> (or Warning, Verbose…) holds a piece of text
        let pattern = try! NSRegularExpression(pattern: "<S S=\"[A-Za-z]+\">(.*?)</S>", options: [.dotMatchesLineSeparators])
        for match in pattern.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
            guard let range = Range(match.range(at: 1), in: xml) else { continue }
            lines += String(xml[range])
        }
        // Progress records (<Obj S="progress">) carry no <S> text and are dropped.
        let unescaped = unescapeCLIXML(lines)
        return before + unescaped
    }

    static func unescapeCLIXML(_ text: String) -> String {
        var out = text
        // _xHHHH_ escapes, e.g. _x000D__x000A_ for a line break
        let escape = try! NSRegularExpression(pattern: "_x([0-9A-Fa-f]{4})_")
        while let match = escape.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)),
              let whole = Range(match.range, in: out), let hex = Range(match.range(at: 1), in: out),
              let scalar = UInt32(out[hex], radix: 16).flatMap(Unicode.Scalar.init) {
            out.replaceSubrange(whole, with: String(Character(scalar)))
        }
        for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out
    }

    // MARK: Files

    /// Guest agent reads and writes are done in pieces this big. A single read much over 16 KB
    /// hangs the Windows guest agent until the VM restarts (UTM 5.0.9), and a multiple of 3 keeps
    /// each piece's base64 free of padding so the pieces join up.
    static let chunkSize = 12_288

    /// Reads a guest file, up to `maxBytes` (plus one byte, so callers can tell it was cut).
    public func readGuestFile(_ path: String, maxBytes: Int, in vm: VirtualMachine) throws -> Data {
        if Self.usesSSH(vm) { return try macReadFile(path, maxBytes: maxBytes, in: vm) }
        let output = try guestScript(vm, timeout: 600, """
            set f to open file vm at \(appleScriptLiteral(path)) for reading
                    set out to ""
                    set total to 0
                    try
                        repeat
                            set piece to read f for length \(Self.chunkSize) base64 encoding true closing false
                            if piece is "" then exit repeat
                            set out to out & piece
                            set total to total + \(Self.chunkSize)
                            if total > \(maxBytes) then exit repeat
                        end repeat
                    on error message
                        close f
                        error message
                    end try
                    close f
                    return out
            """)
        guard let data = Data(base64Encoded: output) else {
            throw ScriptError("UTM returned something that isn't base64 for \(path).")
        }
        return data
    }

    public func writeGuestFile(_ path: String, data: Data, append: Bool, in vm: VirtualMachine) throws {
        try writeGuestFile(path, data: data, append: append, private: false, in: vm)
    }

    /// `private`: a new Linux file stays readable only by root (command input).
    func writeGuestFile(_ path: String, data: Data, append: Bool, private isPrivate: Bool, in vm: VirtualMachine) throws {
        if Self.usesSSH(vm) { return try macWriteFile(path, data: data, append: append, private: isPrivate, in: vm) }
        let linux = path.hasPrefix("/")
        let isNew = linux ? try prepareLinuxFile(path, in: vm) : false  // appending can make a file too
        var pieces: [String] = []
        var index = 0
        repeat {
            let end = min(index + Self.chunkSize, data.count)
            pieces.append(appleScriptLiteral(data[index ..< end].base64EncodedString()))
            index = end
        } while index < data.count
        let writes = data.isEmpty ? "" : pieces.map { "write f with data \($0) base64 encoding true closing false" }
            .joined(separator: "\n                ")
        _ = try guestScript(vm, timeout: 600, """
            set f to open file vm at \(appleScriptLiteral(path)) for \(append ? "appending" : "writing")
                    try
                        \(writes)
                    on error message
                        close f
                        error message
                    end try
                    close f
            """)
        if !isPrivate { finishLinuxFile(path, isNew: isNew, in: vm) }
    }

    /// Copies a file (or, through `copyFolderToGuest`, a folder) from the Mac into the guest.
    public func copyToGuest(hostPath: String, guestPath: String, in vm: VirtualMachine) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: hostPath, isDirectory: &isFolder) else {
            throw ScriptError("No file at \(hostPath) on the Mac.")
        }
        if isFolder.boolValue {
            _ = try copyFolderToGuest(hostFolder: hostPath, guestPath: guestPath, in: vm)
            return
        }
        if Self.usesSSH(vm) { return try macWriteFile(guestPath, fromHostFile: hostPath, append: false, in: vm) }
        let isNew = guestPath.hasPrefix("/") ? try prepareLinuxFile(guestPath, in: vm) : false
        _ = try guestScript(vm, timeout: 3600, """
            set f to open file vm at \(appleScriptLiteral(guestPath)) for writing
                    push f from POSIX file \(appleScriptLiteral(hostPath))
            """)
        finishLinuxFile(guestPath, isNew: isNew, in: vm)
    }

    /// Copies a file from the guest to the Mac and returns where it went: `hostPath`, or a file in
    /// it named like the guest file when it's a folder. It goes to a temporary file first and
    /// replaces the target only once the copy has worked, so a failed copy never leaves an empty
    /// or half-written file where a good one was.
    ///
    /// The final path is checked against `policy` (the guest's file name mustn't decide where it
    /// lands), and the file is quarantined, so macOS checks it before it can run.
    @discardableResult
    public func copyFromGuest(guestPath: String, hostPath: String, policy: Policy = Policy(), in vm: VirtualMachine) throws -> String {
        var target = hostPath
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: hostPath, isDirectory: &isFolder), isFolder.boolValue {
            target = (hostPath as NSString).appendingPathComponent(Self.guestFileName(guestPath))
        }
        target = try policy.checkHostPath(target, writing: true)
        if FileManager.default.fileExists(atPath: target, isDirectory: &isFolder), isFolder.boolValue {
            throw ScriptError("\(target) on the Mac is a folder, so the file \(guestPath) can't replace it. Give a file path or another folder.")
        }
        let folder = (target as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let partial = (folder as NSString).appendingPathComponent(".\((target as NSString).lastPathComponent).utm-mcp-\(UUID().uuidString.prefix(8)).partial")
        // UTM opens the destination for writing, so it has to exist.
        guard FileManager.default.createFile(atPath: partial, contents: nil) else {
            throw ScriptError("Couldn't create a file in \(folder) on the Mac.")
        }
        do {
            try pullGuestFile(guestPath, toHostFile: partial, in: vm)
            Self.quarantine(partial)
            if FileManager.default.fileExists(atPath: target) {
                _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: target), withItemAt: URL(fileURLWithPath: partial))
            } else {
                try FileManager.default.moveItem(atPath: partial, toPath: target)
            }
        } catch {
            try? FileManager.default.removeItem(atPath: partial)
            throw error
        }
        return target
    }

    /// The last part of a Windows or Linux guest path, safe as a file name on the Mac: never
    /// "." or "..", and with no colons or control characters.
    public static func guestFileName(_ guestPath: String) -> String {
        let name = guestPath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? ""
        if name.isEmpty || name.hasSuffix(":") || name == "." || name == ".." { return "file" }
        let cleaned = String(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0 == ":" ? "-" : Character($0) })
        return cleaned.allSatisfy({ $0 == "." }) ? "file" : cleaned
    }

    /// Marks a file from a guest the way browsers mark downloads, so Gatekeeper checks it before
    /// it can run on the Mac.
    static func quarantine(_ path: String) {
        let value = String(format: "0081;%08x;utm-mcp;", Int(Date().timeIntervalSince1970))
        _ = value.withCString { setxattr(path, "com.apple.quarantine", $0, strlen($0), 0, XATTR_NOFOLLOW) }
    }

    /// A path for `name` in `folder` that doesn't exist yet and isn't in `taken`: name, then
    /// "name 2.ext", "name 3.ext" and so on.
    public static func freePath(for name: String, in folder: String, taken: Set<String> = []) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = (folder as NSString).appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate) || taken.contains(candidate) {
            candidate = (folder as NSString).appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Copies a guest file into the existing Mac file `hostFile`, through the guest agent or SSH.
    func pullGuestFile(_ guestPath: String, toHostFile hostFile: String, in vm: VirtualMachine) throws {
        if Self.usesSSH(vm) { return try macPull(guestPath, toHostFile: hostFile, in: vm) }
        _ = try guestScript(vm, timeout: 3600, """
            set f to open file vm at \(appleScriptLiteral(guestPath)) for reading
                    pull f to POSIX file \(appleScriptLiteral(hostFile))
            """)
    }

    /// Copies the Mac file `hostFile` to `guestPath` (replacing it), through the guest agent or SSH.
    func pushGuestFile(_ hostFile: String, to guestPath: String, in vm: VirtualMachine) throws {
        if Self.usesSSH(vm) { return try macWriteFile(guestPath, fromHostFile: hostFile, append: false, private: true, in: vm) }
        _ = try guestScript(vm, timeout: 3600, """
            set f to open file vm at \(appleScriptLiteral(guestPath)) for writing
                    push f from POSIX file \(appleScriptLiteral(hostFile))
            """)
    }

    /// The guest's IP addresses, IPv4 first. For an Apple Virtualization VM, its address once
    /// utm-mcp can reach it as root over SSH.
    public func ipAddresses(of vm: VirtualMachine, timeout: TimeInterval = 60) throws -> [String] {
        if Self.usesSSH(vm) {
            let out = try ssh(vm, Self.rootCommand("true"), timeout: min(timeout, 30))
            guard out.status == 0 else {
                throw ScriptError("\(vm.name) answers over SSH, but utm-mcp can't act as root there (\(out.stderr)). Run install_guest_tools with the guest's username and password to set it up again.")
            }
            return [try sshHost(of: vm)]
        }
        let output = try guestScript(vm, timeout: timeout, """
            set AppleScript's text item delimiters to linefeed
                    return (query ip vm) as text
            """)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Runs guest-agent AppleScript, turning "agent not running" errors into advice.
    func guestScript(_ vm: VirtualMachine, timeout: TimeInterval, _ body: String) throws -> String {
        do {
            return try runner.run(tell(vm, """
                with timeout of \(Int(timeout.rounded(.up))) seconds
                        \(body)
                    end timeout
                """))
        } catch let error as ScriptError where error.message.localizedCaseInsensitiveContains("guest agent") {
            throw ScriptError("\(vm.name)'s guest agent isn't answering. It needs the VM running with UTM's guest tools (Windows) or qemu-guest-agent (Linux) installed, and it takes a minute after boot. (\(error.message))")
        }
    }
}

extension UTM {
    /// PowerShell that starts a program in the signed-in Windows user's desktop session, where it's
    /// visible, using a one-off scheduled task (the guest agent itself runs as SYSTEM in session 0).
    static func launchScript(program: String, arguments: String?, workingDirectory: String?, elevated: Bool) -> String {
        func quoted(_ s: String) -> String { psLiteral(s) }
        let isExplorer = ["explorer", "explorer.exe"].contains(program.lowercased().split(separator: "\\").last.map(String.init) ?? "")
        var action = "New-ScheduledTaskAction -Execute \(quoted(program))"
        if let arguments, !arguments.isEmpty { action += " -Argument \(quoted(arguments))" }
        if let workingDirectory, !workingDirectory.isEmpty { action += " -WorkingDirectory \(quoted(workingDirectory))" }
        return """
            $user = (Get-CimInstance Win32_ComputerSystem).UserName
            if (-not $user) { [Console]::Error.WriteLine('Nobody is signed in to the desktop, so there is no session to open it in. Sign in first (type_text/click on the sign-in screen).'); exit 2 }
            $name = 'utm-mcp-launch-' + [guid]::NewGuid()
            $action = \(action)
            $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel \(elevated ? "Highest" : "Limited")
            $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings | Out-Null
            try {
                Start-ScheduledTask -TaskName $name
                # Watch for 3 seconds (up to 10 if it hasn't begun): something that exits in that
                # time is reported with its exit code, something still running has started.
                $settle = (Get-Date).AddSeconds(3); $deadline = (Get-Date).AddSeconds(10)
                do {
                    Start-Sleep -Milliseconds 300
                    $info = Get-ScheduledTaskInfo -TaskName $name
                    $state = (Get-ScheduledTask -TaskName $name).State
                    $finished = $state -ne 'Running' -and $info.LastTaskResult -ne 267011 -and $info.LastTaskResult -ne 267009
                } while (-not $finished -and ((Get-Date) -lt $settle -or ($info.LastTaskResult -eq 267011 -and (Get-Date) -lt $deadline)))
                $result = $info.LastTaskResult
            } finally {
                Unregister-ScheduledTask -TaskName $name -Confirm:$false
            }
            if (-not $finished) { "Started in $user's session." }
            elseif ($result -eq 0) { "Ran in $user's session and exited with code 0 within 3 seconds. Some programs (notepad.exe on Windows 11, Store apps) hand over to an app that stays open, so its window may well be there: screenshot or find_text shows it." }
            elseif (\(isExplorer ? "$true" : "$false") -and $result -eq 1) { "Opened in $user's session (explorer.exe hands documents, folders and ms-settings:/URLs to the desktop that's already running, then exits with 1)." }
            elseif ($result -lt 2147483648) { [Console]::Error.WriteLine("It started in $user's session but exited straight away with code $result."); exit 1 }
            else {
                $why = switch ($result) { 2147942402 { ': file not found (give the full path, or a name on the PATH)' } 2147942405 { ': access denied (try elevated)' } default { '' } }
                [Console]::Error.WriteLine(("It didn't start in $user's session: task result 0x{0:X}" -f $result) + $why + '.'); exit 1
            }
            """
    }

    /// Starts a program on the signed-in user's desktop (Windows guests).
    /// `argumentList` is used in macOS guests (each item one argument); `arguments` in Windows.
    public func launch(_ program: String, arguments: String?, argumentList: [String] = [], workingDirectory: String?, elevated: Bool,
                       in vm: VirtualMachine) throws -> GuestCommandResult {
        if Self.usesSSH(vm) { return try macLaunch(program, arguments: argumentList, workingDirectory: workingDirectory, in: vm) }
        return try run(Self.launchScript(program: program, arguments: arguments, workingDirectory: workingDirectory, elevated: elevated),
                shell: .powershell, timeout: 60, in: vm)
    }
}
