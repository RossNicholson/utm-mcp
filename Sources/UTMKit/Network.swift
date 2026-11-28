import Foundation

/// A port on the Mac forwarded to one in the guest (UTM's emulated network only).
public struct PortForward: Codable, Equatable, Sendable {
    public var proto: String  // TCP or UDP
    public var hostPort: Int
    public var guestPort: Int
    public var hostAddress: String?
    public var guestAddress: String?

    public init(proto: String = "TCP", hostPort: Int, guestPort: Int, hostAddress: String? = nil, guestAddress: String? = nil) {
        self.proto = proto.uppercased(); self.hostPort = hostPort; self.guestPort = guestPort
        self.hostAddress = hostAddress; self.guestAddress = guestAddress
    }

    enum CodingKeys: String, CodingKey { case proto = "protocol", hostPort, guestPort, hostAddress, guestAddress }
}

/// How a QEMU VM reaches the network and the Mac: its first network card's mode, whether it's
/// cut off from the Mac, its port forwards, and UTM's clipboard and folder sharing.
public struct NetworkSettings: Codable, Equatable, Sendable {
    /// shared (NAT, internet and the Mac), host (the Mac only, no internet), emulated (QEMU's
    /// own network, needed for port forwards), bridged, or none (no network card).
    public var mode: String
    /// Isolated from the Mac on a shared or host network.
    public var isolated: Bool
    public var portForwards: [PortForward]
    public var clipboard: Bool
    /// UTM's own directory sharing: none, WebDAV or VirtFS.
    public var folderSharing: String

    public init(mode: String, isolated: Bool, portForwards: [PortForward], clipboard: Bool, folderSharing: String) {
        self.mode = mode; self.isolated = isolated; self.portForwards = portForwards
        self.clipboard = clipboard; self.folderSharing = folderSharing
    }

    public static let modes = ["shared", "host", "emulated", "bridged"]

    /// Nothing out: no internet, can't reach the Mac, no clipboard or folder sharing. The guest
    /// agent still works (it doesn't use the network), so utm-mcp's tools do too, except
    /// share_folder.
    public static let lockdown = NetworkSettings(mode: "host", isolated: true, portForwards: [], clipboard: false, folderSharing: "none")
}

extension UTM {
    static func configPlist(of vm: VirtualMachine, bundle: String) -> URL {
        URL(fileURLWithPath: bundle).appendingPathComponent("config.plist")
    }

    /// The VM's network and sharing settings, read from its config.plist.
    public func networkSettings(of vm: VirtualMachine) throws -> NetworkSettings {
        let url = Self.configPlist(of: vm, bundle: try bundlePath(of: vm))
        guard let data = try? Data(contentsOf: url),
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ScriptError("Couldn't read \(vm.name)'s settings (\(url.path)).")
        }
        return Self.networkSettings(fromPlist: plist)
    }

    static func networkSettings(fromPlist plist: [String: Any]) -> NetworkSettings {
        let cards = plist["Network"] as? [[String: Any]] ?? []
        let first = cards.first ?? [:]
        let forwards = (first["PortForward"] as? [[String: Any]] ?? []).compactMap { f -> PortForward? in
            guard let host = f["HostPort"] as? Int, let guest = f["GuestPort"] as? Int else { return nil }
            return PortForward(proto: f["Protocol"] as? String ?? "TCP", hostPort: host, guestPort: guest,
                               hostAddress: (f["HostAddress"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                               guestAddress: (f["GuestAddress"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        let sharing = plist["Sharing"] as? [String: Any] ?? [:]
        return NetworkSettings(mode: cards.isEmpty ? "none" : (first["Mode"] as? String ?? "shared").lowercased(),
                               isolated: first["IsolateFromHost"] as? Bool ?? false,
                               portForwards: forwards,
                               clipboard: sharing["ClipboardSharing"] as? Bool ?? false,
                               folderSharing: (sharing["DirectoryShareMode"] as? String ?? "None").lowercased() == "none" ? "none" : sharing["DirectoryShareMode"] as? String ?? "none")
    }

    /// The AppleScript record for the first network card with these settings.
    static func networkRecord(_ settings: NetworkSettings) -> String {
        let forwards = settings.portForwards.map { f in
            var fields = ["protocol:\(f.proto == "UDP" ? "UDP" : "TCP")", "host port:\(f.hostPort)", "guest port:\(f.guestPort)"]
            if let a = f.hostAddress { fields.append("host address:\(appleScriptLiteral(a))") }
            if let a = f.guestAddress { fields.append("guest address:\(appleScriptLiteral(a))") }
            return "{" + fields.joined(separator: ", ") + "}"
        }
        return "{index:0, mode:\(settings.mode), isolate from host:\(settings.isolated), port forwards:{\(forwards.joined(separator: ", "))}}"
    }

    /// Changes a stopped QEMU VM's network and sharing. Port forwards need the emulated network.
    public func setNetwork(_ vm: VirtualMachine, to settings: NetworkSettings) throws {
        guard vm.backend == "qemu" else { throw ScriptError("Network settings can only be changed on QEMU VMs.") }
        guard try find(vm.id).status == "stopped" else {
            throw ScriptError("\(vm.name) has to be stopped to change its network or sharing. Use stop_vm first.")
        }
        guard NetworkSettings.modes.contains(settings.mode) else {
            throw ScriptError("Unknown network mode \"\(settings.mode)\". Use shared, host, emulated or bridged.")
        }
        if !settings.portForwards.isEmpty && settings.mode != "emulated" {
            throw ScriptError("Port forwards only work on UTM's emulated network: set network emulated as well (the VM then gets QEMU's own addresses, and the Mac reaches it only through the forwards).")
        }
        for f in settings.portForwards where !(1...65535).contains(f.hostPort) || !(1...65535).contains(f.guestPort) || !["TCP", "UDP"].contains(f.proto) {
            throw ScriptError("Port forward \(f.proto) \(f.hostPort) → \(f.guestPort) isn't valid: ports are 1-65535, protocol TCP or UDP.")
        }
        let bundle = try bundlePath(of: vm)
        let before = try networkSettings(of: vm)
        if before.mode == "none" { throw ScriptError("\(vm.name) has no network card to change.") }
        if before.mode != settings.mode || before.isolated != settings.isolated || before.portForwards != settings.portForwards {
            _ = try runner.run(tell(vm, "update configuration vm with {network interfaces:{\(Self.networkRecord(settings))}}"))
        }
        if before.clipboard != settings.clipboard || before.folderSharing != settings.folderSharing {
            // Not in UTM's AppleScript: edited in config.plist, then UTM reads it again.
            let url = Self.configPlist(of: vm, bundle: bundle)
            let data = try Data(contentsOf: url)
            var format = PropertyListSerialization.PropertyListFormat.xml
            guard var plist = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any] else {
                throw ScriptError("Couldn't read \(url.path).")
            }
            var sharing = plist["Sharing"] as? [String: Any] ?? [:]
            sharing["ClipboardSharing"] = settings.clipboard
            sharing["DirectoryShareMode"] = settings.folderSharing == "none" ? "None" : settings.folderSharing
            plist["Sharing"] = sharing
            try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0).write(to: url, options: .atomic)
            _ = try runner.run(tell(vm, "reload configuration vm"))
        }
    }

    /// Starts `vm` so that nothing it does is saved: when it stops, its disks are as they were.
    public func startDisposable(_ vm: VirtualMachine) throws {
        if vm.status == "stopped" { SpoolRegistry.shared.forget(vm: vm) }
        _ = try runner.run(tell(vm, "start vm saving false"))
    }
}
