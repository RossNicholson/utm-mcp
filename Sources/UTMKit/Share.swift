import Foundation
import NetFS
import Security

/// A folder in a Windows guest, shared over SMB and mounted on the Mac.
///
/// UTM's own folder sharing for QEMU VMs can't be set up by script: the Mac folder is a sandboxed
/// bookmark that only UTM can make, after someone picks the folder in the VM's window. So it goes
/// the other way, with nothing to click: Windows shares a folder with its own file sharing, to a
/// hidden local account with a fresh random password, and the Mac mounts it with NetFS (the API
/// Finder's Connect to Server uses), so the password never appears in a command line.
public struct SharedFolder: Sendable, Equatable {
    public let guestFolder: String
    public let shareName: String
    public let address: String
    public let mountPoint: String
}

extension UTM {
    static let shareAccount = "utm-mcp-share"
    static let shareFirewallRule = "utm-mcp-share"

    /// The SMB share name for a VM: its name, kept to characters every SMB client accepts.
    static func shareName(for vm: VirtualMachine) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        let cleaned = String(vm.name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: .whitespaces)
        return String((cleaned.isEmpty ? "utm-mcp" : cleaned).prefix(64))
    }

    /// A random password for the share account: 24 letters and digits.
    static func sharePassword() -> String {
        let characters = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { characters[Int($0) % characters.count] })
    }

    /// PowerShell that shares `folder` as `share`, readable and writable by the share account
    /// (and the guest's own users), and lets SMB in from the Mac's side of the network only.
    static func shareScript(folder: String, share: String, password: String) -> String {
        func ps(_ s: String) -> String { psLiteral(s) }
        return """
            $ErrorActionPreference = 'Stop'
            $folder = \(ps(folder)); $share = \(ps(share)); $user = \(ps(shareAccount))
            $pw = ConvertTo-SecureString \(ps(password)) -AsPlainText -Force
            New-Item -ItemType Directory -Force -Path $folder | Out-Null
            if (Get-LocalUser -Name $user -ErrorAction SilentlyContinue) { Set-LocalUser -Name $user -Password $pw }
            else { New-LocalUser -Name $user -Password $pw -PasswordNeverExpires -UserMayNotChangePassword -Description 'utm-mcp shared folder (network access only)' | Out-Null }
            # Keep the account off the sign-in screen.
            $hide = 'HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon\\SpecialAccounts\\UserList'
            New-Item -Force -Path $hide | Out-Null
            New-ItemProperty -Force -Path $hide -Name $user -Value 0 -PropertyType DWord | Out-Null
            # Only the share account is added; the guest's own users keep what they had.
            $acl = Get-Acl -LiteralPath $folder
            $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($user, 'Modify', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
            Set-Acl -LiteralPath $folder -AclObject $acl
            $existing = Get-SmbShare -Name $share -ErrorAction SilentlyContinue
            if ($existing -and $existing.Path -ne $folder) { Remove-SmbShare -Name $share -Force; $existing = $null }
            if (-not $existing) { New-SmbShare -Name $share -Path $folder -FullAccess $user | Out-Null }
            if (-not (Get-NetFirewallRule -Name \(ps(shareFirewallRule)) -ErrorAction SilentlyContinue)) {
                New-NetFirewallRule -Name \(ps(shareFirewallRule)) -DisplayName 'utm-mcp shared folder (SMB from the Mac)' -Direction Inbound -Protocol TCP -LocalPort 445 -RemoteAddress LocalSubnet -Action Allow -Profile Any | Out-Null
            }
            'shared'
            """
    }

    /// PowerShell that undoes `shareScript`, leaving the folder and its files where they are.
    static func unshareScript(share: String) -> String {
        func ps(_ s: String) -> String { psLiteral(s) }
        return """
            $share = \(ps(share)); $user = \(ps(shareAccount))
            $path = (Get-SmbShare -Name $share -ErrorAction SilentlyContinue).Path
            Remove-SmbShare -Name $share -Force -ErrorAction SilentlyContinue
            # Take back the folder permission share_folder added (and any 'Users' one an older version did).
            if ($path -and (Test-Path -LiteralPath $path)) {
                $acl = Get-Acl -LiteralPath $path
                $added = $acl.Access | Where-Object { -not $_.IsInherited -and ($_.IdentityReference -like "*\\$user" -or ($_.IdentityReference -eq 'BUILTIN\\Users' -and $_.FileSystemRights -match 'Modify')) }
                foreach ($rule in $added) { [void]$acl.RemoveAccessRuleSpecific($rule) }
                if ($added) { Set-Acl -LiteralPath $path -AclObject $acl }
            }
            # The account and firewall rule go once no utm-mcp share is left.
            $others = @(Get-SmbShare -ErrorAction SilentlyContinue | Where-Object { (Get-SmbShareAccess -Name $_.Name -ErrorAction SilentlyContinue).AccountName -match [regex]::Escape($user) })
            if ($others.Count -eq 0) {
                Remove-LocalUser -Name $user -ErrorAction SilentlyContinue
                Remove-ItemProperty -Path 'HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon\\SpecialAccounts\\UserList' -Name $user -ErrorAction SilentlyContinue
                Remove-NetFirewallRule -Name \(ps(shareFirewallRule)) -ErrorAction SilentlyContinue
            }
            if ($path) { "unshared $path" } else { 'nothing shared' }
            """
    }

    /// The guest's first IPv4 address that the Mac can reach (not link-local).
    func reachableIPv4(of vm: VirtualMachine) throws -> String {
        let addresses = try ipAddresses(of: vm)
        guard let ip = addresses.first(where: { $0.contains(".") && !$0.hasPrefix("169.254.") }) else {
            throw ScriptError("\(vm.name) has no IPv4 address the Mac can reach (it has: \(addresses.joined(separator: ", "))). Its network may be off, or set to bridged with no DHCP.")
        }
        return ip
    }

    /// Where a share with this name is mounted on the Mac, if it is: from `address`, or from any
    /// address when it's nil (the VM's IP may have changed since).
    static func mountPoint(of share: String, at address: String? = nil) -> String? {
        let all = mountPoints(of: share, at: address)
        // From any address only when it's unambiguous: another VM may have the same share name.
        return address == nil && all.count > 1 ? nil : all.first
    }

    /// Every Mac mount of a share with this name (from `address`, or any address).
    static func mountPoints(of share: String, at address: String? = nil) -> [String] {
        // statfs's "mounted from" is like //utm-mcp-share@192.168.64.2/Windows%2011%20Dev
        // (volumeURLForRemounting is nil for these mounts, seen live).
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts else { return [] }
        var found: [String] = []
        for i in 0..<Int(count) {
            var entry = mounts[i]
            let type = withUnsafeBytes(of: &entry.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard type == "smbfs" else { continue }
            let from = withUnsafeBytes(of: &entry.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let on = withUnsafeBytes(of: &entry.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if Self.mountedFrom(from, matches: share, at: address) { found.append(on) }
        }
        return found
    }

    /// Whether statfs's "mounted from" (//user@host/share, percent-encoded) is this share.
    static func mountedFrom(_ from: String, matches share: String, at address: String?) -> Bool {
        guard from.hasPrefix("//"), let slash = from.dropFirst(2).firstIndex(of: "/") else { return false }
        let server = from[from.index(from.startIndex, offsetBy: 2)..<slash]
        let host = server.split(separator: "@").last.map(String.init) ?? ""
        let name = String(from[from.index(after: slash)...]).removingPercentEncoding ?? ""
        return name.caseInsensitiveCompare(share) == .orderedSame && (address == nil || host == address)
    }

    static func unmount(_ path: String) throws {
        // A mount whose VM has restarted or stopped can't be unmounted politely.
        do { _ = try tool("/usr/sbin/diskutil", ["unmount", path]) }
        catch { _ = try tool("/usr/sbin/diskutil", ["unmount", "force", path]) }
    }

    /// Shares `guestFolder` in a Windows guest and mounts it on the Mac: at `mountPoint` (an empty
    /// or new folder) or, by default, in /Volumes under the VM's name, like any network drive.
    /// Folders that mustn't be shared whole: drive roots, Windows, program folders, the Users
    /// folder and anyone's profile (share a folder inside them instead).
    static func refusedShareReason(_ folder: String) -> String? {
        let slashed = folder.replacingOccurrences(of: "/", with: "\\").trimmingCharacters(in: .whitespaces)
        if slashed.hasPrefix("\\\\") { return "it's a network path, not a folder in the VM" }
        let f = slashed.trimmingCharacters(in: CharacterSet(charactersIn: "\\")).lowercased()
        if f.range(of: #"^[a-z]:$"#, options: .regularExpression) != nil || f.isEmpty { return "it's a whole drive" }
        let parts = f.split(separator: "\\").map(String.init)
        guard parts.count >= 2 else { return nil }
        let top = parts[1]
        if ["windows", "program files", "program files (x86)", "programdata", "$recycle.bin", "system volume information", "recovery", "boot"].contains(top) {
            return "it's a system folder"
        }
        if top == "users" && parts.count <= 3 { return parts.count == 2 ? "it holds every user's profile" : "it's a whole user profile" }
        return nil
    }

    public func shareFolder(_ vm: VirtualMachine, guestFolder: String, mountPoint: String?) throws -> SharedFolder {
        let share = Self.shareName(for: vm)
        let password: String
        if Self.usesSSH(vm) {
            password = try macShareFolder(vm, guestFolder: guestFolder)
        } else {
            password = try windowsShareFolder(vm, guestFolder: guestFolder, share: share)
        }
        return try mountShare(vm, share: share, password: password, guestFolder: guestFolder, mountPoint: mountPoint)
    }

    func windowsShareFolder(_ vm: VirtualMachine, guestFolder: String, share: String) throws -> String {
        if let reason = Self.refusedShareReason(guestFolder) {
            throw ScriptError("\(guestFolder) can't be shared: \(reason), and sharing it would open all of it to the Mac. Share a folder of its own, like C:\\Shared or C:\\Users\\dev\\Desktop\\Builds.")
        }
        guard try guestIsWindows(shell: .none, command: "cmd.exe", in: vm) else {
            throw ScriptError("share_folder works with Windows and macOS guests (it uses their own file sharing). In Linux, copy_to_guest/copy_from_guest move files.")
        }
        let password = Self.sharePassword()
        let result = try run(Self.shareScript(folder: guestFolder, share: share, password: password), shell: .powershell, timeout: 120, in: vm)
        guard result.exited && result.exitCode == 0 else {
            throw ScriptError("Couldn't share \(guestFolder) in \(vm.name): \(result.stderr.isEmpty ? result.stdout : result.stderr)")
        }
        return password
    }

    /// Mounts the guest's share on the Mac with the share account's password.
    func mountShare(_ vm: VirtualMachine, share: String, password: String, guestFolder: String, mountPoint: String?) throws -> SharedFolder {
        let address = try reachableIPv4(of: vm)
        // A mount from before (the password has just changed, or the VM restarted) goes first.
        // (From any address: a restarted VM can come back on a different one.)
        if let old = Self.mountPoint(of: share) { try? Self.unmount(old) }

        var mountPath: URL?
        if let mountPoint {
            let url = URL(fileURLWithPath: (mountPoint as NSString).expandingTildeInPath)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: url.path), !contents.isEmpty {
                throw ScriptError("\(url.path) isn't empty, so the shared folder can't be mounted there. Pick an empty or new folder, or leave mount_point out to mount it in /Volumes.")
            }
            mountPath = url
        }
        var components = URLComponents()
        components.scheme = "smb"
        components.host = address
        components.path = "/" + share
        guard let url = components.url else { throw ScriptError("Couldn't make an SMB address for \(share) at \(address).") }
        // No Finder dialogs, and don't keep the password in the keychain.
        let openOptions = NSMutableDictionary()
        openOptions[kNetFSUseGuestKey as String] = false
        openOptions[kNAUIOptionKey as String] = kNAUIOptionNoUI
        let mountOptions = NSMutableDictionary()
        if mountPath != nil { mountOptions[kNetFSMountAtMountDirKey as String] = true }
        var mounted: Unmanaged<CFArray>?
        let status = NetFSMountURLSync(url as CFURL, mountPath as CFURL?, Self.shareAccount as CFString, password as CFString,
                                       openOptions, mountOptions, &mounted)
        guard status == 0, let path = (mounted?.takeRetainedValue() as? [String])?.first else {
            let reason = status == ENETUNREACH || status == EHOSTUNREACH || status == ETIMEDOUT
                ? " The Mac couldn't reach \(address) on port 445 (SMB): the VM's network must be shared or host mode."
                : status == EAUTH || status == 80 ? " The guest refused the share account's password." : ""
            throw ScriptError("Shared \(guestFolder) in \(vm.name), but couldn't mount smb://\(address)/\(share) on the Mac (error \(status): \(String(cString: strerror(status)))).\(reason)")
        }
        return SharedFolder(guestFolder: guestFolder, shareName: share, address: address, mountPoint: path)
    }

    /// Unmounts a VM's shared folder on the Mac and stops sharing it in the guest. The folder and
    /// its files stay in the guest.
    public func unshareFolder(_ vm: VirtualMachine) throws -> (unmounted: String?, guest: String?) {
        let share = Self.shareName(for: vm)
        var unmounted: String?
        if let address = try? reachableIPv4(of: vm), let path = Self.mountPoint(of: share, at: address) {
            try Self.unmount(path)
            unmounted = path
        } else if let path = Self.mountPoint(of: share) {
            try Self.unmount(path)
            unmounted = path
        }
        var guest: String?
        if (try? ipAddresses(of: vm, timeout: 20)) != nil {
            if Self.usesSSH(vm) {
                guest = try macScript(vm, Self.macUnshareScript, arguments: [share, Self.shareAccount], timeout: 120).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let result = try run(Self.unshareScript(share: share), shell: .powershell, timeout: 120, in: vm)
                guest = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (unmounted, guest)
    }

}
