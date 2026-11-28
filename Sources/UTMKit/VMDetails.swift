import Foundation

/// Everything worth knowing about one VM before acting on it: what's in it, how it's set up and
/// what state it's in. Read from its config.plist and UTM, plus its guest agent when it's running.
public struct VMDetails: Codable, Sendable {
    public struct Disk: Codable, Sendable {
        public let interface: String
        public let sizeGiB: Double?
        public let file: String?
    }
    public struct Media: Codable, Sendable {
        public let interface: String
        /// The image in the drive, or nil when it's empty.
        public let image: String?
    }

    public let id: String
    public let name: String
    public let status: String
    public let backend: String
    /// windows, linux, macos or unknown: from the guest agent when it answers, else the config.
    public var guestOS: String
    /// Which shell run_command should use by default.
    public var shell: String?
    public let architecture: String?
    public let memoryMiB: Int?
    public let cpuCores: Int?
    public let disks: [Disk]
    public let removableDrives: [Media]
    public let display: String?
    public let network: [String]
    public let bundle: String?
    public let notes: String?
    /// Whether the guest agent answers (run_command and the file tools work).
    public var agent: Bool
    public var ipAddresses: [String]
    public var snapshots: Int?
    /// The open sandbox snapshot's name, if the VM is in one.
    public var sandbox: String?
    /// Where share_folder has its folder mounted on the Mac, if it does.
    public var sharedFolderMount: String?
    public var protected: Bool?
    /// Network mode, isolation, port forwards, clipboard and folder sharing (QEMU).
    public var networkSettings: NetworkSettings?
}

extension UTM {
    /// Details of `vm`. Asks the guest agent (briefly) only when the VM is running.
    public func details(of vm: VirtualMachine) throws -> VMDetails {
        let bundle = try? bundlePath(of: vm)
        var plist: [String: Any] = [:]
        if let bundle, let data = try? Data(contentsOf: URL(fileURLWithPath: bundle).appendingPathComponent("config.plist")),
           let read = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            plist = read
        }
        let system = plist["System"] as? [String: Any] ?? [:]
        let info = plist["Information"] as? [String: Any] ?? [:]
        let qemu = plist["QEMU"] as? [String: Any] ?? [:]
        let data = bundle.map { URL(fileURLWithPath: $0).appendingPathComponent("Data") }

        var disks: [VMDetails.Disk] = []
        // Apple VMs' drives have no ImageType: fixed ones are raw .img files (a removable one is an ISO).
        let apple = vm.backend == "apple"
        for drive in plist["Drive"] as? [[String: Any]] ?? [] where (drive["ImageType"] as? String) == "Disk" || (apple && !(drive["Removable"] as? Bool ?? false)) {
            let file = drive["ImageName"] as? String
            let size = file.flatMap { name in data.flatMap { folder -> Int64? in
                let path = folder.appendingPathComponent(name).path
                return Self.qcow2Size(atPath: path) ?? (apple ? (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? nil : nil)
            } }
            disks.append(.init(interface: drive["Interface"] as? String ?? (apple ? ((drive["Nvme"] as? Bool ?? false) ? "NVMe" : "VirtIO") : "?"), sizeGiB: size.map { (Double($0) / 1_073_741_824 * 10).rounded() / 10 },
                               file: file.flatMap { name in data?.appendingPathComponent(name).path }))
        }
        // What's in the removable drives is kept by UTM, not in the bundle.
        var media: [VMDetails.Media] = []
        if vm.backend == "qemu", let listing = try? runner.run(tell(vm, """
            set c to configuration of vm
                set out to ""
                repeat with d in drives of c
                    if removable of d then
                        set s to ""
                        try
                            set s to POSIX path of (source of d)
                        end try
                        set out to out & (interface of d as text) & tab & s & linefeed
                    end if
                end repeat
                return out
            """)) {
            for line in listing.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                media.append(.init(interface: parts.first ?? "?", image: parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil))
            }
        }
        let icon = (info["Icon"] as? String ?? "").lowercased()
        var guestOS = vm.backend == "apple" ? (icon.contains("linux") ? "linux" : "macos")
            : icon.contains("windows") || (qemu["TPMDevice"] as? Bool ?? false) ? "windows"
            : ["linux", "ubuntu", "debian", "fedora", "arch", "centos"].contains(where: icon.contains) ? "linux" : "unknown"

        var details = VMDetails(
            id: vm.id, name: vm.name, status: vm.status, backend: vm.backend, guestOS: guestOS, shell: nil,
            architecture: system["Architecture"] as? String, memoryMiB: system["MemorySize"] as? Int, cpuCores: system["CPUCount"] as? Int,
            disks: disks, removableDrives: media,
            display: (plist["Display"] as? [[String: Any]])?.first?["Hardware"] as? String,
            network: (plist["Network"] as? [[String: Any]] ?? []).compactMap { $0["Mode"] as? String },
            bundle: bundle, notes: (info["Notes"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            agent: false, ipAddresses: [], snapshots: nil, sandbox: nil, sharedFolderMount: nil, protected: nil)
        if let all = try? snapshots(of: vm) {
            details.snapshots = all.count
            details.sandbox = all.last { $0.name.hasPrefix(Sandbox.prefix) }?.name
        }
        details.sharedFolderMount = Self.mountPoint(of: Self.shareName(for: vm))
        if vm.status == "started", let ips = try? ipAddresses(of: vm, timeout: 5) {
            details.agent = true
            details.ipAddresses = ips
            // The agent knows for sure: Windows has win.ini where Linux has nothing of the kind.
            if let windows = try? guestIsWindows(shell: .none, command: "probe", in: vm) {
                guestOS = windows ? "windows" : (guestOS == "macos" ? "macos" : "linux")
                details.guestOS = guestOS
            }
        }
        details.shell = guestOS == "windows" ? "powershell" : guestOS == "linux" || guestOS == "macos" ? "sh" : nil
        return details
    }
}
