import Foundation
import Testing
@testable import UTMKit

let ukSetup = WindowsSetup(username: "dev", password: nil, locale: "en-GB", timeZone: "GMT Standard Time")

@Test func answerFileIsWellFormedXMLWithTheSettings() throws {
    let xml = ukSetup.answerFile()
    let doc = try XMLDocument(xmlString: xml)
    func values(_ name: String) throws -> [String] {
        try doc.nodes(forXPath: "//*[local-name()='\(name)']").compactMap(\.stringValue)
    }
    #expect(try values("Name") == ["dev", "dev"])                 // arm64 + amd64
    #expect(try values("InputLocale").allSatisfy { $0 == "en-GB" })
    #expect(try values("TimeZone").contains("GMT Standard Time"))
    #expect(try values("Value").contains("Windows 11 Pro"))
    #expect(try values("HideOnlineAccountScreens") == ["true", "true"])
    #expect(try values("CommandLine").first?.contains("utm-mcp-setup.cmd") == true)
    #expect(try values("UILanguage").allSatisfy { $0 == "en-US" })
    // Each pass has a component per architecture
    #expect(try doc.nodes(forXPath: "//*[local-name()='component'][@processorArchitecture='arm64']").count
            == doc.nodes(forXPath: "//*[local-name()='component'][@processorArchitecture='amd64']").count)
}

@Test func answerFileEscapesWhatPeopleType() throws {
    var setup = ukSetup
    setup.username = "Ross & <Co>"
    setup.password = "p\"<&>"
    let doc = try XMLDocument(xmlString: setup.answerFile())
    let names = try doc.nodes(forXPath: "//*[local-name()='LocalAccount']/*[local-name()='Name']").compactMap(\.stringValue)
    #expect(names.first == "Ross & <Co>")
    let passwords = try doc.nodes(forXPath: "//*[local-name()='LocalAccount']//*[local-name()='Value']").compactMap(\.stringValue)
    #expect(passwords.first == "p\"<&>")
}

@Test func firstLogonScriptInstallsGuestToolsAndOptionally3D() {
    let plain = ukSetup.firstLogonScript()
    #expect(plain.contains("\"%D%\\utm-guest-tools.exe\" /S"))
    #expect(plain.contains("powercfg -change -monitor-timeout-ac 0"))
    #expect(!plain.contains("viogpu3d"))
    #expect(plain.contains("\r\n"), "cmd scripts want CRLF")
    var gpu = ukSetup
    gpu.gpu3D = true
    #expect(gpu.firstLogonScript().contains("pnputil /add-driver \"%D%\\Drivers\\viogpu3d\\w11\\%GPUARCH%\\*.inf\" /install"))
}

@Test func readsTheSetupLanguageFromLangIni() {
    #expect(UTM.setupLanguage(fromLangIni: "[Available UI Languages]\r\nen-us = 3\r\n\r\n[Fallback Languages]\r\nen-us = en-us\r\n") == "en-US")
    #expect(UTM.setupLanguage(fromLangIni: "[Fallback Languages]\nde-de = de-de\n") == nil)
}

@Test func mapsMacTimeZones() {
    #expect(WindowsSetup.windowsTimeZone(for: TimeZone(identifier: "Europe/London")!) == "GMT Standard Time")
    #expect(WindowsSetup.windowsTimeZone(for: TimeZone(identifier: "America/Los_Angeles")!) == "Pacific Standard Time")
    #expect(WindowsSetup.windowsTimeZone(for: TimeZone(identifier: "Antarctica/Troll")!) == "UTC")
}

@Test func buildsTheSetupISOFromTheGuestTools() throws {
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("utm-mcp-iso-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: work) }
    // A stand-in for UTM's guest tools ISO, with its own answer file to be replaced
    try fm.createDirectory(atPath: work + "/tools/Drivers/viogpu3d", withIntermediateDirectories: true)
    try "exe".write(toFile: work + "/tools/utm-guest-tools.exe", atomically: true, encoding: .utf8)
    try "theirs".write(toFile: work + "/tools/Autounattend.xml", atomically: true, encoding: .utf8)
    try UTM.tool("/usr/bin/hdiutil", ["makehybrid", "-iso", "-joliet", "-o", work + "/tools.iso", work + "/tools"])

    try UTM.makeWindowsSetupISO(ukSetup, guestToolsISO: work + "/tools.iso", output: work + "/setup.iso")
    #expect(!fm.fileExists(atPath: work + "/setup.iso.staging"), "staging is cleaned up")
    try UTM.withMountedISO(work + "/setup.iso") { mount in
        let files = try fm.contentsOfDirectory(atPath: mount)
        #expect(files.contains("utm-guest-tools.exe"))
        #expect(files.contains(WindowsSetup.scriptName))
        #expect(files.contains("Drivers"))
        let answer = try String(contentsOfFile: mount + "/Autounattend.xml", encoding: .utf8)
        #expect(answer.contains("Made by utm-mcp"))
        #expect(files.filter { $0.lowercased() == "autounattend.xml" }.count == 1)
    }
}

@Test func threeDDriverGoesInBeforeTheGuestTools() {
    var gpu = ukSetup
    gpu.gpu3D = true
    let script = gpu.firstLogonScript()
    let driver = script.range(of: "pnputil /add-driver")!.lowerBound
    let tools = script.range(of: "utm-guest-tools.exe\" /S")!.lowerBound
    #expect(driver < tools)
}

@Test func recognisesTheBootPrompt() {
    #expect(UTM.isBootPrompt(["Press any key to boot from CD or DVD....."]))
    #expect(UTM.isBootPrompt(["Press any key to boot", "from CD or DVD"]))
    #expect(!UTM.isBootPrompt(["Installing Windows 11", "Cancel"]))
    #expect(!UTM.isBootPrompt([]))
}

@Test func recognisesTheFirmwareGivingUp() {
    #expect(UTM.isFirmwareFallback(["UEFI Interactive Shell v2.2", "EDK II", "Shell> _"]))
    #expect(UTM.isFirmwareFallback(["Press ESC in 1 seconds to skip startup.nsh or any other key to continue."]))
    #expect(!UTM.isFirmwareFallback(["Installing Windows 11", "Cancel"]))
}

@Test func warmingUpVisionDoesntThrowOrHang() async throws {
    try await offPool { ScreenReader.warmUp() }
}
