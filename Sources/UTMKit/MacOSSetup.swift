import Foundation

/// A macOS restore image (IPSW) that virtual Macs can install.
public struct MacOSImage: Equatable, Sendable {
    public let version: String
    public let build: String
    public let url: String
    /// From Apple's catalog, when it lists one for this file.
    public let sha1: String?

    public var fileName: String { URL(string: url)?.lastPathComponent ?? "macOS-\(build).ipsw" }
}

/// What create_vm os macos sets up in the guest, through UTM's unattended macOS setup.
public struct MacOSSetup: Codable, Sendable {
    public var username: String
    public var fullName: String
    public var password: String
    public var automaticLogin: Bool

    public init(username: String, fullName: String? = nil, password: String, automaticLogin: Bool = true) {
        self.username = username
        self.fullName = fullName ?? username
        self.password = password
        self.automaticLogin = automaticLogin
    }

    /// A short name macOS accepts: lowercase letters, digits, _ . -, starting with a letter.
    public static func checkUsername(_ name: String) throws {
        let ok = name.range(of: #"^[a-z_][a-z0-9_.-]{0,30}$"#, options: .regularExpression) != nil
        guard ok, !["root", "admin", "daemon", "nobody"].contains(name) else {
            throw ScriptError("\"\(name)\" can't be a macOS account name: use lowercase letters, digits, _ . or -, starting with a letter (not root, admin, daemon or nobody).")
        }
    }

    /// A random password (letters and digits, no look-alikes), for when none is given.
    public static func randomPassword(length: Int = 14) -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<length).map { _ in alphabet.randomElement()! })
    }
}

extension UTM {
    static let macOSCatalogURL = "https://mesu.apple.com/assets/macos/com_apple_macOSIPSW/com_apple_macOSIPSW.xml"

    /// The macOS images Apple lists for virtual Macs (VirtualMac2,1), newest first.
    static func macOSImages(inCatalog data: Data) throws -> [MacOSImage] {
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let byVersion = plist["MobileDeviceSoftwareVersionsByVersion"] as? [String: Any] else {
            throw ScriptError("Apple's macOS image catalog isn't in the expected form.")
        }
        // SHA-1s are listed against real Macs' entries for the same file, so collect them by URL.
        var sha1ByURL: [String: String] = [:]
        var virtual: [String: [String: Any]] = [:]
        func walk(_ value: Any, virtualMac: Bool) {
            if let dict = value as? [String: Any] {
                if let url = dict["FirmwareURL"] as? String {
                    if let sha = dict["FirmwareSHA1"] as? String, !sha.isEmpty { sha1ByURL[url] = sha.lowercased() }
                    if virtualMac { virtual[url] = dict }
                }
                for (key, child) in dict { walk(child, virtualMac: virtualMac || key.hasPrefix("VirtualMac")) }
            } else if let array = value as? [Any] {
                for child in array { walk(child, virtualMac: virtualMac) }
            }
        }
        walk(byVersion, virtualMac: false)
        let images = virtual.map { url, dict in
            MacOSImage(version: dict["ProductVersion"] as? String ?? "?", build: dict["BuildVersion"] as? String ?? "?", url: url, sha1: sha1ByURL[url])
        }
        return images.filter { $0.url.hasSuffix(".ipsw") }.sorted { a, b in
            a.version == b.version ? a.build > b.build : isAtLeast(a.version, b.version)
        }
    }

    /// The newest macOS image for virtual Macs, or the newest of `version` (e.g. "27" or "26.4").
    public func latestMacOSImage(version: String? = nil) throws -> MacOSImage {
        let text = try Self.tool("/usr/bin/curl", ["-fsSL", "--max-time", "60", Self.macOSCatalogURL])
        let images = try Self.macOSImages(inCatalog: Data(text.utf8))
        let wanted = version.flatMap { $0.isEmpty ? nil : $0 }
        let matching = images.filter { image in wanted.map { image.version == $0 || image.version.hasPrefix($0 + ".") } ?? true }
        guard let image = matching.first else {
            throw ScriptError("Apple's catalog has no macOS \(wanted ?? "") image for virtual Macs. It lists: \(Set(images.map(\.version)).sorted().joined(separator: ", ")).")
        }
        return image
    }

    /// Folder for macOS images in the cache.
    static var macOSCacheFolder: String { (cacheFolder as NSString).appendingPathComponent("macos") }

    /// The image, downloaded into the cache if it isn't there, and checked against Apple's SHA-1.
    public func macOSImageFile(_ image: MacOSImage) throws -> (path: String, downloaded: Bool) {
        let folder = Self.macOSCacheFolder
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = (folder as NSString).appendingPathComponent(image.fileName)
        if FileManager.default.fileExists(atPath: path) { return (path, false) }
        let partial = path + ".part"
        do {
            // -C - picks up a partial download (25 GB is a lot to start again).
            _ = try Self.tool("/usr/bin/curl", ["-fsSL", "-C", "-", "--retry", "5", "--connect-timeout", "30", "--speed-limit", "10240", "--speed-time", "60", "-o", partial, image.url])
        } catch {
            throw ScriptError("Couldn't download macOS \(image.version) (\(image.build)): \(error). The part downloaded so far is kept in \(partial), so trying again carries on from there.")
        }
        if let expected = image.sha1 {
            let actual = try Self.sha(1, of: partial)
            guard actual == expected else {
                try? FileManager.default.removeItem(atPath: partial)
                throw ScriptError("The downloaded macOS image doesn't match Apple's SHA-1 (got \(actual.prefix(12))…, expected \(expected.prefix(12))…), so it was deleted. Try again.")
            }
        }
        try FileManager.default.moveItem(atPath: partial, toPath: path)
        return (path, true)
    }

    /// AppleScript record for a new macOS VM.
    static func macConfigurationRecord(name: String, memoryMiB: Int, cpuCores: Int, diskGiB: Int, ipsw: String) -> String {
        "{name:\(appleScriptLiteral(name)), os:macOS, memory:\(memoryMiB), cpu cores:\(cpuCores), drives:{{guest size:\(diskGiB * 1024)}}, "
            + "network interfaces:{{mode:shared}}, displays:{{dynamic resolution:true}}, macRecoveryIpsw:(POSIX file \(appleScriptLiteral(ipsw)))}"
    }

    /// Creates a macOS VM and installs macOS on it from `ipsw`. UTM only uses an image given when
    /// the VM is made, in its own storage, so the VM is moved to `folder` after installing.
    /// `progress` gets the fraction done now and then. Doesn't start it.
    public func createMacVM(name: String, ipsw: String, memoryMiB: Int, cpuCores: Int, diskGiB: Int, folder: String?,
                            timeout: TimeInterval = 3600, progress: (Double) -> Void = { _ in }) throws -> VirtualMachine {
        try Self.checkName(name)
        guard FileManager.default.fileExists(atPath: ipsw) else { throw ScriptError("No macOS image at \(ipsw).") }
        if let folder { try checkFolder(folder, for: name) }
        if try listVMs().contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw ScriptError("UTM already has a VM called \"\(name)\". Pick another name.")
        }
        // The install fills the disk in UTM's storage first: about 20 GB.
        let storage = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Containers/com.utmapp.UTM/Data/Documents")
        if let free = Volumes.freeSpace(at: FileManager.default.fileExists(atPath: storage) ? storage : NSHomeDirectory()), free < 30_000_000_000 {
            throw ScriptError("macOS installs in UTM's own storage on the Mac's internal drive first (about 20 GB, moved to the folder afterwards), and it has only \(Volumes.gigabytes(free)) free. Free up some space first.")
        }
        let id = try runner.run("""
            tell application "UTM"
                set vm to make new virtual machine with properties {backend:apple, configuration:\(Self.macConfigurationRecord(name: name, memoryMiB: memoryMiB, cpuCores: cpuCores, diskGiB: diskGiB, ipsw: ipsw))}
                return id of vm
            end tell
            """)
        var vm = try find(id)
        // UTM copies the image into its own cache on the internal drive (24 GB) and leaves it:
        // the copy utm-mcp keeps is the one used next time, so UTM's goes once it's installed.
        defer {
            let cached = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Containers/com.utmapp.UTM/Data/Library/Caches/" + (ipsw as NSString).lastPathComponent)
            if cached != ipsw { try? FileManager.default.removeItem(atPath: cached) }
        }
        do {
            try installMacOS(vm, timeout: timeout, progress: progress)
            if let folder { vm = try move(vm, toFolder: folder) }
        } catch {
            // A half-installed VM is no use to anyone.
            CallContext.ignoringCancel { _ = try? runner.run(tell(vm, "delete vm")) }
            throw error
        }
        return try find(vm.id)
    }

    /// Runs UTM's macOS install on a stopped Apple VM and waits for it to finish.
    func installMacOS(_ vm: VirtualMachine, timeout: TimeInterval, progress: (Double) -> Void) throws {
        _ = try runner.run(tell(vm, "install vm"))
        let deadline = Date().addingTimeInterval(timeout)
        var last = -1.0
        while true {
            try CallContext.pause(5)
            let output = try runner.run(tell(vm, """
                set p to query install vm
                    return ((installing of p) as text) & tab & ((progress of p) as text)
                """))
            let parts = output.split(separator: "\t").map(String.init)
            let installing = parts.first == "true"
            let fraction = parts.count > 1 ? Double(parts[1].replacingOccurrences(of: ",", with: ".")) ?? 0 : 0
            if fraction - last >= 0.05 { progress(fraction); last = fraction }
            if !installing { return }
            if Date() > deadline {
                throw ScriptError("Installing macOS in \(vm.name) took over \(Int(timeout / 60)) minutes (\(Int(fraction * 100))% done).")
            }
        }
    }

    /// macOS allows two macOS VMs running at once (Virtualization's limit).
    public static let runningMacLimit = 2

    /// The macOS VMs running (or on their way) now.
    public func runningMacVMs() throws -> [VirtualMachine] {
        try listVMs().filter { $0.backend == "apple" && ["started", "starting", "resuming", "pausing", "paused", "stopping"].contains($0.status) }
    }

    /// Throws when another macOS VM can't be started because two are running.
    public func checkMacVMSlot(for name: String) throws {
        let running = try runningMacVMs()
        if running.count >= Self.runningMacLimit {
            throw ScriptError("macOS runs at most \(Self.runningMacLimit) macOS VMs at once, and \(running.map(\.name).joined(separator: " and ")) \(running.count == 1 ? "is" : "are") running. Stop one with stop_vm, then start \(name).")
        }
    }

    static let pendingSetupName = "utm-mcp-macos-setup.json"

    /// The unattended setup create_vm couldn't finish (kept in the bundle until it has run).
    public func pendingMacSetup(of vm: VirtualMachine) -> MacOSSetup? {
        guard let bundle = try? bundlePath(of: vm),
              let data = FileManager.default.contents(atPath: (bundle as NSString).appendingPathComponent(Self.pendingSetupName)) else { return nil }
        return try? JSONDecoder().decode(MacOSSetup.self, from: data)
    }

    func savePendingMacSetup(_ setup: MacOSSetup?, of vm: VirtualMachine) throws {
        let path = (try bundlePath(of: vm) as NSString).appendingPathComponent(Self.pendingSetupName)
        guard let setup else { try? FileManager.default.removeItem(atPath: path); return }
        let data = try JSONEncoder().encode(setup)
        FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// Starts a freshly installed macOS VM with UTM's unattended setup: the account, automatic
    /// login and Remote Login, so it comes up at the desktop with SSH on (macOS 27 or later, on a
    /// macOS 27 Mac). Then sets up utm-mcp's SSH access and waits until it works.
    public func startMacSetup(_ vm: VirtualMachine, setup: MacOSSetup, timeout: TimeInterval) throws {
        try MacOSSetup.checkUsername(setup.username)
        // Saved first, so a start that fails (or a wait that runs out) can be picked up again
        // by start_vm, and the account is known.
        try saveSSHAccess(SSHAccess(username: setup.username, password: setup.password), of: vm)
        try savePendingMacSetup(setup, of: vm)
        try checkMacVMSlot(for: vm.name)
        let record = "{full name:\(appleScriptLiteral(setup.fullName)), username:\(appleScriptLiteral(setup.username)), password:\(appleScriptLiteral(setup.password)), automatic login:\(setup.automaticLogin), remote login:true}"
        _ = try runner.run(tell(vm, "start vm provisioning \(record)"))
        // Setup runs on this first start whatever happens next, so it isn't pending any more.
        try savePendingMacSetup(nil, of: vm)
        let deadline = Date().addingTimeInterval(timeout)
        var lastProblem = "it hasn't asked for an address on the network yet"
        while Date() < deadline {
            try CallContext.pause(10)
            do {
                let current = try find(vm.id)
                guard current.status == "started" else { throw ScriptError("\(vm.name) stopped during setup (status \(current.status)).") }
                _ = try sshHost(of: current)
                try setUpSSH(current, username: setup.username, password: setup.password)
                return
            } catch let error as ScriptError where !error.message.contains("stopped during setup") {
                lastProblem = error.message
            }
        }
        throw ScriptError("\(vm.name) is running, but utm-mcp couldn't set up SSH access within \(Int(timeout / 60)) minutes: \(lastProblem). Look with screenshot; install_guest_tools with the username and password tries again.")
    }
}
