import Foundation
import Testing
@testable import UTMKit

/// Returns canned output and records the scripts it was given.
final class FakeRunner: ScriptRunner, @unchecked Sendable {
    var outputs: [String]
    var scripts: [String] = []

    init(_ outputs: String...) { self.outputs = outputs }

    func run(_ script: String) throws -> String {
        scripts.append(script)
        return outputs.isEmpty ? "" : outputs.removeFirst()
    }
}

let listing = """
    922E5465-E21B-4263-910C-2A6A602048D7\tWindows 11 Dev\tstarted\tqemu
    11111111-2222-3333-4444-555555555555\tTahoe\tstopped\tapple

    """

@Test func parsesVMList() {
    let vms = UTM.parseList(listing)
    #expect(vms.count == 2)
    #expect(vms[0] == VirtualMachine(id: "922E5465-E21B-4263-910C-2A6A602048D7", name: "Windows 11 Dev", status: "started", backend: "qemu"))
    #expect(vms[1].backend == "apple")
}

@Test func ignoresMalformedLines() {
    #expect(UTM.parseList("junk\nmore junk\n").isEmpty)
}

@Test func findsByNameIgnoringCase() throws {
    let utm = UTM(runner: FakeRunner(listing))
    #expect(try utm.find("windows 11 dev").name == "Windows 11 Dev")
}

@Test func findsByID() throws {
    let utm = UTM(runner: FakeRunner(listing))
    #expect(try utm.find("11111111-2222-3333-4444-555555555555").name == "Tahoe")
}

@Test func unknownVMListsTheRealOnes() {
    let utm = UTM(runner: FakeRunner(listing))
    let error = #expect(throws: ScriptError.self) { try utm.find("Nope") }
    #expect(error?.message.contains("Windows 11 Dev") == true)
}

@Test func stopAddressesVMByUUIDAndMethod() throws {
    let runner = FakeRunner()
    let vm = VirtualMachine(id: "ABC", name: "x", status: "started", backend: "qemu")
    try UTM(runner: runner).stop(vm, method: .force)
    #expect(runner.scripts[0].contains("virtual machine id \"ABC\""))
    #expect(runner.scripts[0].contains("stop vm by force"))
}

@Test func escapesAppleScriptStrings() {
    #expect(appleScriptLiteral(#"a "quoted" \ name"#) == #""a \"quoted\" \\ name""#)
}

@Test func explainsAutomationPermission() {
    #expect(UTMErrors.friendly("execution error: Not authorized to send Apple events to UTM. (-1743)").contains("Privacy & Security"))
}
