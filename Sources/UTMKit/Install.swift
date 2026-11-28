import Foundation

/// How an installer is run silently. `auto` lets the guest work it out from the file.
public enum InstallerKind: String, CaseIterable, Sendable, Codable {
    case auto
    /// Windows Installer package: msiexec /i … /qn.
    case msi
    /// Inno Setup .exe: /VERYSILENT.
    case inno
    /// NSIS (Nullsoft) .exe: /S.
    case nsis
    /// WiX Burn bundle .exe (many Microsoft and .NET installers): /quiet.
    case burn
    /// .msix / .appx (and bundles): provisioned for every user.
    case msix
    /// An .exe whose installer type wasn't recognised: needs `arguments`.
    case exe

    /// Switches that make it silent and stop it restarting Windows. `log` is where it can write its log.
    func silentArguments(log: String) -> String {
        switch self {
        case .msi: "/qn /norestart /l*v \"\(log)\""
        case .inno: "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /LOG=\"\(log)\""
        case .nsis: "/S"
        case .burn: "/quiet /norestart /log \"\(log)\""
        case .auto, .msix, .exe: ""
        }
    }
}

/// An app found in Windows' list of installed programs (the Uninstall registry keys).
public struct InstalledApp: Codable, Equatable, Sendable {
    public let key: String
    public let name: String
    public let version: String?
    public let publisher: String?
    public let location: String?
    public let uninstall: String?
}

/// What install_app found out.
public struct InstallReport: Codable, Equatable, Sendable {
    public let kind: String
    public let command: String
    /// nil when it was stopped for taking too long.
    public let exitCode: Int?
    public let seconds: Int
    public let timedOut: Bool
    public let log: String?
    public let logExcerpt: String?
    public let added: [InstalledApp]
    public let updated: [InstalledApp]
    public let removed: [InstalledApp]
    /// For msix: the package's full name, once provisioned.
    public let package: String?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case kind, command, exitCode, seconds, timedOut, log, logExcerpt, added, updated, removed, package, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        exitCode = try c.decodeIfPresent(Int.self, forKey: .exitCode)
        seconds = try c.decodeIfPresent(Int.self, forKey: .seconds) ?? 0
        timedOut = try c.decodeIfPresent(Bool.self, forKey: .timedOut) ?? false
        log = try c.decodeIfPresent(String.self, forKey: .log)
        logExcerpt = try c.decodeIfPresent(String.self, forKey: .logExcerpt)
        // ConvertTo-Json turns a one-item array into an object and an empty one into null.
        func apps(_ key: CodingKeys) throws -> [InstalledApp] {
            if let many = try? c.decodeIfPresent([InstalledApp].self, forKey: key) { return many }
            if let one = try? c.decodeIfPresent(InstalledApp.self, forKey: key) { return [one] }
            return []
        }
        added = try apps(.added)
        updated = try apps(.updated)
        removed = try apps(.removed)
        package = try c.decodeIfPresent(String.self, forKey: .package)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    /// Whether the exit code means it installed (perhaps needing a restart).
    public var succeeded: Bool {
        guard let exitCode, !timedOut, error == nil else { return false }
        return InstallReport.successCodes(for: kind).contains(exitCode)
    }

    static func successCodes(for kind: String) -> Set<Int> {
        switch kind {
        case "msi", "burn": [0, 1641, 3010]
        case "inno": [0, 8]
        default: [0]
        }
    }

    /// What an exit code means for this kind of installer.
    public static func meaning(of code: Int, kind: String) -> String? {
        switch kind {
        case "msi", "burn":
            return [
                0: "installed",
                1602: "the user cancelled it",
                1603: "a fatal error during installation: the log excerpt shows where",
                1618: "another installation is already in progress: wait for it and try again",
                1619: "the package couldn't be opened",
                1620: "the package couldn't be opened (it may be damaged)",
                1625: "a system policy forbids this installation",
                1633: "this package isn't for this processor (try the ARM64 or x64 build)",
                1638: "another version of this product is already installed",
                1641: "installed, and Windows is restarting to finish",
                3010: "installed; Windows needs a restart to finish",
            ][code]
        case "inno":
            return [
                0: "installed",
                1: "Setup failed to start",
                2: "cancelled before installing",
                3: "a fatal error while getting ready to install",
                4: "a fatal error during installation",
                5: "cancelled during installation",
                6: "Setup was stopped",
                7: "Setup decided it can't go ahead (another app may be open or something is missing)",
                8: "installed; Windows needs a restart to finish",
            ][code]
        case "nsis":
            return [0: "installed", 1: "cancelled", 2: "aborted by the installer script"][code]
        default:
            return code == 0 ? "installed" : nil
        }
    }
}

extension UTM {
    /// Where installers copied from the Mac go in the guest: a name of their own, so two installs
    /// at once (or a file already there) never collide.
    static func guestInstallerPath(for hostPath: String, id: String = String(UUID().uuidString.prefix(8))) -> String {
        "C:\\Windows\\Temp\\utm-mcp-\(id)-" + (hostPath as NSString).lastPathComponent
    }

    /// The PowerShell that installs `path` in the guest and prints an InstallReport as JSON.
    /// `arguments` replace the silent switches for an .exe, and are added after them for an .msi.
    static func installScript(path: String, kind: InstallerKind, arguments: String?, timeout: Int, deleteAfter: Bool) -> String {
        func ps(_ s: String) -> String { psLiteral(s) }
        let id = UUID().uuidString.prefix(8).lowercased()
        let log = "C:\\Windows\\Temp\\utm-mcp-install-\(id).log"
        func switches(_ k: InstallerKind) -> String { ps(k.silentArguments(log: log)) }
        return """
            $ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
            $path = \(ps(path)); $kind = \(ps(kind.rawValue)); $userArgs = \(arguments.map(ps) ?? "$null"); $log = \(ps(log))
            $report = [ordered]@{ kind = $kind; command = ''; seconds = 0; timedOut = $false }
            function Get-Installed {
                $keys = 'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\*',
                        'HKLM:\\SOFTWARE\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\*',
                        'HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\*'
                @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName } | ForEach-Object {
                    [ordered]@{ key = $_.PSChildName; name = $_.DisplayName; version = $_.DisplayVersion; publisher = $_.Publisher
                                location = $_.InstallLocation; uninstall = $(if ($_.QuietUninstallString) { $_.QuietUninstallString } else { $_.UninstallString }) }
                })
            }
            function Finish { $report | ConvertTo-Json -Depth 4 -Compress; exit 0 }
            if (-not (Test-Path -LiteralPath $path)) { $report.error = "There's no file at $path in the guest."; Finish }
            if ($kind -eq 'auto') {
                $ext = [IO.Path]::GetExtension($path).ToLowerInvariant()
                if ($ext -eq '.msi') { $kind = 'msi' }
                elseif ($ext -in '.msix', '.msixbundle', '.appx', '.appxbundle') { $kind = 'msix' }
                else {
                    # The installer's own name for itself is near the start: in its manifest, version
                    # information or (for Burn) a section called .wixburn.
                    $fs = [IO.File]::OpenRead($path)
                    try { $buf = New-Object byte[] ([Math]::Min($fs.Length, 8MB)); $n = $fs.Read($buf, 0, $buf.Length) } finally { $fs.Close() }
                    $ascii = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
                    $wide = [Text.Encoding]::Unicode.GetString($buf, 0, $n - ($n % 2))
                    if ($ascii.Contains('.wixburn')) { $kind = 'burn' }
                    elseif ($ascii.Contains('Inno Setup') -or $wide.Contains('Inno Setup')) { $kind = 'inno' }
                    elseif ($ascii.Contains('Nullsoft') -or $wide.Contains('Nullsoft')) { $kind = 'nsis' }
                    else { $kind = 'exe' }
                }
                $report.kind = $kind
            }
            if ($kind -eq 'exe' -and -not $userArgs) {
                $report.error = "Couldn't tell what made this installer (it isn't Inno Setup, NSIS or WiX Burn), so its silent switches aren't known. Pass them in arguments: try the vendor's documentation, or run it with /? using launch_app to see its options. Common ones: /S, /silent, /quiet, /verysilent, /qn, --silent."
                Finish
            }
            $before = Get-Installed
            $start = Get-Date
            if ($kind -eq 'msix') {
                $report.command = "Add-AppxProvisionedPackage -Online -PackagePath $path -SkipLicense"
                try {
                    Add-AppxProvisionedPackage -Online -PackagePath $path -SkipLicense | Out-Null
                    $report.exitCode = 0
                    $name = [IO.Path]::GetFileNameWithoutExtension($path)
                    $report.package = (Get-AppxProvisionedPackage -Online | Sort-Object -Property { $_.PackageName } | Where-Object { $path -like "*$($_.DisplayName)*" -or $_.PackageName -like "*$name*" } | Select-Object -Last 1).PackageName
                } catch { $report.exitCode = 1; $report.error = $_.Exception.Message }
            } else {
                if ($kind -eq 'msi') {
                    $file = 'msiexec.exe'
                    $arguments = '/i "' + $path + '" ' + \(switches(.msi))
                    if ($userArgs) { $arguments += ' ' + $userArgs }
                } else {
                    $file = $path
                    $arguments = if ($userArgs) { $userArgs } else { switch ($kind) { 'inno' { \(switches(.inno)) } 'nsis' { \(switches(.nsis)) } 'burn' { \(switches(.burn)) } } }
                }
                $report.command = ('"' + $file + '" ' + $arguments).Trim()
                $p = Start-Process -FilePath $file -ArgumentList $arguments -PassThru -WindowStyle Hidden
                $null = $p.Handle
                if ($p.WaitForExit(\(timeout) * 1000)) {
                    $report.exitCode = $p.ExitCode
                } else {
                    $report.timedOut = $true
                    & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null
                }
            }
            $report.seconds = [int]((Get-Date) - $start).TotalSeconds
            $after = Get-Installed
            $old = @{}; foreach ($a in $before) { $old[$a.key] = $a }
            $new = @{}; foreach ($a in $after) { $new[$a.key] = $a }
            $report.added = @($after | Where-Object { -not $old.ContainsKey($_.key) })
            $report.updated = @($after | Where-Object { $old.ContainsKey($_.key) -and $old[$_.key].version -ne $_.version })
            $report.removed = @($before | Where-Object { -not $new.ContainsKey($_.key) })
            if (Test-Path -LiteralPath $log) {
                $report.log = $log
                $failed = $report.timedOut -or ($report.exitCode -notin 0, 3010, 1641)
                if ($failed) {
                    $lines = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)
                    # An MSI log says where it went wrong just before its first "Return value 3".
                    $at = [Array]::FindIndex([string[]]$lines, [Predicate[string]] { param($l) $l -match 'Return value 3' })
                    $excerpt = if ($at -ge 0) { $lines[[Math]::Max(0, $at - 25)..$at] } else { $lines | Select-Object -Last 30 }
                    $report.logExcerpt = ($excerpt -join "`n")
                }
            }
            \(deleteAfter ? "Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue" : "")
            Finish
            """
    }

    /// Installs an app in a Windows guest without any windows, then reports what Windows now lists
    /// as installed. Installs from a Mac file (copied in first, deleted after) or a guest path.
    /// Where an install is: finished, or (when the call couldn't wait that long) still going.
    public enum InstallOutcome: Sendable {
        case finished(InstallReport)
        case running(pid: Int)
    }

    /// Whether check_command's `pid` is an install, whose output is its report.
    public func isInstall(pid: Int, in vm: VirtualMachine) -> Bool {
        SpoolRegistry.shared.purpose(vm: vm, pid: pid) == "install"
    }

    /// The install script's report from its finished command.
    public static func installReport(from result: GuestCommandResult) throws -> InstallReport {
        let json = result.stdout.split(whereSeparator: \.isNewline).last { $0.hasPrefix("{") }.map(String.init) ?? ""
        guard let report = try? JSONDecoder().decode(InstallReport.self, from: Data(json.utf8)) else {
            throw ScriptError("The install script didn't report back (exit code \(result.exitCode.map(String.init) ?? "none")). Output: \(result.stdout.prefix(2000)) \(result.stderr.prefix(2000))")
        }
        return report
    }

    /// Installs and waits up to `wait` seconds (default: as long as the install may take).
    public func installApp(hostPath: String?, guestPath: String?, kind: InstallerKind, arguments: String?,
                           timeout: Int, wait: TimeInterval? = nil, in vm: VirtualMachine) throws -> InstallOutcome {
        let path: String
        let mac = Self.usesSSH(vm)
        if mac, hostPath != nil, kind != .auto { throw ScriptError("kind is for Windows installers; in macOS leave it out (.pkg, .dmg, .zip and .app are told apart by name).") }
        if let hostPath {
            if mac {
                // Its own folder, so it keeps its name (an .app is installed under it).
                let folder = "/var/tmp/utm-mcp-installer-\(UUID().uuidString.prefix(8))"
                _ = try macScript(vm, #"mkdir -m 700 "$1""#, arguments: [folder])
                path = folder + "/" + (hostPath as NSString).lastPathComponent
            } else {
                path = Self.guestInstallerPath(for: hostPath)
            }
            try copyToGuest(hostPath: hostPath, guestPath: path, in: vm)
        } else if let guestPath {
            path = guestPath
        } else {
            throw ScriptError("Say which installer: a path on the Mac, or one in the guest (C:\\…).")
        }
        let script = mac ? Self.macInstallScript(path: path, timeout: timeout, deleteAfter: hostPath != nil)
            : Self.installScript(path: path, kind: kind, arguments: arguments, timeout: timeout, deleteAfter: hostPath != nil)
        let result: GuestCommandResult
        do {
            result = try run(script, shell: mac ? .sh : .powershell, timeout: min(wait ?? .infinity, TimeInterval(timeout + 180)), in: vm)
        } catch {
            // The script never ran (or its call was cancelled before it began): don't leave the copy.
            if hostPath != nil {
                if mac { _ = try? macScript(vm, #"rm -rf "$(dirname "$1")""#, arguments: [path]) }
                else { removeGuestFiles([path], windows: true, in: vm) }
            }
            throw error
        }
        guard result.exited else {
            SpoolRegistry.shared.tag(vm: vm, pid: result.pid, purpose: "install")
            return .running(pid: result.pid)
        }
        return .finished(try Self.installReport(from: result))
    }
}
