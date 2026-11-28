import Foundation

/// How a hands-off Windows install is set up: an Autounattend.xml answer file and a first-sign-in
/// script, put on a small ISO with UTM's guest tools (see `UTM.makeWindowsSetupISO`).
public struct WindowsSetup: Equatable, Sendable {
    public var username: String
    /// nil or empty: no password (Windows then signs in by itself).
    public var password: String?
    /// Regional format and keyboard, as a language tag like en-GB.
    public var locale: String
    /// Keyboard as Windows' input locale; defaults to the one for `locale`.
    public var keyboard: String?
    /// Windows time zone name, e.g. "GMT Standard Time".
    public var timeZone: String
    /// The installer's own language (from the ISO's sources/lang.ini).
    public var setupLanguage: String
    /// Edition to install, as named in the ISO.
    public var edition: String
    /// Experimental VirtIO GPU 3D driver instead of the display-only one.
    public var gpu3D: Bool
    public var computerName: String?

    public init(username: String = "dev", password: String? = nil, locale: String, keyboard: String? = nil,
                timeZone: String, setupLanguage: String = "en-US", edition: String = "Windows 11 Pro",
                gpu3D: Bool = false, computerName: String? = nil) {
        self.username = username; self.password = password
        self.locale = locale; self.keyboard = keyboard; self.timeZone = timeZone
        self.setupLanguage = setupLanguage; self.edition = edition
        self.gpu3D = gpu3D; self.computerName = computerName
    }

    /// Name of the first-sign-in script at the ISO's root, which is also how it finds its drive.
    public static let scriptName = "utm-mcp-setup.cmd"
    /// Where that script logs in the guest.
    public static let logPath = "C:\\Windows\\Temp\\utm-mcp-setup.log"

    func xmlEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The Autounattend.xml answer file. Components are given for both arm64 and amd64; Setup
    /// uses the ones for its own architecture.
    public func answerFile() -> String {
        let user = xmlEscaped(username), pass = xmlEscaped(password ?? "")
        let input = xmlEscaped(keyboard ?? locale), loc = xmlEscaped(locale)
        func component(_ name: String, _ arch: String, _ body: String) -> String {
            """
                    <component name="\(name)" processorArchitecture="\(arch)" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            \(body)
                    </component>
            """
        }
        func both(_ name: String, _ body: String) -> String {
            ["arm64", "amd64"].map { component(name, $0, body) }.joined(separator: "\n")
        }
        let bypasses = ["BypassTPMCheck", "BypassSecureBootCheck", "BypassRAMCheck", "BypassCPUCheck"].enumerated().map { i, key in
            """
                            <RunSynchronousCommand wcm:action="add">
                                <Order>\(i + 1)</Order>
                                <Path>reg add HKLM\\System\\Setup\\LabConfig /v \(key) /t REG_DWORD /d 1 /f</Path>
                            </RunSynchronousCommand>
            """
        }.joined(separator: "\n")
        // Finds the drive holding the script, so it doesn't matter which letter the ISO gets.
        let firstLogon = "cmd /c for %d in (D E F G H I J K L M N O P Q R S T U V W X Y Z) do @if exist %d:\\\(Self.scriptName) call %d:\\\(Self.scriptName)"
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <!-- Made by utm-mcp for a hands-off install. -->
        <unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
            <settings pass="windowsPE">
        \(both("Microsoft-Windows-International-Core-WinPE", """
                    <SetupUILanguage><UILanguage>\(setupLanguage)</UILanguage></SetupUILanguage>
                    <InputLocale>\(input)</InputLocale>
                    <SystemLocale>\(loc)</SystemLocale>
                    <UILanguage>\(setupLanguage)</UILanguage>
                    <UserLocale>\(loc)</UserLocale>
        """))
        \(both("Microsoft-Windows-Setup", """
                    <Diagnostics><OptIn>false</OptIn></Diagnostics>
                    <RunSynchronous>
        \(bypasses)
                    </RunSynchronous>
                    <DiskConfiguration>
                        <Disk wcm:action="add">
                            <DiskID>0</DiskID>
                            <WillWipeDisk>true</WillWipeDisk>
                            <CreatePartitions>
                                <CreatePartition wcm:action="add"><Order>1</Order><Type>EFI</Type><Size>260</Size></CreatePartition>
                                <CreatePartition wcm:action="add"><Order>2</Order><Type>MSR</Type><Size>16</Size></CreatePartition>
                                <CreatePartition wcm:action="add"><Order>3</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition>
                            </CreatePartitions>
                            <ModifyPartitions>
                                <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>FAT32</Format><Label>System</Label></ModifyPartition>
                                <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>2</PartitionID></ModifyPartition>
                                <ModifyPartition wcm:action="add"><Order>3</Order><PartitionID>3</PartitionID><Format>NTFS</Format><Label>Windows</Label><Letter>C</Letter></ModifyPartition>
                            </ModifyPartitions>
                        </Disk>
                    </DiskConfiguration>
                    <ImageInstall>
                        <OSImage>
                            <InstallFrom>
                                <MetaData wcm:action="add"><Key>/IMAGE/NAME</Key><Value>\(xmlEscaped(edition))</Value></MetaData>
                            </InstallFrom>
                            <InstallTo><DiskID>0</DiskID><PartitionID>3</PartitionID></InstallTo>
                        </OSImage>
                    </ImageInstall>
                    <UserData>
                        <AcceptEula>true</AcceptEula>
                        <!-- Microsoft's public KMS client setup key for Pro (selects the edition; doesn't activate). -->
                        <ProductKey><Key>W269N-WFGWX-YVC9B-4J6C9-T83GX</Key><WillShowUI>OnError</WillShowUI></ProductKey>
                    </UserData>
        """))
            </settings>
            <settings pass="specialize">
        \(both("Microsoft-Windows-Shell-Setup", """
                    <ComputerName>\(xmlEscaped(computerName ?? "*"))</ComputerName>
                    <TimeZone>\(xmlEscaped(timeZone))</TimeZone>
        """))
        \(both("Microsoft-Windows-Deployment", """
                    <RunSynchronous>
                        <RunSynchronousCommand wcm:action="add">
                            <Order>1</Order>
                            <Path>reg add HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path>
                        </RunSynchronousCommand>
                    </RunSynchronous>
        """))
        \(both("Microsoft-Windows-Security-SPP-UX", "            <SkipAutoActivation>true</SkipAutoActivation>"))
            </settings>
            <settings pass="oobeSystem">
        \(both("Microsoft-Windows-International-Core", """
                    <InputLocale>\(input)</InputLocale>
                    <SystemLocale>\(loc)</SystemLocale>
                    <UILanguage>\(setupLanguage)</UILanguage>
                    <UserLocale>\(loc)</UserLocale>
        """))
        \(both("Microsoft-Windows-Shell-Setup", """
                    <TimeZone>\(xmlEscaped(timeZone))</TimeZone>
                    <OOBE>
                        <HideEULAPage>true</HideEULAPage>
                        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
                        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
                        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
                        <ProtectYourPC>3</ProtectYourPC>
                        <VMModeOptimizations><SkipWinREInitialization>true</SkipWinREInitialization></VMModeOptimizations>
                    </OOBE>
                    <UserAccounts>
                        <LocalAccounts>
                            <LocalAccount wcm:action="add">
                                <Name>\(user)</Name>
                                <DisplayName>\(user)</DisplayName>
                                <Group>Administrators</Group>
                                <Password><Value>\(pass)</Value><PlainText>true</PlainText></Password>
                            </LocalAccount>
                        </LocalAccounts>
                    </UserAccounts>
                    <AutoLogon>
                        <Enabled>true</Enabled>
                        <Username>\(user)</Username>
                        <Password><Value>\(pass)</Value><PlainText>true</PlainText></Password>
                        <LogonCount>9999999</LogonCount>
                    </AutoLogon>
                    <FirstLogonCommands>
                        <SynchronousCommand wcm:action="add">
                            <Order>1</Order>
                            <Description>utm-mcp setup: guest tools and settings</Description>
                            <CommandLine>\(xmlEscaped(firstLogon))</CommandLine>
                        </SynchronousCommand>
                    </FirstLogonCommands>
        """))
            </settings>
        </unattend>

        """
    }

    /// The first-sign-in script: power settings, then UTM's guest tools (and the 3D driver if
    /// asked), logging to `logPath`. Runs from the setup ISO, whatever its drive letter.
    public func firstLogonScript() -> String {
        var lines = [
            "@echo off",
            "set D=%~d0",
            "set LOG=\(Self.logPath)",
            "echo utm-mcp setup started %DATE% %TIME% from %D% > \"%LOG%\"",
            "rem Hibernation off; the display and machine never sleep, so screenshots stay live.",
            "powercfg -h off >> \"%LOG%\" 2>&1",
            "powercfg -change -monitor-timeout-ac 0 >> \"%LOG%\" 2>&1",
            "powercfg -change -standby-timeout-ac 0 >> \"%LOG%\" 2>&1",
        ]
        if gpu3D {
            lines += [
                "rem The installer only offers the 3D driver in its window, so add it the way it would (pnputil).",
                "rem Before the guest tools: swapping out a loaded display-only driver can hang Windows (UTM's notes).",
                "set GPUARCH=amd64",
                "if /i \"%PROCESSOR_ARCHITECTURE%\"==\"ARM64\" set GPUARCH=ARM64",
                "echo Installing the VirtIO GPU 3D driver (%GPUARCH%) >> \"%LOG%\"",
                "pnputil /add-driver \"%D%\\Drivers\\viogpu3d\\w11\\%GPUARCH%\\*.inf\" /install >> \"%LOG%\" 2>&1",
                "echo pnputil exit code %ERRORLEVEL% >> \"%LOG%\"",
            ]
        }
        lines += [
            "echo Installing UTM guest tools >> \"%LOG%\"",
            "start \"\" /wait \"%D%\\utm-guest-tools.exe\" /S",
            "echo guest tools exit code %ERRORLEVEL% >> \"%LOG%\"",
            "echo utm-mcp setup finished %DATE% %TIME% >> \"%LOG%\"",
        ]
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// The Windows time zone for a Mac (IANA) one, for common zones; UTC otherwise.
    public static func windowsTimeZone(for zone: TimeZone) -> String {
        let map: [String: String] = [
            "Europe/London": "GMT Standard Time", "Europe/Dublin": "GMT Standard Time", "Europe/Lisbon": "GMT Standard Time",
            "Europe/Paris": "Romance Standard Time", "Europe/Brussels": "Romance Standard Time", "Europe/Madrid": "Romance Standard Time",
            "Europe/Copenhagen": "Romance Standard Time",
            "Europe/Berlin": "W. Europe Standard Time", "Europe/Amsterdam": "W. Europe Standard Time", "Europe/Rome": "W. Europe Standard Time",
            "Europe/Stockholm": "W. Europe Standard Time", "Europe/Oslo": "W. Europe Standard Time", "Europe/Vienna": "W. Europe Standard Time",
            "Europe/Zurich": "W. Europe Standard Time",
            "Europe/Warsaw": "Central European Standard Time", "Europe/Prague": "Central Europe Standard Time", "Europe/Budapest": "Central Europe Standard Time",
            "Europe/Athens": "GTB Standard Time", "Europe/Helsinki": "FLE Standard Time", "Europe/Kiev": "FLE Standard Time", "Europe/Kyiv": "FLE Standard Time",
            "Europe/Istanbul": "Turkey Standard Time", "Europe/Moscow": "Russian Standard Time",
            "America/New_York": "Eastern Standard Time", "America/Toronto": "Eastern Standard Time", "America/Detroit": "Eastern Standard Time",
            "America/Chicago": "Central Standard Time", "America/Denver": "Mountain Standard Time", "America/Phoenix": "US Mountain Standard Time",
            "America/Los_Angeles": "Pacific Standard Time", "America/Vancouver": "Pacific Standard Time", "America/Anchorage": "Alaskan Standard Time",
            "Pacific/Honolulu": "Hawaiian Standard Time", "America/Halifax": "Atlantic Standard Time", "America/Sao_Paulo": "E. South America Standard Time",
            "America/Mexico_City": "Central Standard Time (Mexico)",
            "Asia/Tokyo": "Tokyo Standard Time", "Asia/Seoul": "Korea Standard Time", "Asia/Shanghai": "China Standard Time",
            "Asia/Hong_Kong": "China Standard Time", "Asia/Singapore": "Singapore Standard Time", "Asia/Kolkata": "India Standard Time",
            "Asia/Dubai": "Arabian Standard Time", "Asia/Jerusalem": "Israel Standard Time",
            "Australia/Sydney": "AUS Eastern Standard Time", "Australia/Melbourne": "AUS Eastern Standard Time",
            "Australia/Brisbane": "E. Australia Standard Time", "Australia/Perth": "W. Australia Standard Time",
            "Australia/Adelaide": "Cen. Australia Standard Time", "Pacific/Auckland": "New Zealand Standard Time",
            "Africa/Johannesburg": "South Africa Standard Time", "Africa/Cairo": "Egypt Standard Time", "Africa/Lagos": "W. Central Africa Standard Time",
            "UTC": "UTC", "GMT": "UTC", "Etc/UTC": "UTC",
        ]
        return map[zone.identifier] ?? "UTC"
    }

    /// The Mac's own locale as a Windows language tag (en_GB → en-GB).
    public static func macLocale() -> String {
        let id = Locale.current.identifier.split(separator: "@").first.map(String.init) ?? "en_US"
        let parts = id.split(separator: "_")
        return parts.count >= 2 ? "\(parts[0])-\(parts[1])" : "en-US"
    }
}

extension UTM {
    /// Where UTM keeps the Windows guest tools ISO it downloads.
    static let guestToolsFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Containers/com.utmapp.UTM/Data/Library/Application Support/GuestSupportTools").path

    /// The newest guest tools ISO UTM has downloaded, if any.
    static func latestGuestToolsISO() -> String? {
        let folder = URL(fileURLWithPath: guestToolsFolder)
        let isos = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]))?
            .filter { $0.pathExtension.lowercased() == "iso" } ?? []
        return isos.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }?.path
    }

    /// Runs a command-line tool on the Mac, throwing its output if it fails.
    @discardableResult
    static func tool(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        var data = Data()
        try CallContext.track(process) {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        }
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw ScriptError("\((path as NSString).lastPathComponent) \(arguments.first ?? "") failed: \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return output
    }

    /// Mounts an ISO read-only out of sight, runs `body` with its mount point, then unmounts it.
    static func withMountedISO<T>(_ iso: String, _ body: (String) throws -> T) throws -> T {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
        try tool("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noverify", "-mountpoint", mount, iso])
        defer {
            _ = try? tool("/usr/bin/hdiutil", ["detach", mount, "-force"])
            try? FileManager.default.removeItem(atPath: mount)
        }
        return try body(mount)
    }

    /// The installer language of a Windows ISO, from sources/lang.ini (en-US if it can't tell).
    public static func windowsSetupLanguage(iso: String) -> String {
        (try? withMountedISO(iso) { mount -> String? in
            guard let ini = try? String(contentsOfFile: mount + "/sources/lang.ini", encoding: .utf8) ?? String(contentsOfFile: mount + "/sources/lang.ini", encoding: .utf16) else { return nil }
            return setupLanguage(fromLangIni: ini)
        }).flatMap { $0 } ?? "en-US"
    }

    static func setupLanguage(fromLangIni ini: String) -> String? {
        var inSection = false
        for raw in ini.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inSection = line.lowercased() == "[available ui languages]"; continue }
            if inSection, let tag = line.split(separator: "=").first?.trimmingCharacters(in: .whitespaces), tag.contains("-") {
                let parts = tag.split(separator: "-")
                return parts.count == 2 ? "\(parts[0].lowercased())-\(parts[1].uppercased())" : tag
            }
        }
        return nil
    }

    /// Builds the setup ISO at `output`: UTM's guest tools plus our answer file and first-sign-in
    /// script (replacing the guest tools' own answer file).
    public static func makeWindowsSetupISO(_ setup: WindowsSetup, guestToolsISO: String, output: String) throws {
        let fm = FileManager.default
        let staging = output + ".staging"
        try? fm.removeItem(atPath: staging)
        try? fm.removeItem(atPath: output)
        defer { try? fm.removeItem(atPath: staging) }
        try withMountedISO(guestToolsISO) { mount in
            try tool("/usr/bin/ditto", [mount, staging])
        }
        try tool("/bin/chmod", ["-R", "u+w", staging])
        for name in (try fm.contentsOfDirectory(atPath: staging)) where name.lowercased() == "autounattend.xml" {
            try fm.removeItem(atPath: staging + "/" + name)
        }
        try setup.answerFile().write(toFile: staging + "/Autounattend.xml", atomically: true, encoding: .utf8)
        try setup.firstLogonScript().write(toFile: staging + "/" + WindowsSetup.scriptName, atomically: true, encoding: .utf8)
        try tool("/usr/bin/hdiutil", ["makehybrid", "-iso", "-joliet", "-default-volume-name", "UTMMCP_SETUP", "-o", output, staging])
    }

    /// Makes `vm`'s hands-off setup ISO in its bundle and puts it in its second removable drive
    /// (where the guest tools go). Downloads the guest tools first if UTM hasn't yet.
    public func attachWindowsSetup(_ setup: WindowsSetup, to vm: VirtualMachine, installer: String? = nil) throws -> String {
        try installGuestTools(vm)  // makes sure UTM has downloaded them
        guard let tools = Self.latestGuestToolsISO() else {
            throw ScriptError("UTM's guest tools ISO isn't in \(Self.guestToolsFolder).")
        }
        // Not in Data/: UTM deletes files there that no drive uses whenever it saves the VM's
        // settings, which would take this ISO before it's inserted (seen live).
        var bundle = try bundlePath(of: vm)
        if !bundle.hasSuffix("/") { bundle += "/" }
        let output = bundle + "utm-mcp-setup.iso"
        try Self.makeWindowsSetupISO(setup, guestToolsISO: tools, output: output)
        try setISO(output, of: vm, drive: 2)
        if let installer { try? Data(installer.utf8).write(to: URL(fileURLWithPath: bundle + Self.setupInstallerName)) }
        return output
    }

    /// Whether the screen shows a Windows ISO's "Press any key to boot from CD or DVD".
    static func isBootPrompt(_ lines: [String]) -> Bool {
        let text = ScreenReader.normalized(lines.joined(separator: " "))
        return text.contains("press any key") && (text.contains("cd") || text.contains("dvd") || text.contains("boot"))
    }

    /// Whether the screen shows the firmware having given up on booting: UEFI's shell, or its
    /// boot manager saying nothing could boot.
    static func isFirmwareFallback(_ lines: [String]) -> Bool {
        let text = ScreenReader.normalized(lines.joined(separator: " "))
        return text.contains("uefi interactive shell") || text.contains("shell>") || text.contains("no bootable")
            || text.contains("boot manager") || text.contains("startup.nsh")
    }

    /// Starts `vm` and boots it from its Windows ISO: text recognition is warmed up first, then the
    /// boot prompt is answered. If the prompt was missed and the firmware fell back to its shell, the
    /// VM is stopped and started once more. Returns whether the prompt was answered.
    public func startBootingFromCD(_ vm: VirtualMachine) throws -> Bool {
        ScreenReader.warmUp()
        try start(vm)
        if try pressBootKey(vm) { return true }
        let lines = (try? findText(nil, on: vm, wake: false))?.map(\.text) ?? []
        guard Self.isFirmwareFallback(lines) else { return false }
        try stop(vm, method: .force)
        _ = try wait(for: vm, status: "stopped", timeout: 60)
        try start(vm)
        return try pressBootKey(vm)
    }

    /// Answers a Windows ISO's "Press any key to boot from CD or DVD" right after start: watches
    /// the screen and presses Enter only while that prompt shows, stopping once it's gone. (Pressing
    /// blindly for a while can reach Windows Setup, where Enter presses its Cancel button: seen live.)
    /// Returns whether the prompt was seen.
    @discardableResult
    public func pressBootKey(_ vm: VirtualMachine, watchFor seconds: TimeInterval = 45) throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        var seen = false
        while Date() < end {
            let lines = (try? findText(nil, on: vm, wake: false))?.map(\.text) ?? []
            if Self.isBootPrompt(lines) {
                _ = try? runner.run(tell(vm, "input scan code vm codes {28, 156}"))
                seen = true
            } else if seen {
                return true
            }
            try CallContext.pause(0.4)
        }
        return seen
    }
}

extension UTM {
    static let setupISOName = "utm-mcp-setup.iso"
    static let setupDoneName = "utm-mcp-setup.done"
    /// Holds the path of the Windows ISO the hands-off install came from.
    static let setupInstallerName = "utm-mcp-setup.installer"

    /// Notes that a hands-off install has finished (its guest agent answered, which only happens
    /// after the first-sign-in script has installed the guest tools).
    func markSetupFinished(_ vm: VirtualMachine) {
        guard let bundle = try? bundlePath(of: vm) else { return }
        let folder = URL(fileURLWithPath: bundle)
        let hasSetupISO = FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.setupISOName).path)
        let hasSeed = ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Data").path)) ?? [])
            .contains { $0.hasPrefix(Self.seedName) }
        guard hasSetupISO || hasSeed else { return }
        FileManager.default.createFile(atPath: folder.appendingPathComponent(Self.setupDoneName).path, contents: nil)
    }

    /// After a finished hands-off install, takes the Windows ISO and the setup ISO out of the VM's
    /// removable drives (any other ISO stays) and deletes the setup ISO, so it boots straight from
    /// its disk instead of the firmware trying the installer first. Only for a stopped VM.
    /// Returns whether it did.
    @discardableResult
    public func ejectFinishedSetup(_ vm: VirtualMachine) throws -> Bool {
        guard let bundle = try? bundlePath(of: vm) else { return false }
        let folder = URL(fileURLWithPath: bundle)
        let done = folder.appendingPathComponent(Self.setupDoneName)
        guard FileManager.default.fileExists(atPath: done.path), try find(vm.id).status == "stopped" else { return false }
        let setupISO = folder.appendingPathComponent(Self.setupISOName).path
        let installerFile = folder.appendingPathComponent(Self.setupInstallerName)
        let ours = [setupISO] + ((try? String(contentsOf: installerFile, encoding: .utf8)).map { [$0] } ?? [])
        // UTM has no eject: a removable drive record without an id is a new, empty drive.
        _ = try runner.run(tell(vm, """
            set ours to {\(ours.map(appleScriptLiteral).joined(separator: ", "))}
                set c to configuration of vm
                set newDrives to {}
                repeat with d in drives of c
                    set s to ""
                    if (removable of d) then
                        try
                            set s to POSIX path of (source of d)
                        end try
                    end if
                    if (removable of d) and (ours contains s) then
                        set end of newDrives to {removable:true, interface:(interface of d)}
                    else
                        set end of newDrives to {id:(id of d)}
                    end if
                end repeat
                update configuration vm with {drives:newDrives}
            """))
        try? FileManager.default.removeItem(atPath: setupISO)
        try? FileManager.default.removeItem(at: installerFile)
        try? FileManager.default.removeItem(at: done)
        return true
    }
}
