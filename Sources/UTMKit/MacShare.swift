import Foundation

/// share_folder for macOS guests: the guest's own SMB file sharing, to a hidden sharing-only
/// account with a fresh random password, mounted on the Mac like the Windows version.
///
/// macOS only keeps the password hash SMB needs (SMB-NT) for accounts with "Windows File
/// Sharing" on. `pwpolicy -sethashtypes SMB-NT on` turns that on, but crashes in macOS 27 unless
/// it's given an administrator's name and password (-a, -p), so the VM's own account is used.
extension UTM {
    /// Rights for the share account and the folder's owner on everything in the shared folder.
    static let macShareRights = "list,add_file,search,add_subdirectory,delete,delete_child,readattr,writeattr,readextattr,writeextattr,readsecurity,file_inherit,directory_inherit"

    /// Root script: $1 folder, $2 share name, $3 share account, $4 admin; stdin: admin password,
    /// then the share account's new password, one per line.
    static let macShareScript = """
        set -e
        folder="$1"; share="$2"; user="$3"; admin="$4"
        IFS= read -r apw; IFS= read -r spw
        if [ ! -d "$folder" ]; then
            parent=$(dirname "$folder"); while [ ! -d "$parent" ]; do parent=$(dirname "$parent"); done
            mkdir -p "$folder"; chown -R "$(stat -f %u:%g "$parent")" "$folder"
        fi
        owner=$(stat -f %Su "$folder")
        if ! dscl . -read "/Users/$user" UniqueID > /dev/null 2>&1; then
            uid=$(dscl . -list /Users UniqueID | awk '$2 >= 450 && $2 < 500 {print $2}' | sort -n | tail -1)
            uid=$(( ${uid:-449} + 1 ))
            dscl . -create "/Users/$user"
            dscl . -create "/Users/$user" UserShell /usr/bin/false
            dscl . -create "/Users/$user" RealName "utm-mcp shared folder"
            dscl . -create "/Users/$user" UniqueID "$uid"
            dscl . -create "/Users/$user" PrimaryGroupID 20
            dscl . -create "/Users/$user" NFSHomeDirectory /var/empty
        fi
        dscl . -create "/Users/$user" IsHidden 1
        # pwpolicy crashes on an account with no password yet, and the SMB hash is only made
        # when the password is set, so: password, SMB on, password again.
        dscl . -passwd "/Users/$user" "$spw"
        pwpolicy -a "$admin" -p "$apw" -u "$user" -sethashtypes SMB-NT on > /dev/null
        dscl . -passwd "/Users/$user" "$spw"
        pwpolicy -u "$user" -gethashtypes 2>/dev/null | grep -q SMB-NT || { echo "macOS didn't keep an SMB password for the share account." >&2; exit 1; }
        rights="\(macShareRights)"
        chmod +a "$user allow $rights" "$folder" 2>/dev/null || true
        [ "$owner" != root ] && chmod +a "$owner allow $rights" "$folder" 2>/dev/null || true
        # The share account may pass through (not list) the folders above it, e.g. a home folder.
        d=$(dirname "$folder")
        while [ "$d" != / ]; do chmod +a "$user allow search" "$d" 2>/dev/null || true; d=$(dirname "$d"); done
        sharing -r "$share" > /dev/null 2>&1 || true
        sharing -a "$folder" -S "$share" -n "$share" -s 001 -g 000 > /dev/null
        launchctl enable system/com.apple.smbd
        launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.smbd.plist 2> /dev/null || true
        echo shared
        """

    /// Root script: $1 share name, $2 share account. Leaves the folder and files.
    static let macUnshareScript = """
        share="$1"; user="$2"
        path=$(sharing -l | awk -v n="$share" '$1 == "name:" { sub(/^name:[ \\t]*/, ""); cur = $0 } $1 == "path:" && cur == n { sub(/^path:[ \\t]*/, ""); print; exit }')
        sharing -r "$share" > /dev/null 2>&1
        if [ -n "$path" ] && [ -d "$path" ]; then
            chmod -a "$user allow \(macShareRights)" "$path" 2>/dev/null
            d=$(dirname "$path")
            while [ "$d" != / ]; do chmod -a "$user allow search" "$d" 2>/dev/null; d=$(dirname "$d"); done
        fi
        # The account goes once no share point gives it access.
        left=no
        for p in $(sharing -l | awk '$1 == "path:" { sub(/^path:[ \\t]*/, ""); gsub(/ /, "%20"); print }'); do
            p=$(printf '%s' "$p" | sed 's/%20/ /g'); ls -led "$p" 2>/dev/null | grep -q "user:$user " && left=yes
        done
        [ $left = no ] && dscl . -delete "/Users/$user" 2>/dev/null
        if [ -n "$path" ]; then echo "unshared $path"; else echo "nothing shared"; fi
        """

    /// Folders in a macOS guest that mustn't be shared whole.
    static func refusedMacShareReason(_ folder: String) -> String? {
        let f = (folder as NSString).standardizingPath
        guard f.hasPrefix("/") else { return "it isn't a full path (start it with /)" }
        if f == "/" { return "it's the whole disk" }
        let parts = f.split(separator: "/").map(String.init)
        let top = parts.first ?? ""
        if ["System", "Library", "Applications", "private", "etc", "var", "usr", "bin", "sbin", "opt", "cores", "dev", "Volumes", "tmp"].contains(top) {
            return "it's a system folder"
        }
        if top == "Users" && parts.count == 1 { return "it holds every user's home folder" }
        if top == "Users" && parts.count == 2 && parts[1] != "Shared" { return "it's a whole home folder" }
        if top == "Users" && parts.count == 2 && parts[1] == "Shared" { return "it's the Mac-wide Shared folder" }
        // Privacy protection keeps the SMB server out of these (seen live: the share mounts as
        // "no such file"), and out of Library.
        if top == "Users" && parts.count >= 3 && ["Desktop", "Documents", "Downloads", "Library"].contains(parts[2]) {
            return "macOS keeps file sharing out of a user's \(parts[2]) folder (privacy protection)"
        }
        return nil
    }

    func macShareFolder(_ vm: VirtualMachine, guestFolder: String) throws -> String {
        if let reason = Self.refusedMacShareReason(guestFolder) {
            throw ScriptError("\(guestFolder) can't be shared: \(reason). Share a folder of its own, like /Users/Shared/utm-mcp or /Users/dev/Share.")
        }
        let access = try requireSSHAccess(vm)
        guard let admin = access.password else {
            throw ScriptError("utm-mcp doesn't know \(vm.name)'s password, which macOS needs to allow SMB for the share account. Run install_guest_tools with the username and password first.")
        }
        let password = Self.sharePassword()
        let out = try ssh(vm, Self.rootCommand(Self.macShareScript, arguments: [guestFolder, Self.shareName(for: vm), Self.shareAccount, access.username]),
                          input: Data("\(admin)\n\(password)\n".utf8), timeout: 120)
        guard out.status == 0, String(decoding: out.stdout, as: UTF8.self).contains("shared") else {
            throw ScriptError("Couldn't share \(guestFolder) in \(vm.name): \(out.stderr.isEmpty ? "exit code \(out.status)" : out.stderr)")
        }
        return password
    }
}
