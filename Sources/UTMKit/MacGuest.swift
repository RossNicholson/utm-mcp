import Foundation

/// How utm-mcp reaches inside a VM on UTM's Apple Virtualization backend. Those VMs have no guest
/// agent, so commands and files go over SSH instead: utm-mcp's own key, an account with
/// passwordless sudo, and the guest's address from the Mac's DHCP leases. create_vm os macos
/// sets all of that up; install_guest_tools does it for a macOS VM made some other way.
public struct SSHAccess: Codable, Equatable, Sendable {
    public var username: String
    /// Kept so the guest can be signed in to on its screen and set up again; never shown.
    public var password: String?

    public init(username: String, password: String?) {
        self.username = username
        self.password = password
    }

    static let fileName = "utm-mcp-ssh.json"
    static let knownHostsName = "utm-mcp-known_hosts"
}

extension UTM {
    /// Whether `vm`'s guest is reached over SSH (Apple backend) rather than a guest agent.
    public static func usesSSH(_ vm: VirtualMachine) -> Bool { vm.backend == "apple" }

    /// What answers for the guest in messages: "Its guest agent", or "SSH" for Apple VMs.
    public static func agentName(_ vm: VirtualMachine) -> String { usesSSH(vm) ? "SSH" : "Its guest agent" }

    // MARK: Keys and settings

    /// utm-mcp's own SSH key folder, made on first use.
    static var sshFolder: String {
        let base = ProcessInfo.processInfo.environment["UTM_MCP_SSH_DIR"].flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/utm-mcp/ssh")
        return base
    }

    /// The private key utm-mcp signs in with, generated (ed25519, no passphrase) the first time.
    static func sshKey() throws -> String {
        let folder = sshFolder
        let key = (folder as NSString).appendingPathComponent("id_ed25519")
        if FileManager.default.fileExists(atPath: key) { return key }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = try tool("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "utm-mcp", "-f", key])
        return key
    }

    static func sshPublicKey() throws -> String {
        try String(contentsOfFile: try sshKey() + ".pub", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func sshAccessExists(_ vm: VirtualMachine, _ utm: UTM) -> Bool { utm.sshAccess(of: vm) != nil }

    /// The account utm-mcp uses in `vm`, from its bundle, or nil if it hasn't been set up.
    func sshAccess(of vm: VirtualMachine) -> SSHAccess? {
        guard let bundle = try? bundlePath(of: vm),
              let data = try? Data(contentsOf: URL(fileURLWithPath: bundle).appendingPathComponent(SSHAccess.fileName)) else { return nil }
        return try? JSONDecoder().decode(SSHAccess.self, from: data)
    }

    func saveSSHAccess(_ access: SSHAccess, of vm: VirtualMachine) throws {
        let bundle = try bundlePath(of: vm)
        let url = URL(fileURLWithPath: bundle).appendingPathComponent(SSHAccess.fileName)
        let data = try JSONEncoder().encode(access)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func requireSSHAccess(_ vm: VirtualMachine) throws -> SSHAccess {
        guard let access = sshAccess(of: vm) else {
            throw ScriptError("\(vm.name) is an Apple Virtualization VM, which has no guest agent: utm-mcp reaches it over SSH, and that isn't set up yet. Run install_guest_tools with the guest's username and password (Remote Login must be on in the guest: System Settings > General > Sharing). VMs made with create_vm os macos are set up already.")
        }
        return access
    }

    // MARK: Finding the guest

    /// The MAC addresses of `vm`'s network cards, from its config.plist.
    func macAddresses(of vm: VirtualMachine) -> [String] {
        guard let bundle = try? bundlePath(of: vm),
              let data = try? Data(contentsOf: URL(fileURLWithPath: bundle).appendingPathComponent("config.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
        return (plist["Network"] as? [[String: Any]] ?? []).compactMap { $0["MacAddress"] as? String }
    }

    /// "0a:1:ff:…" and "0A:01:FF:…" alike, as lowercase two-digit pairs.
    static func normalisedMAC(_ mac: String) -> String {
        mac.split(separator: ":").map { part in part.count == 1 ? "0" + part.lowercased() : part.lowercased() }.joined(separator: ":")
    }

    /// The addresses the Mac's DHCP server (vmnet, for shared networking) gave these MAC
    /// addresses, newest lease first. The file lists leading zeros dropped ("1,a:b:…").
    static func leasedAddresses(for macs: [String], leases: String) -> [String] {
        let wanted = Set(macs.map(normalisedMAC))
        var found: [(ip: String, lease: UInt64)] = []
        for block in leases.components(separatedBy: "}") {
            var ip: String?, hw: String?, lease: UInt64 = 0
            for line in block.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("ip_address=") { ip = String(trimmed.dropFirst("ip_address=".count)) }
                if trimmed.hasPrefix("hw_address=") {
                    let value = trimmed.dropFirst("hw_address=".count)
                    hw = String(value.split(separator: ",", maxSplits: 1).last ?? "")
                }
                if trimmed.hasPrefix("lease=") { lease = UInt64(trimmed.dropFirst("lease=0x".count), radix: 16) ?? 0 }
            }
            if let ip, let hw, wanted.contains(normalisedMAC(hw)) { found.append((ip, lease)) }
        }
        var seen = Set<String>()
        return found.sorted { $0.lease > $1.lease }.map(\.ip).filter { seen.insert($0).inserted }
    }

    /// The guest's address: from the DHCP leases (shared and host networks), else the Mac's ARP
    /// table (bridged networks).
    func sshHost(of vm: VirtualMachine) throws -> String {
        let macs = macAddresses(of: vm)
        guard !macs.isEmpty else { throw ScriptError("\(vm.name) has no network card, so utm-mcp can't reach it over SSH.") }
        if let leases = try? String(contentsOfFile: "/var/db/dhcpd_leases", encoding: .utf8),
           let ip = Self.leasedAddresses(for: macs, leases: leases).first {
            return ip
        }
        if let arp = try? Self.tool("/usr/sbin/arp", ["-an"]) {
            let wanted = Set(macs.map(Self.normalisedMAC))
            for line in arp.split(whereSeparator: \.isNewline) {
                // ? (192.168.1.20) at 2:a:b:c:d:e on en0 ifscope [ethernet]
                let parts = line.split(separator: " ")
                guard parts.count > 3, parts[2] == "at", wanted.contains(Self.normalisedMAC(String(parts[3]))) else { continue }
                return parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            }
        }
        throw ScriptError("\(vm.name) has no IP address yet (nothing in the Mac's DHCP leases for its network card). It may still be starting up: wait_for_vm until agent.")
    }

    // MARK: Running ssh

    struct SSHOutput {
        let status: Int32
        let stdout: Data
        let stderr: String
    }

    /// Options for every connection to `vm`. Host keys are remembered per VM, in its bundle.
    func sshOptions(for vm: VirtualMachine, timeout: TimeInterval = 10) throws -> [String] {
        let bundle = try bundlePath(of: vm)
        return [
            "-o", "UserKnownHostsFile=" + (bundle as NSString).appendingPathComponent(SSHAccess.knownHostsName),
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=\(Int(max(2, min(timeout, 20))))",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4",
            "-o", "LogLevel=ERROR", "-o", "ControlMaster=no", "-o", "ControlPath=none",
            "-F", "/dev/null",
        ]
    }

    /// Runs `remote` (a command line for the guest's login shell) over SSH with utm-mcp's key.
    /// stdin comes from `input` data or the file at `inputFile`; stdout goes to `outputFile` if
    /// given (and is then empty in the result).
    func ssh(_ vm: VirtualMachine, _ remote: String, input: Data? = nil, inputFile: String? = nil, outputFile: String? = nil,
             timeout: TimeInterval, access: SSHAccess? = nil, password: String? = nil) throws -> SSHOutput {
        let access = try access ?? requireSSHAccess(vm)
        let host = try sshHost(of: vm)
        var arguments = try sshOptions(for: vm, timeout: timeout)
        var environment = ProcessInfo.processInfo.environment
        var askpassFolder: String?
        if let password {
            // ssh only reads a password from a terminal or SSH_ASKPASS: a one-off script that
            // prints it from a private file, so it's never on a command line.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-askpass-\(UUID().uuidString)").path
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let secret = (folder as NSString).appendingPathComponent("p")
            FileManager.default.createFile(atPath: secret, contents: Data(password.utf8), attributes: [.posixPermissions: 0o600])
            let script = (folder as NSString).appendingPathComponent("askpass")
            FileManager.default.createFile(atPath: script, contents: Data("#!/bin/sh\n/bin/cat \(Self.shQuote(secret))\n".utf8), attributes: [.posixPermissions: 0o700])
            environment["SSH_ASKPASS"] = script
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["DISPLAY"] = environment["DISPLAY"] ?? ":0"
            arguments += ["-o", "PubkeyAuthentication=no", "-o", "PreferredAuthentications=keyboard-interactive,password", "-o", "NumberOfPasswordPrompts=1"]
            askpassFolder = folder
        } else {
            arguments += ["-i", try Self.sshKey(), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "PasswordAuthentication=no"]
        }
        defer { if let askpassFolder { try? FileManager.default.removeItem(atPath: askpassFolder) } }
        arguments += ["-l", access.username, host, "--", remote]

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments
        process.environment = environment
        let output = Pipe(), error = Pipe()
        var outHandle: FileHandle?
        if let outputFile {
            guard let handle = FileHandle(forWritingAtPath: outputFile) else { throw ScriptError("Couldn't write to \(outputFile) on the Mac.") }
            outHandle = handle
            process.standardOutput = handle
        } else {
            process.standardOutput = output
        }
        defer { try? outHandle?.close() }
        var inPipe: Pipe?
        var inHandle: FileHandle?
        if let inputFile {
            guard let handle = FileHandle(forReadingAtPath: inputFile) else { throw ScriptError("Couldn't read \(inputFile) on the Mac.") }
            inHandle = handle
            process.standardInput = handle
        } else if input != nil {
            inPipe = Pipe()
            process.standardInput = inPipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        defer { try? inHandle?.close() }
        process.standardError = error

        try process.run()
        var outData = Data(), errData = Data()
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 30, execute: killer)
        defer { killer.cancel() }
        try CallContext.track(process) {
            let group = DispatchGroup()
            DispatchQueue.global().async(group: group) { errData = error.fileHandleForReading.readDataToEndOfFile() }
            if let input, let inPipe {
                DispatchQueue.global().async(group: group) {
                    inPipe.fileHandleForWriting.write(input)
                    try? inPipe.fileHandleForWriting.close()
                }
            }
            if outputFile == nil { outData = output.fileHandleForReading.readDataToEndOfFile() }
            process.waitUntilExit()
            group.wait()
        }
        let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // 255 is ssh's own failure (no route, refused, key not accepted), not the command's.
        if process.terminationStatus == 255 {
            // A stopped or paused VM looks just like a slow one to ssh: say which it is.
            if let current = try? find(vm.id), current.status != "started" {
                throw ScriptError("\(vm.name) is \(current.status), so it can't answer over SSH. \(current.status == "paused" ? "start_vm resumes it." : "Start it with start_vm, then wait_for_vm until agent.")")
            }
            throw ScriptError(Self.friendlySSHError(stderr, vm: vm, host: host, user: access.username))
        }
        return SSHOutput(status: process.terminationStatus, stdout: outData, stderr: stderr)
    }

    static func friendlySSHError(_ text: String, vm: VirtualMachine, host: String, user: String) -> String {
        let lower = text.lowercased()
        if lower.contains("permission denied") {
            return "\(vm.name) (\(host)) refused utm-mcp's SSH key for \(user). Run install_guest_tools with the guest's username and password to set it up again. (\(text))"
        }
        if lower.contains("connection refused") {
            return "\(vm.name) (\(host)) isn't accepting SSH: Remote Login is off in the guest, or it's still starting up. (\(text))"
        }
        if lower.contains("host key") && lower.contains("changed") || lower.contains("identification has changed") {
            return "\(vm.name)'s SSH host key has changed since utm-mcp last connected (reinstalled?). If that's expected, delete \(SSHAccess.knownHostsName) in its bundle. (\(text))"
        }
        if lower.contains("timed out") || lower.contains("no route") || lower.contains("host is down") {
            return "\(vm.name) (\(host)) isn't answering over SSH yet: it may still be starting up. (\(text))"
        }
        return "Couldn't reach \(vm.name) (\(host)) over SSH: \(text.isEmpty ? "ssh failed" : text)"
    }

    /// A command line for the guest's login shell that runs `script` with /bin/sh as root, with
    /// `arguments` as $1, $2…. The script travels as base64, so no quoting can break it.
    static func rootCommand(_ script: String, arguments: [String] = [], asRoot: Bool = true) -> String {
        let encoded = Data(script.utf8).base64EncodedString()
        let args = arguments.map(shQuote).joined(separator: " ")
        return "\(asRoot ? "sudo -n " : "")/bin/sh -c \"$(echo \(encoded) | /usr/bin/base64 -D)\" utm-mcp \(args)"
    }

    /// Runs a small script as root and returns stdout, throwing with stderr if it fails.
    @discardableResult
    func macScript(_ vm: VirtualMachine, _ script: String, arguments: [String] = [], input: Data? = nil, timeout: TimeInterval = 60) throws -> String {
        let out = try ssh(vm, Self.rootCommand(script, arguments: arguments), input: input, timeout: timeout)
        guard out.status == 0 else {
            if out.stderr.contains("a password is required") || out.stderr.contains("sudo:") {
                throw ScriptError("sudo in \(vm.name) asked for a password, so utm-mcp can't act as root there. Run install_guest_tools with the guest's username and password to set it up again. (\(out.stderr))")
            }
            throw ScriptError(out.stderr.isEmpty ? "The command failed in \(vm.name) (exit code \(out.status))." : out.stderr)
        }
        return String(decoding: out.stdout, as: UTF8.self)
    }

    // MARK: Commands

    /// Where commands keep their files in the guest: one folder per command, named by its pid.
    static let macJobFolder = "/var/tmp/utm-mcp"

    /// Runs a command in a macOS guest as root (or as the signed-in user with `asUser`, in their
    /// desktop session). It runs detached, so a command that outlives `timeout` keeps going and
    /// check_command picks it up by pid.
    func macRun(_ command: String, shell: GuestShell, arguments: [String], input: String?, timeout: TimeInterval,
                asUser: Bool = false, elevated: Bool = false, in vm: VirtualMachine) throws -> GuestCommandResult {
        let script: String
        switch shell {
        case .sh: script = command
        case .none: script = "exec " + ([command] + arguments).map(Self.shQuote).joined(separator: " ")
        case .powershell, .cmd: throw ScriptError("\(vm.name) runs macOS: use shell sh (or none), not \(shell.rawValue).")
        }
        let access = try requireSSHAccess(vm)
        let payload = Data((input ?? "").utf8)
        let launched = try ssh(vm, Self.rootCommand(Self.macLauncherScript, arguments: [asUser ? "user" : "root", access.username, elevated ? "yes" : "no", Data(script.utf8).base64EncodedString()]),
                               input: payload, timeout: 60, access: access)
        guard launched.status == 0, let pid = Int(String(decoding: launched.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ScriptError("Couldn't start the command in \(vm.name): \(launched.stderr.isEmpty ? "no pid came back" : launched.stderr)")
        }
        return try macCommandResult(pid: pid, timeout: timeout, in: vm)
    }

    /// Stages a command in its own folder under macJobFolder and starts it detached, as root or as
    /// the user ($1 root/user, $2 user, $3 elevated yes/no, $4 the script in base64; stdin is its
    /// input). Prints the pid, which names the folder.
    static let macLauncherScript = """
        set -e
        umask 077
        base=\(Self.macJobFolder); mkdir -p "$base"; chmod 711 "$base"
        stage=$(mktemp -d "$base/new.XXXXXX")
        printf %s "$4" | /usr/bin/base64 -D > "$stage/cmd"
        cat > "$stage/in"
        mode="$1"; user="$2"; elevated="$3"
        uid=$(id -u "$user" 2>/dev/null || echo 0)
        home=$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | sed 's/^NFSHomeDirectory: //')
        [ -d "$home" ] || home=/var/root
        export PATH=/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
        # SSH and launchctl give no locale, and tools like pbcopy then read text as MacRoman.
        export LANG=en_US.UTF-8 LC_CTYPE=en_US.UTF-8
        /bin/sh -c '
            d="$0/$$"; rm -rf "$d"; mv "$1" "$d"; cd /
            if [ "$2" = user ]; then
                chown -R "$3" "$d"; chmod 700 "$d"
                if [ "$5" = yes ]; then run="launchctl asuser $4 /bin/sh"; cd "$6"
                else run="launchctl asuser $4 sudo -u $3 -H /bin/sh"; cd "$6"; fi
            else run="/bin/sh"; cd /var/root; fi
            $run "$d/cmd" < "$d/in" > "$d/out" 2> "$d/err"
            echo $? > "$d/code.tmp"; mv "$d/code.tmp" "$d/code"
        ' "$base" "$stage" "$mode" "$user" "$uid" "$elevated" "$home" < /dev/null > /dev/null 2>&1 &
        echo $!
        """

    /// Waits for the command in folder $1 for up to $2 seconds, then prints gone, running, or
    /// exited, its code, and the size and start (base64, one line) of stdout and stderr.
    static func macWaiterScript(limit: Int) -> String {
        """
            d=\(Self.macJobFolder)/$1
            if [ ! -d "$d" ]; then echo gone; exit 0; fi
            end=$(( $(date +%s) + $2 ))
            while [ ! -e "$d/code" ] && [ "$(date +%s)" -lt "$end" ]; do sleep 0.25; done
            if [ ! -e "$d/code" ]; then echo running; exit 0; fi
            echo exited; cat "$d/code"
            for f in out err; do
                s=$(stat -f %z "$d/$f" 2>/dev/null || echo 0); echo "$s"
                head -c \(limit) "$d/$f" 2>/dev/null | /usr/bin/base64 | tr -d '\\n'; echo
            done
            """
    }

    /// Waits up to `timeout` for the command with `pid` to finish and returns its result.
    func macCommandResult(pid: Int, timeout: TimeInterval, in vm: VirtualMachine) throws -> GuestCommandResult {
        let limit = Self.outputLimit
        let out = try ssh(vm, Self.rootCommand(Self.macWaiterScript(limit: limit), arguments: [String(pid), String(Int(timeout.rounded(.up)))]), timeout: timeout + 60)
        guard out.status == 0 else { throw ScriptError("Couldn't check on the command in \(vm.name): \(out.stderr)") }
        let lines = String(decoding: out.stdout, as: UTF8.self).components(separatedBy: "\n")
        switch lines.first {
        case "gone":
            throw ScriptError("\(vm.name) has no command with pid \(pid) waiting. Its result was already returned once, or the guest restarted.")
        case "running":
            return GuestCommandResult(pid: pid, exited: false, exitCode: nil, stdout: "", stderr: "")
        default:
            guard lines.count >= 6 else { throw ScriptError("Unexpected reply from \(vm.name): \(lines.prefix(3).joined(separator: " "))") }
            let code = Int(lines[1].trimmingCharacters(in: .whitespaces))
            let outSize = Int(lines[2]) ?? 0, errSize = Int(lines[4]) ?? 0
            func text(_ base64: String) -> String {
                Self.decodeText(Data(base64Encoded: base64.replacingOccurrences(of: "\n", with: "")) ?? Data(), cut: true)
            }
            var notes: [String] = []
            let folder = "\(Self.macJobFolder)/\(pid)"
            if outSize > limit { notes.append("stdout is longer than \(limit / 1000) KB: the start is shown. All of it is in \(folder)/out in the guest (copy_from_guest it to read the rest).") }
            if errSize > limit { notes.append("stderr is longer than \(limit / 1000) KB: the start is shown. All of it is in \(folder)/err in the guest.") }
            let result = GuestCommandResult(pid: pid, exited: true, exitCode: code, stdout: text(lines[3]), stderr: text(lines[5]),
                                            note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
            let keep = !notes.isEmpty
            _ = try? ssh(vm, Self.rootCommand(keep ? "rm -f \"$1/cmd\" \"$1/in\"" : "rm -rf \"$1\"", arguments: [folder]), timeout: 30)
            return result
        }
    }

    // MARK: Files

    func macReadFile(_ path: String, maxBytes: Int, in vm: VirtualMachine) throws -> Data {
        let out = try ssh(vm, Self.rootCommand(#"if [ -d "$1" ]; then echo "$1 is a folder." >&2; exit 1; fi; head -c "$2" "$1""#, arguments: [path, String(maxBytes + 1)]),
                          timeout: 600)
        guard out.status == 0 else { throw ScriptError(Self.fileError(out.stderr, path: path)) }
        return out.stdout
    }

    static func fileError(_ stderr: String, path: String) -> String {
        if stderr.contains("No such file") { return "No such file in the guest: \(path)" }
        return stderr.isEmpty ? "Couldn't use \(path) in the guest." : stderr
    }

    /// Writes stdin to `path` in the guest as root. A new file goes to the owner of its folder
    /// (mode 644), or stays root's own (600) when `private`.
    static let macWriteScript = """
        f="$1"; new=no
        [ -e "$f" ] || new=yes
        if [ "$new" = yes ]; then (umask 077; : > "$f") || exit 1; fi
        if [ "$2" = append ]; then cat >> "$f"; else cat > "$f"; fi || exit 1
        if [ "$new" = yes ] && [ "$3" != private ]; then chown "$(stat -f %u:%g "$(dirname "$f")")" "$f"; chmod 644 "$f"; fi
        exit 0
        """

    func macWriteFile(_ path: String, data: Data? = nil, fromHostFile: String? = nil, append: Bool, private isPrivate: Bool = false, in vm: VirtualMachine) throws {
        let out = try ssh(vm, Self.rootCommand(Self.macWriteScript, arguments: [path, append ? "append" : "replace", isPrivate ? "private" : "shared"]),
                          input: fromHostFile == nil ? (data ?? Data()) : nil, inputFile: fromHostFile, timeout: 3600)
        guard out.status == 0 else { throw ScriptError(Self.fileError(out.stderr, path: path)) }
    }

    /// Copies a guest file into the existing Mac file `hostFile`.
    func macPull(_ path: String, toHostFile hostFile: String, in vm: VirtualMachine) throws {
        let out = try ssh(vm, Self.rootCommand(#"if [ -d "$1" ]; then echo "$1 is a folder." >&2; exit 1; fi; cat "$1""#, arguments: [path]),
                          outputFile: hostFile, timeout: 3600)
        guard out.status == 0 else { throw ScriptError(Self.fileError(out.stderr, path: path)) }
    }

    // MARK: Session

    /// The user signed in at the guest's screen, or nil at the login window.
    func macConsoleUser(_ vm: VirtualMachine, timeout: TimeInterval = 20) throws -> String? {
        let user = try macScript(vm, "stat -f %Su /dev/console", timeout: timeout).trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty || user == "root" ? nil : user
    }

    /// Opens an app, document, folder or URL in the signed-in user's session, or starts an
    /// executable there.
    func macLaunch(_ program: String, arguments: [String], workingDirectory: String?, in vm: VirtualMachine) throws -> GuestCommandResult {
        guard try macConsoleUser(vm) != nil else {
            throw ScriptError("Nobody is signed in to \(vm.name)'s desktop, so there's no session to open it in. Sign in first (type_text the password on the login screen), or wait_for_vm until signed_in.")
        }
        var script = workingDirectory.map { "cd \(Self.shQuote($0)) || exit 1\n" } ?? ""
        let quotedArgs = arguments.map(Self.shQuote).joined(separator: " ")
        let isURL = program.contains("://") || program.hasPrefix("x-apple.systempreferences:")
        if isURL {
            script += "open \(Self.shQuote(program))"
        } else if program.hasPrefix("/") && !program.hasSuffix(".app") && !program.hasSuffix(".app/") {
            // A file: run it if it's a program, otherwise open it with its app.
            script += """
                p=\(Self.shQuote(program))
                if [ -f "$p" ] && [ -x "$p" ]; then nohup "$p" \(quotedArgs) > /dev/null 2>&1 & echo "Started $p (pid $!)."
                else open "$p"\(arguments.isEmpty ? "" : " --args " + quotedArgs); fi
                """
        } else {
            script += "open -a \(Self.shQuote(program))\(arguments.isEmpty ? "" : " --args " + quotedArgs)"
        }
        return try macRun(script, shell: .sh, arguments: [], input: nil, timeout: 60, asUser: true, in: vm)
    }

    // MARK: Setting up access

    /// Sets up utm-mcp's access to a macOS guest: signs in once with the password, adds
    /// utm-mcp's key to the account and lets it use sudo without a password, then checks the key
    /// works. Remote Login must be on in the guest.
    public func setUpSSH(_ vm: VirtualMachine, username: String, password: String) throws {
        guard vm.status == "started" else { throw ScriptError("\(vm.name) has to be running to set up SSH access. start_vm it first.") }
        let access = SSHAccess(username: username, password: password)
        let key = try Self.sshPublicKey()
        let addKey = """
            umask 077; mkdir -p ~/.ssh; touch ~/.ssh/authorized_keys
            k=$(cat); grep -qxF "$k" ~/.ssh/authorized_keys || printf '%s\\n' "$k" >> ~/.ssh/authorized_keys
            """
        let first = try ssh(vm, Self.rootCommand(addKey, asRoot: false), input: Data((key + "\n").utf8), timeout: 60, access: access, password: password)
        guard first.status == 0 else { throw ScriptError("Signed in to \(vm.name) as \(username), but couldn't add utm-mcp's key: \(first.stderr)") }
        // sudo reads the password from stdin (-S) once; after that it needs none for this user.
        let sudoers = """
            IFS= read -r pw
            line="\(username) ALL=(ALL) NOPASSWD: ALL"
            printf '%s\\n' "$pw" | sudo -S -p '' /bin/sh -c "printf '%s\\n' '$line' > /etc/sudoers.d/utm-mcp && chmod 440 /etc/sudoers.d/utm-mcp && visudo -cf /etc/sudoers.d/utm-mcp > /dev/null || { rm -f /etc/sudoers.d/utm-mcp; exit 1; }"
            """
        let second = try ssh(vm, Self.rootCommand(sudoers, asRoot: false), input: Data((password + "\n").utf8), timeout: 60, access: access, password: password)
        guard second.status == 0 else {
            throw ScriptError("Signed in to \(vm.name) as \(username), but sudo refused (is \(username) an administrator, and the password right?): \(second.stderr)")
        }
        try saveSSHAccess(access, of: vm)
        let check = try ssh(vm, Self.rootCommand("id -un"), timeout: 30, access: access)
        guard check.status == 0, String(decoding: check.stdout, as: UTF8.self).contains("root") else {
            throw ScriptError("utm-mcp's key was added to \(vm.name), but running as root with it failed: \(check.stderr)")
        }
    }
}
