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
    /// Which family the image is: it decides the admin group and whether package lists need
    /// fetching first (Ubuntu's images come with them; Debian's don't).
    public var distro: CloudDistro

    public init(username: String = "dev", password: String? = nil, sshKeys: [String] = [], hostname: String, packages: [String] = [],
                distro: CloudDistro = .ubuntu) {
        self.username = username
        self.password = password
        self.sshKeys = sshKeys
        self.hostname = hostname
        self.packages = packages
        self.distro = distro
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
            "    groups: [\(distro == .fedora ? "wheel" : "sudo"), adm]",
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
        lines.append("package_update: \(packages.isEmpty && distro == .ubuntu ? "false" : "true")")
        lines.append("packages: [\(all.map(yaml).joined(separator: ", "))]")
        var commands: [String] = []
        if distro == .fedora {
            // SELinux confines Fedora's guest agent (virt_qemu_ga_t), and every command it runs with
            // it: they can't read most of the system (seen live: "Permission denied" on
            // /usr/bin/cloud-init). Labelled as an ordinary program, systemd runs it unconfined
            // (unconfined_service_t, SELinux still enforcing), as root commands are on Ubuntu and
            // Debian. A SELinuxContext= override can't do it (systemd fails with 203/EXEC), and
            // the image has no semanage, so the label is put back each time the agent starts, in
            // case an update of the package resets it. RHEL-style allow-lists are undone too.
            commands += [
                "mkdir -p /etc/systemd/system/qemu-guest-agent.service.d",
                "printf '[Service]\\nExecStartPre=+/usr/bin/chcon -t bin_t /usr/bin/qemu-ga\\n' > /etc/systemd/system/qemu-guest-agent.service.d/utm-mcp.conf",
                "if [ -f /etc/sysconfig/qemu-ga ]; then sed -i -E 's/^(FILTER_RPC_ARGS|BLACKLIST_RPC)=/#&/' /etc/sysconfig/qemu-ga; fi",
                "chcon -t bin_t /usr/bin/qemu-ga",
                "systemctl daemon-reload",
                "systemctl restart qemu-guest-agent",
            ]
        }
        commands.append("systemctl enable --now qemu-guest-agent")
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

/// Distributions whose cloud images utm-mcp fetches itself.
public enum CloudDistro: String, CaseIterable, Sendable {
    case ubuntu, debian, fedora
    public var title: String { rawValue.capitalized }
    /// Releases it knows, newest first (Fedora's newest is looked up).
    public var releases: [String] {
        switch self {
        case .ubuntu: ["24.04", "22.04"]
        case .debian: ["13", "12"]
        case .fedora: []
        }
    }
}

/// Where one release's Arm64 cloud image and its checksums are.
public struct CloudImageSource: Sendable, Equatable {
    public let distro: CloudDistro
    public let release: String
    public let title: String
    public let imageName: String
    public let imageURL: String
    public let sumsURL: String
    /// 256 or 512.
    public let shaBits: Int
}

extension UTM {
    static let debianCodenames = ["13": "trixie", "12": "bookworm"]

    /// The image to fetch for `distro` (and `release`, defaulting to the newest).
    public func cloudSource(_ distro: CloudDistro, release: String?) throws -> CloudImageSource {
        let wanted = release.flatMap { $0.isEmpty ? nil : $0 }
        switch distro {
        case .ubuntu:
            let r = wanted ?? "24.04"
            guard let codename = ["24.04": "noble", "22.04": "jammy"][r] else {
                throw ScriptError("Unknown Ubuntu release \"\(r)\". Use \(distro.releases.joined(separator: " or ")).")
            }
            let folder = "https://cloud-images.ubuntu.com/\(codename)/current/"
            let name = "\(codename)-server-cloudimg-arm64.img"
            return .init(distro: distro, release: r, title: "Ubuntu \(r) LTS", imageName: name, imageURL: folder + name, sumsURL: folder + "SHA256SUMS", shaBits: 256)
        case .debian:
            let r = wanted ?? "13"
            guard let codename = Self.debianCodenames[r] else {
                throw ScriptError("Unknown Debian release \"\(r)\". Use \(distro.releases.joined(separator: " or ")).")
            }
            let folder = "https://cloud.debian.org/images/cloud/\(codename)/latest/"
            let name = "debian-\(r)-genericcloud-arm64.qcow2"
            return .init(distro: distro, release: r, title: "Debian \(r) (\(codename))", imageName: name, imageURL: folder + name, sumsURL: folder + "SHA512SUMS", shaBits: 512)
        case .fedora:
            // Fedora's file names carry a compose number, so the release's folder is read for them.
            var candidates: [Int]
            if let wanted {
                guard let n = Int(wanted), (38...99).contains(n) else { throw ScriptError("Fedora release should be a number like 45.") }
                candidates = [n]
            } else {
                let year = Calendar(identifier: .gregorian).component(.year, from: Date())
                let guess = 43 + 2 * (year - 2025) + 2
                candidates = Array(stride(from: guess, through: guess - 6, by: -1))
            }
            for n in candidates {
                let folder = "https://download.fedoraproject.org/pub/fedora/linux/releases/\(n)/Cloud/aarch64/images/"
                guard let listing = try? Self.tool("/usr/bin/curl", ["-fsSL", "--max-time", "60", folder]),
                      let range = listing.range(of: #"Fedora-Cloud-\d+-[\d.]+-aarch64-CHECKSUM"#, options: .regularExpression) else { continue }
                let sums = folder + listing[range]
                guard let text = try? Self.tool("/usr/bin/curl", ["-fsSL", "--max-time", "60", sums]),
                      let nameRange = text.range(of: #"Fedora-Cloud-Base-Generic-[\w.-]+\.aarch64\.qcow2"#, options: .regularExpression) else { continue }
                let name = String(text[nameRange])
                return .init(distro: distro, release: String(n), title: "Fedora \(n) Cloud", imageName: name, imageURL: folder + name, sumsURL: sums, shaBits: 256)
            }
            // Offline: the newest Fedora image already checked into the cache.
            let cached = ((try? FileManager.default.contentsOfDirectory(atPath: Self.cacheFolder)) ?? [])
                .filter { $0.hasPrefix("Fedora-Cloud-Base-Generic-") && $0.hasSuffix(".qcow2") && (wanted == nil || $0.contains("-\(wanted!)-")) }
                .filter { FileManager.default.fileExists(atPath: (Self.cacheFolder as NSString).appendingPathComponent($0 + ".sha256")) }
                .sorted(using: KeyPathComparator(\.self, comparator: .localizedStandard)).last
            if let cached {
                return .init(distro: distro, release: wanted ?? "", title: "Fedora Cloud (cached \(cached))", imageName: cached, imageURL: "", sumsURL: "", shaBits: 256)
            }
            throw ScriptError("Couldn't find Fedora's \(wanted.map { "release \($0)" } ?? "newest") Arm64 cloud image at download.fedoraproject.org, and there's none in \(Self.cacheFolder).")
        }
    }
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

    /// The hash for `name` in a checksum file: GNU lines ("<hash> *<name>" or "<hash>  <name>")
    /// or BSD ones ("SHA256 (<name>) = <hash>", as Fedora's). SHA-256 or SHA-512.
    static func checksum(for name: String, in sums: String) -> String? {
        func isHash(_ s: Substring) -> Bool { (s.count == 64 || s.count == 128) && s.allSatisfy(\.isHexDigit) }
        for line in sums.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("SHA"), let open = line.firstIndex(of: "("), let close = line.lastIndex(of: ")"), open < close,
               line[line.index(after: open)..<close] == name, let equals = line.lastIndex(of: "=") {
                let hash = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                if isHash(Substring(hash)) { return hash.lowercased() }
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let file = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if file == name, isHash(parts[0]) { return parts[0].lowercased() }
        }
        return nil
    }

    static func sha(_ bits: Int, of path: String) throws -> String {
        let out = try tool("/usr/bin/shasum", ["-a", String(bits), path])
        return String(out.prefix(bits / 4)).lowercased()
    }

    /// The release's current cloud image, downloaded into the cache if it isn't there or has been
    /// replaced upstream, and checked against the distribution's published checksums. Returns its
    /// path and whether it was downloaded now.
    public func cloudImage(_ source: CloudImageSource) throws -> (path: String, downloaded: Bool) {
        let cache = Self.cacheFolder
        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let image = (cache as NSString).appendingPathComponent(source.imageName)
        let hashFile = image + ".sha256"  // holds whichever hash the distribution publishes
        let host = URL(string: source.sumsURL)?.host ?? "the internet"
        let sums: String
        do {
            guard !source.sumsURL.isEmpty else { throw ScriptError("offline") }
            sums = try Self.tool("/usr/bin/curl", ["-fsSL", "--max-time", "60", source.sumsURL])
        } catch {
            // Offline: a cached image that was checked when it was downloaded will do.
            if FileManager.default.fileExists(atPath: image), FileManager.default.fileExists(atPath: hashFile) { return (image, false) }
            throw ScriptError("Couldn't reach \(host) for \(source.title), and there's no copy in \(cache) yet. (\(error))")
        }
        guard let expected = Self.checksum(for: source.imageName, in: sums) else {
            throw ScriptError("\(source.distro.title)'s checksums for \(source.title) don't list \(source.imageName).")
        }
        if let known = try? String(contentsOfFile: hashFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           known == expected, FileManager.default.fileExists(atPath: image) {
            return (image, false)
        }
        // Its own temporary file, so two downloads at once can't mix.
        let partial = image + ".\(UUID().uuidString.prefix(8)).download"
        do {
            // Give up on a connection that stalls (under 10 KB/s for a minute) rather than hang.
            _ = try Self.tool("/usr/bin/curl", ["-fsSL", "--retry", "3", "--connect-timeout", "30", "--speed-limit", "10240", "--speed-time", "60", "-o", partial, source.imageURL])
        } catch {
            try? FileManager.default.removeItem(atPath: partial)
            throw ScriptError("Couldn't download the \(source.title) cloud image: \(error)")
        }
        let actual = try Self.sha(expected.count * 4, of: partial)
        guard actual == expected else {
            try? FileManager.default.removeItem(atPath: partial)
            throw ScriptError("The downloaded \(source.title) image doesn't match \(source.distro.title)'s checksum (got \(actual.prefix(16))…, expected \(expected.prefix(16))…), so it was deleted. Try again.")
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
        try Self.checkName(name)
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
    ///
    /// Keeps trying while it can't ask: on Fedora the agent is confined by SELinux until setup
    /// frees it (cloud-init can't be run), and it restarts then (the call fails).
    public func waitForCloudInit(_ vm: VirtualMachine, timeout: TimeInterval) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return "" }
            if let result = try? run("cloud-init status --wait >/dev/null 2>&1; cloud-init status", shell: .sh, timeout: left, in: vm),
               result.stdout.contains("status:") {
                return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try CallContext.pause(min(5, max(0, deadline.timeIntervalSinceNow)))
        }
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
        _ = try? run("f=\(Self.shQuote(path)); o=$(stat -c %u:%g \"$(dirname \"$f\")\" 2>/dev/null || stat -f %u:%g \"$(dirname \"$f\")\"); chown \"$o\" \"$f\" && chmod 644 \"$f\"",
                     shell: .sh, timeout: 30, in: vm)
    }

    static func shQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
