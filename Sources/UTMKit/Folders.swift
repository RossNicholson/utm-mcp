import Foundation

/// Copying whole folders between the Mac and a guest: packed into one .tar.gz with tar on one
/// side (Windows 10 and 11 ship tar.exe), copied over as a single file, unpacked on the other.
public struct FolderCopy: Sendable, Equatable {
    public let path: String
    public let files: Int
    public let bytes: Int64
    /// Private Mac folders inside it that were left out (copying in).
    public var leftOut: [String] = []
    /// Links in the guest's folder that weren't recreated on the Mac (copying out).
    public var linksDropped = 0
    /// Files and folders from the guest that weren't put on the Mac because they'd land
    /// somewhere utm-mcp never writes (git hooks, editor settings, ...), relative to the target.
    public var refused: [String] = []
}

extension UTM {
    static func isWindowsPath(_ guestPath: String) -> Bool { !guestPath.hasPrefix("/") }

    /// Whether `guestPath` is a folder in the guest.
    public func guestIsFolder(_ guestPath: String, in vm: VirtualMachine) throws -> Bool {
        let result = Self.isWindowsPath(guestPath)
            ? try run("if (Test-Path -LiteralPath \(psLiteral(guestPath)) -PathType Container) { 'folder' } else { 'no' }", shell: .powershell, timeout: 60, in: vm)
            : try run("[ -d \(Self.shQuote(guestPath)) ] && echo folder || echo no", shell: .sh, timeout: 30, in: vm)
        return result.stdout.contains("folder")
    }

    /// Files and bytes under a Mac folder.
    public static func folderSize(_ folder: String) -> (files: Int, bytes: Int64) {
        var files = 0, bytes: Int64 = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: keys)
        while let url = walker?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            files += 1
            bytes += Int64(values.fileSize ?? 0)
        }
        return (files, bytes)
    }

    /// The private Mac folders (see `Policy.privatePaths`) inside `folder`, as paths relative to it.
    static func privateFolders(inside folder: String, home: String = NSHomeDirectory()) -> [String] {
        let real = Policy.realPath(folder)
        let base = real.hasSuffix("/") ? real : real + "/"
        return Policy.privatePaths(home: Policy.realPath(home)).read
            .filter { $0.hasPrefix(base) }
            .map { String($0.dropFirst(base.count)) }
    }

    /// Copies the Mac folder `hostFolder` into the guest as `guestPath` (made if needed; what's
    /// already in it stays, files of the same name are replaced). Private folders inside it
    /// (~/.ssh and the like, if it's the home folder or holds them) are always left out.
    public func copyFolderToGuest(hostFolder: String, guestPath: String, in vm: VirtualMachine) throws -> FolderCopy {
        let windows = Self.isWindowsPath(guestPath)
        let leftOut = Self.privateFolders(inside: hostFolder)
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-\(UUID().uuidString).tar.gz").path
        defer { try? FileManager.default.removeItem(atPath: archive) }
        var arguments = ["-czf", archive, "--no-mac-metadata", "--no-xattrs"]
        for path in leftOut { arguments += ["--exclude", "./" + path] }
        arguments += ["-C", hostFolder, "."]
        // macOS's tar stores accented names decomposed (NFD), except in ustar format, and other
        // systems don't treat those as the same names. Windows' tar.exe reads ustar names in the
        // console code page, though (only the default pax format says they're UTF-8), so Windows
        // gets pax and the names are recomposed after unpacking. Linux gets ustar, unless a path
        // is over 255 characters or a file over 8 GiB (ustar skips those with a warning).
        var recompose = windows
        if !windows {
            let warnings = try Self.tool("/usr/bin/tar", ["--format", "ustar"] + arguments)
            recompose = !warnings.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if recompose { try Self.tool("/usr/bin/tar", arguments) }

        let id = UUID().uuidString.prefix(8)
        let guestArchive = windows ? "C:\\Windows\\Temp\\utm-mcp-\(id).tar.gz" : "/tmp/utm-mcp-\(id).tar.gz"
        if !windows { _ = try prepareLinuxFile(guestArchive, in: vm) }  // private while it's there
        _ = try guestScript(vm, timeout: 3600, """
            set f to open file vm at \(appleScriptLiteral(guestArchive)) for writing
                    push f from POSIX file \(appleScriptLiteral(archive))
            """)
        let result: GuestCommandResult
        if windows {
            result = try run("""
                $ErrorActionPreference = 'Stop'
                $a = \(psLiteral(guestArchive)); $d = \(psLiteral(guestPath))
                try {
                    New-Item -ItemType Directory -Force -Path $d | Out-Null
                    & "$env:SystemRoot\\System32\\tar.exe" -xzf $a -C $d 2>&1
                    if ($LASTEXITCODE -ne 0) { throw "tar.exe couldn't unpack it (exit code $LASTEXITCODE)." }
                    if ($\(recompose ? "true" : "false")) {
                        Get-ChildItem -LiteralPath $d -Recurse -Force | Sort-Object { $_.FullName.Length } -Descending | ForEach-Object {
                            $c = $_.Name.Normalize([Text.NormalizationForm]::FormC)
                            if ($c -ne $_.Name) { Rename-Item -LiteralPath $_.FullName -NewName $c -Force } }
                    }
                } finally { Remove-Item -LiteralPath $a -Force -ErrorAction SilentlyContinue }
                """, shell: .powershell, timeout: 3600, in: vm)
        } else {
            // Unpacked as root, then handed to the owner of the folder it went into.
            result = try run("""
                a=\(Self.shQuote(guestArchive)); d=\(Self.shQuote(guestPath))
                if [ -d "$d" ]; then o=$(stat -c %u:%g "$d"); else mkdir -p "$d" && o=$(stat -c %u:%g "$(dirname "$d")") && chown "$o" "$d"; fi || { rm -f "$a"; exit 1; }
                tar -xzf "$a" -C "$d" --no-same-owner; rc=$?
                if [ $rc -eq 0 ]; then tar -tzf "$a" | sed 's#^\\./##; s#/.*##' | sort -u | while IFS= read -r n; do [ -n "$n" ] && chown -hR "$o" "$d/$n"; done; fi
                rm -f "$a"; exit $rc
                """, shell: .sh, timeout: 3600, in: vm)
        }
        guard result.exited, result.exitCode == 0 else {
            throw ScriptError("Copied the folder in as an archive, but unpacking it in \(guestPath) failed: \((result.stdout + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))")
        }
        let size = Self.folderSize(hostFolder)
        return FolderCopy(path: guestPath, files: size.files, bytes: size.bytes, leftOut: leftOut)
    }

    /// Copies a guest file, or a folder, to the Mac: a file the quick way, and when that fails
    /// because it's a folder, as a folder. Returns where it went, and for a folder, what was copied.
    public func copyOut(guestPath: String, hostPath: String, policy: Policy = Policy(), in vm: VirtualMachine) throws -> (path: String, folder: FolderCopy?) {
        do {
            return (try copyFromGuest(guestPath: guestPath, hostPath: hostPath, policy: policy, in: vm), nil)
        } catch let error where !(error is CallContext.Cancelled) {
            guard (try? guestIsFolder(guestPath, in: vm)) == true else { throw error }
            let copy = try copyFolderFromGuest(guestPath: guestPath, hostPath: hostPath, policy: policy, in: vm)
            return (copy.path, copy)
        }
    }

    /// Copies the guest folder `guestPath` to the Mac as `hostPath`, or into it, named like the
    /// guest folder, when `hostPath` is an existing folder. Unpacked out of sight first; files of
    /// the same name in the target are replaced. Links in the guest's folder are left out, so
    /// nothing from the guest can point somewhere else on the Mac.
    public func copyFolderFromGuest(guestPath: String, hostPath: String, policy: Policy = Policy(), in vm: VirtualMachine) throws -> FolderCopy {
        let windows = Self.isWindowsPath(guestPath)
        var target = hostPath
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: hostPath, isDirectory: &isFolder), isFolder.boolValue {
            target = (hostPath as NSString).appendingPathComponent(Self.guestFileName(guestPath))
        } else if FileManager.default.fileExists(atPath: hostPath) {
            throw ScriptError("\(guestPath) is a folder, but \(hostPath) on the Mac is a file. Give a folder (or a path that doesn't exist yet).")
        }
        target = try policy.checkHostPath(target, writing: true)
        if FileManager.default.fileExists(atPath: target, isDirectory: &isFolder), !isFolder.boolValue {
            throw ScriptError("\(target) on the Mac is a file, so the folder \(guestPath) can't go there. Give a folder (or a path that doesn't exist yet).")
        }
        let id = UUID().uuidString.prefix(8)
        let guestArchive = windows ? "C:\\Windows\\Temp\\utm-mcp-\(id).tar.gz" : "/tmp/utm-mcp-\(id).tar.gz"
        let packed = windows
            ? try run("""
                & "$env:SystemRoot\\System32\\tar.exe" -czf \(psLiteral(guestArchive)) -C \(psLiteral(guestPath)) . 2>&1
                exit $LASTEXITCODE
                """, shell: .powershell, timeout: 3600, in: vm)
            : try run("umask 077; tar -czf \(Self.shQuote(guestArchive)) -C \(Self.shQuote(guestPath)) .", shell: .sh, timeout: 3600, in: vm)
        defer {
            _ = windows
                ? try? run("Remove-Item -LiteralPath \(psLiteral(guestArchive)) -Force -ErrorAction SilentlyContinue", shell: .powershell, timeout: 60, in: vm)
                : try? run("rm -f \(Self.shQuote(guestArchive))", shell: .sh, timeout: 30, in: vm)
        }
        guard packed.exited, packed.exitCode == 0 else {
            throw ScriptError("Couldn't pack \(guestPath) in the guest: \((packed.stdout + packed.stderr).trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))")
        }
        let parent = (target as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let staging = (parent as NSString).appendingPathComponent(".\((target as NSString).lastPathComponent).utm-mcp-\(id).partial")
        try FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: false)
        let archive = staging + ".tar.gz"
        defer {
            try? FileManager.default.removeItem(atPath: archive)
            try? FileManager.default.removeItem(atPath: staging)
        }
        guard FileManager.default.createFile(atPath: archive, contents: nil) else {
            throw ScriptError("Couldn't create a file in \(parent) on the Mac.")
        }
        _ = try guestScript(vm, timeout: 3600, """
            set f to open file vm at \(appleScriptLiteral(guestArchive)) for reading
                    pull f to POSIX file \(appleScriptLiteral(archive))
            """)
        // bsdtar already refuses absolute paths and ".." in an archive.
        try Self.tool("/usr/bin/tar", ["-xzf", archive, "-C", staging, "--no-same-owner"])
        var links = 0
        let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: staging), includingPropertiesForKeys: [.isSymbolicLinkKey])
        while let url = walker?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                try FileManager.default.removeItem(at: url)
                links += 1
            }
        }
        // Each file's final place is checked too: a guest folder merged into an existing one
        // mustn't put anything where utm-mcp never writes (e.g. Library/LaunchAgents in ~).
        var refused: [String] = []
        let base = staging.hasSuffix("/") ? staging : staging + "/"
        let entries = FileManager.default.enumerator(atPath: staging)
        while let relative = entries?.nextObject() as? String {
            let final = (target as NSString).appendingPathComponent(relative)
            if (try? policy.checkHostPath(final, writing: true)) == nil {
                try FileManager.default.removeItem(atPath: base + relative)
                entries?.skipDescendants()
                refused.append(relative)
            } else {
                Self.quarantine(base + relative)
            }
        }
        let size = Self.folderSize(staging)
        if FileManager.default.fileExists(atPath: target) {
            try Self.tool("/usr/bin/ditto", [staging, target])  // merges, replacing same-named files
        } else {
            try FileManager.default.moveItem(atPath: staging, toPath: target)
        }
        return FolderCopy(path: target, files: size.files, bytes: size.bytes, linksDropped: links, refused: refused)
    }
}
