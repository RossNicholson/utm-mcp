import Foundation
import Testing
@testable import UTMKit

@Test func windowsRecordMatchesUTMsWizard() {
    let record = UTM.configurationRecord(for: NewVM(name: "Win \"11\"", os: .windows11, iso: nil, memoryMiB: 8192, cpuCores: 6, diskGiB: 128))
    #expect(record.contains(#"name:"Win \"11\"""#))
    #expect(record.contains("tpm:true"))
    #expect(record.contains("rtc local time:true"))
    #expect(record.contains("{guest size:131072, interface:NVMe}"))
    #expect(record.contains("virtio-ramfb-gl"))
    // two empty removable drives: one for the ISO, one for the guest tools
    #expect(record.components(separatedBy: "{removable:true, interface:USB}").count == 3)
}

@Test func emulatedArchitectureTurnsOffTheHypervisor() {
    let record = UTM.configurationRecord(for: NewVM(name: "x", os: .linux, iso: nil, memoryMiB: 2048, cpuCores: 2, diskGiB: 20, architecture: "x86_64"))
    #expect(record.contains("hypervisor:false"))
}

@Test func refusesToDeleteARunningVM() {
    let runner = FakeRunner()
    let running = VirtualMachine(id: "A", name: "Busy", status: "started", backend: "qemu")
    #expect(throws: ScriptError.self) { try UTM(runner: runner).deleteVM(running) }
    #expect(runner.scripts.isEmpty)
}

@Test func refusesToMoveOrCloneARunningVM() {
    let running = VirtualMachine(id: "A", name: "Busy", status: "started", backend: "qemu")
    #expect(throws: ScriptError.self) { try UTM(runner: FakeRunner()).move(running, toFolder: "/tmp") }
    #expect(throws: ScriptError.self) { try UTM(runner: FakeRunner()).clone(running, as: "Copy") }
}

@Test func randomMACIsLocallyAdministeredUnicast() {
    for _ in 0..<50 {
        let mac = UTM.randomMAC()
        let first = UInt8(mac.prefix(2), radix: 16)!
        #expect(first & 0x02 == 0x02)
        #expect(first & 0x01 == 0)
        #expect(mac.split(separator: ":").count == 6)
    }
}

@Test func independentCopyGetsNewIdentity() throws {
    let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-test-\(UUID().uuidString).utm")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bundle) }
    let original: [String: Any] = [
        "Information": ["UUID": "OLD", "Name": "Old"],
        "Network": [["MacAddress": "AA:AA:AA:AA:AA:AA", "Mode": "Shared"]],
        "System": ["MemorySize": 4096],
    ]
    try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0)
        .write(to: bundle.appendingPathComponent("config.plist"))
    let id = try UTM.makeIndependentCopy(atBundle: bundle.path, name: "New")
    let data = try Data(contentsOf: bundle.appendingPathComponent("config.plist"))
    let config = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    let info = config["Information"] as! [String: Any]
    #expect(info["UUID"] as? String == id)
    #expect(info["Name"] as? String == "New")
    #expect((config["Network"] as! [[String: Any]])[0]["MacAddress"] as? String != "AA:AA:AA:AA:AA:AA")
    #expect((config["System"] as! [String: Any])["MemorySize"] as? Int == 4096)
}

@Test func insertingAnISOListsEveryDriveByID() throws {
    let iso = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-\(UUID().uuidString).iso")
    FileManager.default.createFile(atPath: iso.path, contents: Data())
    defer { try? FileManager.default.removeItem(at: iso) }
    let runner = FakeRunner("ok")
    try UTM(runner: runner).setISO(iso.path, of: windowsVM)
    #expect(runner.scripts[0].contains("set end of newDrives to {id:(id of d)}"))
    #expect(runner.scripts[0].contains("update configuration vm with {drives:newDrives}"))
}

@Test func readsQcow2Sizes() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("disk-\(UUID()).qcow2")
    defer { try? FileManager.default.removeItem(at: file) }
    var header = Data([0x51, 0x46, 0x49, 0xFB]) + Data(repeating: 0, count: 20)
    let size: UInt64 = 32 * 1_073_741_824
    header += withUnsafeBytes(of: size.bigEndian) { Data($0) }
    try header.write(to: file)
    #expect(UTM.qcow2Size(atPath: file.path) == Int64(size))
    try Data("not a disk at all, just some text".utf8).write(to: file)
    #expect(UTM.qcow2Size(atPath: file.path) == nil)
}
