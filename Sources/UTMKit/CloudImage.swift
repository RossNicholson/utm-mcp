import Foundation

/// Linux VMs from a distribution's cloud image: a ready-installed disk that cloud-init sets up on
/// first boot from a small "cidata" seed disk (user, SSH key, hostname, packages, guest agent).
/// From nothing to a guest agent that answers in about 20 s once the image is cached (measured).
///
/// The seed is a fixed VirtIO disk, not a removable USB one: USB storage turns up too late in boot
/// for cloud-init to find it (seen live: the VM booted with the image's defaults). UTM converts it
/// to a small qcow2 in the bundle; start_vm removes it once the VM has been set up.
public struct CloudSetup: Sendable, Equatable {
    public var username: String
    /// nil: no password, and the console signs the user in by itself (like a Windows VM with no
    /// password). Either way the user has sudo without a password.
    public var password: String?
    /// OpenSSH public keys to allow for the user.
    public var sshKeys: [String]
    public var hostname: String
    /// Extra packages to install on first boot.
    public var packages: [String]

    public init(username: String = "dev", password: String? = nil, sshKeys: [String] = [], hostname: String, packages: [String] = []) {
        self.username = username
        self.password = password
        self.sshKeys = sshKeys
        self.hostname = hostname
        self.packages = packages
    }

    /// The Mac user's own SSH public keys (~/.ssh/*.pub), if any.
    public static func macSSHKeys() -> [String] {
        let folder = (NSHomeDirectory() as NSString).appendingPathComponent(".ssh")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return files.filter { $0.hasSuffix(".pub") }.sorted().compactMap {
            let key = (try? String(contentsOfFile: (folder as NSString).appendingPathComponent($0), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return key?.hasPrefix("ssh-") == true || key?.hasPrefix("ecdsa-") == true ? key : nil
        }
    }

    /// A hostname made from a VM name: lowercase letters, digits and hyphens, at most 63.
    public static func hostname(for vmName: String) -> String {
        var out = ""
        for c in vmName.lowercased() {
            if c.isASCII && (c.isLetter || c.isNumber) { out.append(c) }
            else if !out.hasSuffix("-") { out.append("-") }
        }
        let trimmed = String(out.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(63))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "linux" : trimmed
    }

    /// cloud-init user-data.
    func userData() -> String {
        func yaml(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var lines = [
            "#cloud-config",
            "hostname: \(yaml(hostname))",
            "users:",
            "  - name: \(yaml(username))",
            "    groups: [sudo, adm]",
            "    sudo: \"ALL=(ALL) NOPASSWD:ALL\"",
            "    shell: /bin/bash",
        ]
        if let password {
            lines += ["    lock_passwd: false", "    plain_text_passwd: \(yaml(password))"]
        } else {
            lines.append("    lock_passwd: true")
        }
        if !sshKeys.isEmpty {
            lines.append("    ssh_authorized_keys:")
            lines += sshKeys.map { "      - \(yaml($0))" }
        }
        let all = ["qemu-guest-agent"] + packages.filter { $0 != "qemu-guest-agent" }
        lines.append("package_update: \(packages.isEmpty ? "false" : "true")")
        lines.append("packages: [\(all.map(yaml).joined(separator: ", "))]")
        var commands = ["systemctl enable --now qemu-guest-agent"]
        if password == nil {
            // No password: sign the user in on the VM's console, as Windows does with none.
            lines += [
                "write_files:",
                "  - path: /etc/systemd/system/getty@tty1.service.d/utm-mcp-autologin.conf",
                "    content: |",
                "      [Service]",
                "      ExecStart=",
                "      ExecStart=-/sbin/agetty --autologin \(username) --noclear %I $TERM",
            ]
            commands += ["systemctl daemon-reload", "systemctl restart getty@tty1"]
        }
        lines.append("runcmd:")
        lines += commands.map { "  - \(yaml($0))" }
        return lines.joined(separator: "\n") + "\n"
    }

    func metaData(instanceID: String) -> String {
        "instance-id: \(instanceID)\nlocal-hostname: \(hostname)\n"
    }
}

/// Cloud images utm-mcp knows how to fetch.
public enum CloudRelease: String, CaseIterable, Sendable {
    case ubuntu2404 = "24.04"
    case ubuntu2204 = "22.04"

    var codename: String { self == .ubuntu2404 ? "noble" : "jammy" }
    var folderURL: URL { URL(string: "https://cloud-images.ubuntu.com/\(codename)/current/")! }
    var imageName: String { "\(codename)-server-cloudimg-arm64.img" }
    public var title: String { "Ubuntu \(rawValue) LTS" }
}

extension UTM {
    static let seedName = "utm-mcp-seed"

    /// Where downloaded images are kept: $UTM_MCP_CACHE, or ~/Library/Caches/utm-mcp.
    public static var cacheFolder: String {
        if let custom = ProcessInfo.processInfo.environment["UTM_MCP_CACHE"], !custom.isEmpty {
            return (custom as NSString).expandingTildeInPath
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent("Library/Caches/utm-mcp")
    }

    /// The SHA-256 line for `name` in a SHA256SUMS file ("<hash> *<name>" or "<hash>  <name>").
    static func checksum(for name: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let file = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if file == name, parts[0].count == 64 { return parts[0].lowercased() }
        }
        return nil
    }

    static func sha256(of path: String) throws -> String {
        let out = try tool("/usr/bin/shasum", ["-a", "256", path])
        return String(out.prefix(64)).lowercased()
    }

    /// The release's current cloud image, downloaded into the cache if it isn't there or has been
    /// replaced upstream, and checked against Ubuntu's SHA256SUMS. Returns its path and whether it
    /// was downloaded now.
    public func cloudImage(_ release: CloudRelease) throws -> (path: String, downloaded: Bool) {
        let cache = Self.cacheFolder
        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let image = (cache as NSString).appendingPathComponent(release.imageName)
        let hashFile = image + ".sha256"
        let sums: String
        do {
            sums = try Self.tool("/usr/bin/curl", ["-fsSL", "--max-time", "60", release.folderURL.appendingPathComponent("SHA256SUMS").absoluteString])
        } catch {
            // Offline: a cached image that was checked when it was downloaded will do.
            if FileManager.default.fileExists(atPath: image), FileManager.default.fileExists(atPath: hashFile) { return (image, false) }
            throw ScriptError("Couldn't reach cloud-images.ubuntu.com for \(release.title), and there's no copy in \(cache) yet. (\(error))")
        }
        guard let expected = Self.checksum(for: release.imageName, in: sums) else {
            throw ScriptError("Ubuntu's SHA256SUMS for \(release.title) doesn't list \(release.imageName).")
        }
        if let known = try? String(contentsOfFile: hashFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           known == expected, FileManager.default.fileExists(atPath: image) {
            return (image, false)
        }
        // Its own temporary file, so two downloads at once can't mix.
        let partial = image + ".\(UUID().uuidString.prefix(8)).download"
        do {
            // Give up on a connection that stalls (under 10 KB/s for a minute) rather than hang.
            _ = try Self.tool("/usr/bin/curl", ["-fsSL", "--retry", "3", "--connect-timeout", "30", "--speed-limit", "10240", "--speed-time", "60", "-o", partial, release.folderURL.appendingPathComponent(release.imageName).absoluteString])
        } catch {
            try? FileManager.default.removeItem(atPath: partial)
            throw ScriptError("Couldn't download the \(release.title) cloud image: \(error)")
        }
        let actual = try Self.sha256(of: partial)
        guard actual == expected else {
            try? FileManager.default.removeItem(atPath: partial)
            throw ScriptError("The downloaded \(release.title) image doesn't match Ubuntu's checksum (got \(actual.prefix(16))…, expected \(expected.prefix(16))…), so it was deleted. Try again.")
        }
        if FileManager.default.fileExists(atPath: image) {
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: image), withItemAt: URL(fileURLWithPath: partial))
        } else {
            try FileManager.default.moveItem(atPath: partial, toPath: image)
        }
        try expected.write(toFile: hashFile, atomically: true, encoding: .utf8)
        return (image, true)
    }

    /// Makes the cidata seed ISO in a temporary folder and returns its path.
    static func makeSeedISO(_ setup: CloudSetup) throws -> String {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-seed-\(UUID().uuidString)")
        let staging = work.appendingPathComponent("cidata")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try setup.userData().write(to: staging.appendingPathComponent("user-data"), atomically: true, encoding: .utf8)
        try setup.metaData(instanceID: "utm-mcp-" + UUID().uuidString.lowercased())
            .write(to: staging.appendingPathComponent("meta-data"), atomically: true, encoding: .utf8)
        let iso = work.appendingPathComponent(seedName + ".iso").path
        _ = try tool("/usr/bin/hdiutil", ["makehybrid", "-iso", "-joliet", "-default-volume-name", "cidata", "-o", iso, staging.path])
        return iso
    }

    /// AppleScript record for a cloud-image VM: the image and the seed as VirtIO disks.
    static func cloudConfigurationRecord(name: String, memoryMiB: Int, cpuCores: Int, image: String, seed: String) -> String {
        "{name:\(appleScriptLiteral(name)), architecture:\"aarch64\", memory:\(memoryMiB), cpu cores:\(cpuCores), hypervisor:true, uefi:true, icon:\"linux\", "
            + "drives:{{interface:VirtIO, source:POSIX file \(appleScriptLiteral(image))}, {interface:VirtIO, source:POSIX file \(appleScriptLiteral(seed))}}, "
            + "displays:{{hardware:\"virtio-gpu-gl-pci\", dynamic resolution:true}}, network interfaces:{{hardware:\"virtio-net-pci\", mode:shared}}}"
    }

    /// Creates a VM from a cloud image (copied into the VM, then enlarged to `diskGiB`) with a
    /// cloud-init seed. Doesn't start it.
    public func createCloudVM(name: String, image: String, setup: CloudSetup, memoryMiB: Int, cpuCores: Int,
                              diskGiB: Int, folder: String?) throws -> VirtualMachine {
        guard FileManager.default.fileExists(atPath: image) else { throw ScriptError("No cloud image at \(image).") }
        if let folder { try checkFolder(folder, for: name) }
        if try listVMs().contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw ScriptError("UTM already has a VM called \"\(name)\". Pick another name.")
        }
        let seed = try Self.makeSeedISO(setup)
        defer { try? FileManager.default.removeItem(atPath: (seed as NSString).deletingLastPathComponent) }
        let id = try runner.run("""
            tell application "UTM"
                with timeout of 1800 seconds
                    set vm to make new virtual machine with properties {backend:qemu, configuration:\(Self.cloudConfigurationRecord(name: name, memoryMiB: memoryMiB, cpuCores: cpuCores, image: image, seed: seed))}
                end timeout
                return id of vm
            end tell
            """)
        var vm = try find(id)
        // The image's own size is small (a few GB); grow its disk. cloud-init grows the filesystem.
        _ = try runner.run(tell(vm, """
            set c to configuration of vm
                set newDrives to {}
                set i to 0
                repeat with d in drives of c
                    set i to i + 1
                    if i = 1 then
                        set end of newDrives to {id:(id of d), guest size:\(diskGiB * 1024)}
                    else
                        set end of newDrives to {id:(id of d)}
                    end if
                end repeat
                update configuration vm with {drives:newDrives}
            """))
        if let folder { vm = try move(vm, toFolder: folder) }
        return try find(vm.id)
    }

    /// Waits for cloud-init to finish its first-boot setup (packages and all). Returns its status line.
    public func waitForCloudInit(_ vm: VirtualMachine, timeout: TimeInterval) throws -> String {
        let result = try run("cloud-init status --wait >/dev/null 2>&1; cloud-init status", shell: .sh, timeout: timeout, in: vm)
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the VM still has its cloud-init seed disk.
    func seedDriveID(_ vm: VirtualMachine) throws -> String? {
        let bundle = try bundlePath(of: vm)
        let config = URL(fileURLWithPath: bundle).appendingPathComponent("config.plist")
        guard let data = try? Data(contentsOf: config),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let drives = plist["Drive"] as? [[String: Any]] else { return nil }
        return drives.first { ($0["ImageName"] as? String)?.hasPrefix(Self.seedName) == true }?["Identifier"] as? String
    }

    /// Takes the seed disk out of a stopped VM that has been set up (its guest agent has answered,
    /// so cloud-init has read it): it holds the password, if one was given, and isn't needed again.
    @discardableResult
    public func removeFinishedSeed(_ vm: VirtualMachine) throws -> Bool {
        guard let bundle = try? bundlePath(of: vm) else { return false }
        let done = URL(fileURLWithPath: bundle).appendingPathComponent(Self.setupDoneName)
        guard FileManager.default.fileExists(atPath: done.path), try find(vm.id).status == "stopped",
              let seed = try seedDriveID(vm) else { return false }
        _ = try runner.run(tell(vm, """
            set c to configuration of vm
                set newDrives to {}
                repeat with d in drives of c
                    if (id of d) is not \(appleScriptLiteral(seed)) then set end of newDrives to {id:(id of d)}
                end repeat
                update configuration vm with {drives:newDrives}
            """))
        let data = URL(fileURLWithPath: bundle).appendingPathComponent("Data")
        for file in (try? FileManager.default.contentsOfDirectory(atPath: data.path)) ?? [] where file.hasPrefix(Self.seedName) {
            try? FileManager.default.removeItem(at: data.appendingPathComponent(file))
        }
        try? FileManager.default.removeItem(at: done)
        return true
    }

    /// The Linux guest agent creates files as root with mode 666, readable and writable by every
    /// user. So a new file is made first, empty, with mode 600, and returned true; then written;
    /// then `finishLinuxFile` hands it to its folder's owner (mode 644) unless it's private.
    func prepareLinuxFile(_ path: String, in vm: VirtualMachine) throws -> Bool {
        let result = try run("f=\(Self.shQuote(path)); if [ -e \"$f\" ]; then echo old; else umask 077 && : > \"$f\" && echo new; fi",
                             shell: .sh, timeout: 30, in: vm)
        return result.stdout.contains("new")
    }

    func finishLinuxFile(_ path: String, isNew: Bool, in vm: VirtualMachine) {
        guard isNew else { return }
        _ = try? run("f=\(Self.shQuote(path)); chown \"$(stat -c %u:%g \"$(dirname \"$f\")\")\" \"$f\" && chmod 644 \"$f\"",
                     shell: .sh, timeout: 30, in: vm)
    }

    static func shQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
