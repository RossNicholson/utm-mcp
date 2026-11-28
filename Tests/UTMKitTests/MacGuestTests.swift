import Foundation
import Testing
@testable import UTMKit

/// `sh -n` on a script: nil if it parses, else the error.
private func syntaxError(_ script: String) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-n"]
    let input = Pipe(), error = Pipe()
    process.standardInput = input
    process.standardError = error
    try? process.run()
    input.fileHandleForWriting.write(Data(script.utf8))
    try? input.fileHandleForWriting.close()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? nil : String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}

@Test func macScriptsParse() {
    #expect(syntaxError(UTM.macLauncherScript) == nil)
    #expect(syntaxError(UTM.macWaiterScript(limit: 60_000)) == nil)
    #expect(syntaxError(UTM.macWriteScript) == nil)
    #expect(syntaxError(UTM.macInstallScript(path: "/var/tmp/it's an app.dmg", timeout: 900, deleteAfter: true)) == nil)
    #expect(syntaxError(UTM.macDiagnosticsScript(folder: "/tmp/utm-mcp-diagnostics-x", hours: 24, dumps: true)) == nil)
}

@Test func rootCommandCarriesScriptAndArgumentsSafely() throws {
    let command = UTM.rootCommand("printf '%s|' \"$@\"", arguments: ["a b", "it's", "$HOME"])
    #expect(command.hasPrefix("sudo -n /bin/sh -c "))
    // Run it here without sudo, as the guest's login shell would.
    let plain = UTM.rootCommand("printf '%s|' \"$@\"", arguments: ["a b", "it's", "$HOME"], asRoot: false)
    let out = try UTM.tool("/bin/zsh", ["-c", plain])
    #expect(out == "a b|it's|$HOME|")
}

@Test func leasesMatchMACsWithoutLeadingZeros() {
    let leases = """
        {
        \tname=old
        \tip_address=192.168.64.3
        \thw_address=1,92:b1:3a:74:a0:61
        \tidentifier=1,92:b1:3a:74:a0:61
        \tlease=0x6a1b0000
        }
        {
        \tname=Mac
        \tip_address=192.168.64.7
        \thw_address=1,92:b1:3a:74:a0:61
        \tidentifier=1,92:b1:3a:74:a0:61
        \tlease=0x6a1c0000
        }
        {
        \tname=other
        \tip_address=192.168.64.9
        \thw_address=1,2:a:b:c:d:e
        \tlease=0x6a1d0000
        }
        """
    #expect(UTM.leasedAddresses(for: ["92:B1:3A:74:A0:61"], leases: leases) == ["192.168.64.7", "192.168.64.3"])
    #expect(UTM.leasedAddresses(for: ["02:0A:0B:0C:0D:0E"], leases: leases) == ["192.168.64.9"])
    #expect(UTM.leasedAddresses(for: ["aa:bb:cc:dd:ee:ff"], leases: leases).isEmpty)
}

@Test func catalogGivesVirtualMacImagesWithChecksums() throws {
    let catalog = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>MobileDeviceSoftwareVersionsByVersion</key><dict><key>1</key><dict>
        <key>MobileDeviceSoftwareVersions</key><dict>
          <key>VirtualMac2,1</key><dict>
            <key>26B131</key><dict><key>Restore</key><dict><key>BuildVersion</key><string>26B131</string>
              <key>FirmwareURL</key><string>https://example.com/UniversalMac_27.2.1_26B131_Restore.ipsw</string><key>ProductVersion</key><string>27.2.1</string></dict></dict>
            <key>25E100</key><dict><key>Restore</key><dict><key>BuildVersion</key><string>25E100</string>
              <key>FirmwareURL</key><string>https://example.com/UniversalMac_26.4_25E100_Restore.ipsw</string><key>ProductVersion</key><string>26.4</string></dict></dict>
          </dict>
          <key>Macmini9,1</key><dict>
            <key>26B131</key><dict><key>Restore</key><dict><key>FirmwareSHA1</key><string>834E8FD6D68520B2CABF0DC66CEA28C2FC1462DF</string>
              <key>FirmwareURL</key><string>https://example.com/UniversalMac_27.2.1_26B131_Restore.ipsw</string></dict></dict>
            <key>99A1</key><dict><key>Restore</key><dict><key>FirmwareURL</key><string>https://example.com/Only_for_real_Macs.ipsw</string><key>ProductVersion</key><string>28.0</string></dict></dict>
          </dict>
        </dict></dict></dict></dict></plist>
        """
    let images = try UTM.macOSImages(inCatalog: Data(catalog.utf8))
    #expect(images.map(\.version) == ["27.2.1", "26.4"])
    #expect(images[0].sha1 == "834e8fd6d68520b2cabf0dc66cea28c2fc1462df")
    #expect(images[0].fileName == "UniversalMac_27.2.1_26B131_Restore.ipsw")
    #expect(images[1].sha1 == nil)
}

@Test func macUsernamesAreChecked() throws {
    try MacOSSetup.checkUsername("dev")
    try MacOSSetup.checkUsername("ross.n")
    #expect(throws: ScriptError.self) { try MacOSSetup.checkUsername("Ross") }
    #expect(throws: ScriptError.self) { try MacOSSetup.checkUsername("root") }
    #expect(throws: ScriptError.self) { try MacOSSetup.checkUsername("a b") }
    let password = MacOSSetup.randomPassword()
    #expect(password.count == 14 && password.allSatisfy { $0.isLetter || $0.isNumber })
}

@Test func macConfigurationRecordNamesTheImage() {
    let record = UTM.macConfigurationRecord(name: "Mac \"Dev\"", memoryMiB: 8192, cpuCores: 4, diskGiB: 80, ipsw: "/Volumes/t7/macOS.ipsw")
    #expect(record.contains("os:macOS"))
    #expect(record.contains("guest size:81920"))
    #expect(record.contains("name:\"Mac \\\"Dev\\\"\""))
    #expect(record.contains("macRecoveryIpsw:(POSIX file \"/Volumes/t7/macOS.ipsw\")"))
}

@Test func macKeyboardLayoutNames() {
    #expect(UTM.layout(forMacName: "British") == .gb)
    #expect(UTM.layout(forMacName: "U.S.") == .us)
    #expect(UTM.layout(forMacName: "ABC") == .us)
    #expect(UTM.layout(forMacName: "German") == nil)
}

@Test func macShareScriptsParseAndNameTheRights() {
    #expect(syntaxError(UTM.macShareScript) == nil)
    #expect(syntaxError(UTM.macUnshareScript) == nil)
    #expect(UTM.macShareScript.contains("allow $rights"))
    #expect(UTM.macShareScript.contains("rights=\"list,add_file"))
    #expect(UTM.macUnshareScript.contains("allow list,add_file"))
    #expect(UTM.refusedMacShareReason("/") != nil)
    #expect(UTM.refusedMacShareReason("/Users/dev") != nil)
    #expect(UTM.refusedMacShareReason("/System/Library") != nil)
    #expect(UTM.refusedMacShareReason("relative") != nil)
    #expect(UTM.refusedMacShareReason("/Users/dev/Desktop/Share") != nil)
    #expect(UTM.refusedMacShareReason("/Users/dev/Documents/x") != nil)
    #expect(UTM.refusedMacShareReason("/Users/dev/Share") == nil)
    #expect(UTM.refusedMacShareReason("/Users/Shared/utm-mcp") == nil)
}

@Test func helperScriptsParse() {
    #expect(syntaxError(UTM.helperInstallScript) == nil)
    #expect(syntaxError(UTM.helperRequestScript) == nil)
    #expect(UTM.helperInstallScript.contains("LimitLoadToSessionType"))
}

@Test func helperInfoPlistMatchesThePackagingCopy() throws {
    let packaging = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("packaging/helper/Info.plist")
    let file = try String(contentsOf: packaging, encoding: .utf8)
    #expect(file.trimmingCharacters(in: .whitespacesAndNewlines) == UTM.helperInfoPlist.trimmingCharacters(in: .whitespacesAndNewlines))
    let plist = try PropertyListSerialization.propertyList(from: Data(file.utf8), format: nil) as? [String: Any]
    #expect(plist?["CFBundleIdentifier"] as? String == UTM.helperIdentifier)
    #expect(plist?["CFBundleExecutable"] as? String == "utm-mcp-helper")
    #expect(plist?["LSUIElement"] as? Bool == true)
}
