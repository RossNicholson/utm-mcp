import Foundation
import Virtualization

/// What kind of guest create_vm sets a VM up for.
public enum GuestOS: String, CaseIterable, Sendable {
    /// Windows 11 on Arm, set up like UTM's own Windows wizard: TPM 2.0, UEFI, NVMe disk,
    /// local-time clock, a 3D-capable display and a drive for UTM's guest tools.
    case windows11
    /// A Linux installer ISO: VirtIO disk and display.
    case linux
    /// Anything else: a plain disk and the ISO.
    case other
}

public struct NewVM: Sendable {
    public var name: String
    public var os: GuestOS
    public var iso: String?
    public var memoryMiB: Int
    public var cpuCores: Int
    public var diskGiB: Int
    public var architecture: String
    /// Folder to keep the VM in. nil keeps it in UTM's own storage.
    public var folder: String?
    /// Windows 11 with an ISO: install hands-off with these settings. nil: install by hand.
    public var windowsSetup: WindowsSetup?

    public init(name: String, os: GuestOS, iso: String?, memoryMiB: Int, cpuCores: Int, diskGiB: Int,
                architecture: String = "aarch64", folder: String? = nil, windowsSetup: WindowsSetup? = nil) {
        self.windowsSetup = windowsSetup
        self.name = name
        self.os = os
        self.iso = iso
        self.memoryMiB = memoryMiB
        self.cpuCores = cpuCores
        self.diskGiB = diskGiB
        self.architecture = architecture
        self.folder = folder
    }
}

extension UTM {
    /// AppleScript record for a new QEMU VM's configuration. Removable drives start empty;
    /// the ISO is inserted afterwards (UTM keeps removable media in its registry, not the bundle).
    static func configurationRecord(for spec: NewVM) -> String {
        let native = spec.architecture == "aarch64"
        var fields = [
            "name:\(appleScriptLiteral(spec.name))",
            "architecture:\(appleScriptLiteral(spec.architecture))",
            "memory:\(spec.memoryMiB)",
            "cpu cores:\(spec.cpuCores)",
            "hypervisor:\(native)",
            "uefi:true",
        ]
        let disk = spec.diskGiB * 1024
        switch spec.os {
        case .windows11:
            fields += [
                "icon:\"windows\"", "tpm:true", "rtc local time:true",
                "drives:{{removable:true, interface:USB}, {guest size:\(disk), interface:NVMe}, {removable:true, interface:USB}}",
                "displays:{{hardware:\"virtio-ramfb-gl\", dynamic resolution:true}}",
                "sound devices:{{hardware:\"intel-hda\"}}",
                "network interfaces:{{hardware:\"virtio-net-pci\", mode:shared}}",
            ]
        case .linux:
            fields += [
                "icon:\"linux\"",
                "drives:{{removable:true, interface:USB}, {guest size:\(disk), interface:VirtIO}}",
                "displays:{{hardware:\"virtio-gpu-gl-pci\", dynamic resolution:true}}",
                "network interfaces:{{mode:shared}}",
            ]
        case .other:
            fields += [
                "drives:{{removable:true, interface:USB}, {guest size:\(disk)}}",
                "displays:{{hardware:\"virtio-ramfb\"}}",
                "network interfaces:{{mode:shared}}",
            ]
        }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    /// Creates a VM, optionally moves it to a folder, inserts the ISO and, for Windows, UTM's guest tools.
    public func createVM(_ spec: NewVM) throws -> VirtualMachine {
        try Self.checkName(spec.name)
        if let iso = spec.iso, !FileManager.default.fileExists(atPath: iso) {
            throw ScriptError("No ISO at \(iso).")
        }
        if let folder = spec.folder {
            try checkFolder(folder, for: spec.name)
        }
        if try listVMs().contains(where: { $0.name.caseInsensitiveCompare(spec.name) == .orderedSame }) {
            throw ScriptError("UTM already has a VM called \"\(spec.name)\". Pick another name.")
        }
        let id = try runner.run("""
            tell application "UTM"
                set vm to make new virtual machine with properties {backend:qemu, configuration:\(Self.configurationRecord(for: spec))}
                return id of vm
            end tell
            """)
        var vm = try find(id)
        if let folder = spec.folder {
            vm = try move(vm, toFolder: folder)
        }
        if let iso = spec.iso {
            try setISO(iso, of: vm)
        }
        if spec.os == .windows11 {
            if let setup = spec.windowsSetup, spec.iso != nil {
                _ = try attachWindowsSetup(setup, to: vm, installer: spec.iso)
            } else {
                try installGuestTools(vm)
            }
        }
        return try find(vm.id)
    }

    func checkFolder(_ folder: String, for name: String) throws {
        try Self.checkName(name)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ScriptError("The folder \(folder) doesn't exist. Is the drive connected?")
        }
        let bundle = (folder as NSString).appendingPathComponent(name + ".utm")
        if FileManager.default.fileExists(atPath: bundle) {
            throw ScriptError("\(bundle) already exists.")
        }
    }

    /// Moves a VM's bundle into `folder` and re-registers it there, as UTM's own Move does.
    /// Removable media (ISOs) are kept in UTM's registry, not the bundle, and need inserting again.
    public func move(_ vm: VirtualMachine, toFolder folder: String) throws -> VirtualMachine {
        guard vm.status == "stopped" else {
            throw ScriptError("\(vm.name) has to be stopped to move it.")
        }
        let bundleName = Self.safeFileName(vm.name)
        try checkFolder(folder, for: bundleName)
        let bundle = (folder as NSString).appendingPathComponent(bundleName + ".utm")
        _ = try runner.run(tell(vm, """
            with timeout of 3600 seconds
                    export vm to POSIX file \(appleScriptLiteral(bundle))
                end timeout
            """))
        guard FileManager.default.fileExists(atPath: (bundle as NSString).appendingPathComponent("config.plist")) else {
            throw ScriptError("UTM didn't export \(vm.name) to \(bundle), so it was left where it was.")
        }
        _ = try runner.run(tell(vm, "delete vm"))
        try register(bundle: bundle)
        return try waitForVM(id: vm.id, at: bundle)
    }

    /// Opens a .utm bundle in UTM, which adds it to the list where it is (no copy).
    func register(bundle: String) throws {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-a", "UTM", bundle]
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0 else {
            throw ScriptError("Couldn't open \(bundle) in UTM. Open it yourself (double-click it in Finder) to add it back to UTM's list.")
        }
    }

    func waitForVM(id: String, at bundle: String) throws -> VirtualMachine {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let vm = try listVMs().first(where: { $0.id == id }) { return vm }
            try CallContext.pause(0.5)
        }
        throw ScriptError("UTM didn't list the VM at \(bundle) within 30 seconds. Open it yourself (double-click it in Finder).")
    }

    /// Puts an ISO in the VM's first removable drive (or the given one), replacing what's there.
    public func setISO(_ iso: String, of vm: VirtualMachine, drive: Int = 1) throws {
        guard FileManager.default.fileExists(atPath: iso) else {
            throw ScriptError("No ISO at \(iso).")
        }
        // Every drive has to be listed by id, or update configuration removes it.
        let output = try runner.run(tell(vm, """
            set c to configuration of vm
                set newDrives to {}
                set n to 0
                set done to false
                repeat with d in drives of c
                    if removable of d then set n to n + 1
                    if (removable of d) and n = \(drive) and not done then
                        set end of newDrives to {id:(id of d), source:(POSIX file \(appleScriptLiteral(iso)))}
                        set done to true
                    else
                        set end of newDrives to {id:(id of d)}
                    end if
                end repeat
                if not done then return "no drive"
                update configuration vm with {drives:newDrives}
                return "ok"
            """))
        if output == "no drive" {
            throw ScriptError("\(vm.name) has no removable drive number \(drive) (CD/DVD or USB) to put an ISO in.")
        }
    }

    /// Mounts UTM's Windows guest tools in an empty removable drive, downloading them first if needed.
    public func installGuestTools(_ vm: VirtualMachine) throws {
        _ = try runner.run(tell(vm, """
            with timeout of 1800 seconds
                    install guest tools vm
                end timeout
            """))
    }

    /// Changes basic settings of a stopped VM. nil leaves a setting as it is.
    public func configure(_ vm: VirtualMachine, name: String? = nil, memoryMiB: Int? = nil, cpuCores: Int? = nil,
                          notes: String? = nil) throws {
        var fields: [String] = []
        if let name {
            try Self.checkName(name)
            fields.append("name:\(appleScriptLiteral(name))")
        }
        if let memoryMiB { fields.append("memory:\(memoryMiB)") }
        if let cpuCores { fields.append("cpu cores:\(cpuCores)") }
        if let notes { fields.append("notes:\(appleScriptLiteral(notes))") }
        guard !fields.isEmpty else { throw ScriptError("Nothing to change.") }
        _ = try runner.run(tell(vm, "update configuration vm with {\(fields.joined(separator: ", "))}"))
    }

    /// Grows the VM's main disk (its first non-removable drive). Disks can't shrink.
    /// The size the guest sees of a qcow2 disk image, from its header (bytes 24-31), or nil.
    static func qcow2Size(atPath path: String) -> Int64? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 32), header.count == 32,
              header.prefix(4) == Data([0x51, 0x46, 0x49, 0xFB]) else { return nil }
        return header[24..<32].reduce(Int64(0)) { $0 << 8 | Int64($1) }
    }

    /// The first fixed disk's size in bytes, read from its image file.
    func diskSize(of vm: VirtualMachine) -> Int64? {
        guard let bundle = try? bundlePath(of: vm),
              let data = try? Data(contentsOf: URL(fileURLWithPath: bundle).appendingPathComponent("config.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let drives = plist["Drive"] as? [[String: Any]],
              let disk = drives.first(where: { ($0["ImageType"] as? String) == "Disk" && ($0["ImageName"] as? String) != nil }),
              let name = disk["ImageName"] as? String else { return nil }
        return Self.qcow2Size(atPath: URL(fileURLWithPath: bundle).appendingPathComponent("Data").appendingPathComponent(name).path)
    }

    public func growDisk(_ vm: VirtualMachine, toGiB size: Int) throws {
        if let current = diskSize(of: vm), Int64(size) * 1_073_741_824 <= current {
            throw ScriptError("\(vm.name)'s disk is already \(current / 1_073_741_824) GiB, and disks can only grow. Give a disk_gb larger than that.")
        }
        let output = try runner.run(tell(vm, """
            set c to configuration of vm
                set newDrives to {}
                set done to false
                repeat with d in drives of c
                    if (not (removable of d)) and (not done) then
                        set end of newDrives to {id:(id of d), guest size:\(size * 1024)}
                        set done to true
                    else
                        set end of newDrives to {id:(id of d)}
                    end if
                end repeat
                if not done then return "no disk"
                with timeout of 600 seconds
                    update configuration vm with {drives:newDrives}
                end timeout
                return "ok"
            """))
        if output == "no disk" { throw ScriptError("\(vm.name) has no fixed disk to grow.") }

    }

    /// Copies a stopped VM under a new name (new UUID and MAC address). By default the copy goes next to the original, so on
    /// APFS it's an instant clone that shares unchanged data with it (see CloneResult).
    public func clone(_ vm: VirtualMachine, as name: String, toFolder folder: String? = nil) throws -> CloneResult {
        guard vm.status == "stopped" else { throw ScriptError("\(vm.name) has to be stopped to clone it.") }
        try Self.checkName(name)
        if try listVMs().contains(where: { $0.id != vm.id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) || vm.name.caseInsensitiveCompare(name) == .orderedSame {
            throw ScriptError("UTM already has a VM called \"\(name)\". Pick another name.")
        }
        let source = try bundlePath(of: vm)
        let folder = folder ?? ((source as NSString).deletingLastPathComponent as String)
        try checkFolder(folder, for: name)
        let size = Volumes.allocatedSize(of: source)
        let copyOnWrite = Volumes.sameAPFSVolume(source, folder)
        if !copyOnWrite, let free = Volumes.freeSpace(at: folder), free < size + 2_000_000_000 {
            throw ScriptError("\(folder) is on a different drive from \(vm.name), so the copy would be a full \(Volumes.gigabytes(size)), but it has only \(Volumes.gigabytes(free)) free. Leave folder out to copy it next to the original (instant, on APFS), or free some space.")
        }
        let started = Date()
        let bundle = (folder as NSString).appendingPathComponent(name + ".utm")
        let newID: String
        do {
            _ = try runner.run(tell(vm, """
                with timeout of 3600 seconds
                        export vm to POSIX file \(appleScriptLiteral(bundle))
                    end timeout
                """))
            newID = try Self.makeIndependentCopy(atBundle: bundle, name: name)
            try register(bundle: bundle)
        } catch {
            // Not in UTM yet, and checkFolder made sure nothing was there before: take it away.
            try? FileManager.default.removeItem(atPath: bundle)
            throw error
        }
        let copy = try waitForVM(id: newID, at: bundle)
        return CloneResult(vm: copy, path: bundle, seconds: Int(Date().timeIntervalSince(started).rounded()),
                           copyOnWrite: copyOnWrite, size: size)
    }

    /// Gives an exported copy its own identity, as UTM's clone does: new UUID, name and MAC addresses.
    static func makeIndependentCopy(atBundle bundle: String, name: String) throws -> String {
        let url = URL(fileURLWithPath: bundle).appendingPathComponent("config.plist")
        let data = try Data(contentsOf: url)
        guard var config = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              var information = config["Information"] as? [String: Any] else {
            throw ScriptError("Couldn't read \(url.path).")
        }
        let id = UUID().uuidString
        information["UUID"] = id
        information["Name"] = name
        config["Information"] = information
        if var networks = config["Network"] as? [[String: Any]] {
            for i in networks.indices where networks[i]["MacAddress"] != nil {
                networks[i]["MacAddress"] = randomMAC()
            }
            config["Network"] = networks
        }
        // A virtual Mac's machine identifier is its serial number and hardware UUID: a copy with
        // the same one looks like the same Mac to Apple's services, so it gets its own. (Only on
        // Apple silicon, the only Macs that run macOS VMs.)
        #if arch(arm64)
        if var system = config["System"] as? [String: Any], var platform = system["MacPlatform"] as? [String: Any],
           platform["MachineIdentifier"] != nil {
            platform["MachineIdentifier"] = VZMacMachineIdentifier().dataRepresentation
            system["MacPlatform"] = platform
            config["System"] = system
        }
        #endif
        let out = try PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0)
        try out.write(to: url)
        return id
    }

    /// A random locally administered unicast MAC, the kind UTM generates.
    static func randomMAC() -> String {
        var bytes = (0..<6).map { _ in UInt8.random(in: 0...255) }
        bytes[0] = (bytes[0] & 0xFC) | 0x02
        return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// Deletes a VM and all its data, wherever it's stored.
    public func deleteVM(_ vm: VirtualMachine) throws {
        guard vm.status == "stopped" else { throw ScriptError("\(vm.name) has to be stopped to delete it.") }
        _ = try runner.run(tell(vm, "delete vm"))
    }

    /// Where the VM's bundle is on disk.
    public func bundlePath(of vm: VirtualMachine) throws -> String {
        try runner.run(tell(vm, """
            set f to file of vm
                return POSIX path of (f as alias)
            """))
    }
}
