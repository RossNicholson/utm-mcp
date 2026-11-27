import Foundation
import Testing
@testable import UTMKit

let snapshotListing = """
    ADFFDD8F-2135-4C6C-8E3E-8B5A91BCA998\tGuest tools + 3D driver\t-110\t-60\t0.0\tfalse\tfalse\t3C8C5B1F-C313-4A1C-94F8-C4E51608587F
    3C8C5B1F-C313-4A1C-94F8-C4E51608587F\tFresh install\t-398\t-398\t1.5E+9\ttrue\tfalse\t

    """

let windowsVM = VirtualMachine(id: "922E5465-E21B-4263-910C-2A6A602048D7", name: "Windows 11 Dev", status: "stopped", backend: "qemu")

@Test func parsesSnapshots() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let snaps = UTM.parseSnapshots(snapshotListing, now: now)
    #expect(snaps.count == 2)
    #expect(snaps[0].name == "Guest tools + 3D driver")
    #expect(snaps[0].created == now.addingTimeInterval(-110))
    #expect(snaps[0].modified == now.addingTimeInterval(-60))
    #expect(snaps[0].basedOn == "3C8C5B1F-C313-4A1C-94F8-C4E51608587F")
    #expect(snaps[1].sizeBytes == 1_500_000_000)
    #expect(snaps[1].includesRunningState)
    #expect(snaps[1].basedOn == nil)
}

@Test func listsSnapshotsOldestFirst() throws {
    let snaps = try UTM(runner: FakeRunner(snapshotListing)).snapshots(of: windowsVM)
    #expect(snaps.map(\.name) == ["Fresh install", "Guest tools + 3D driver"])
}

@Test func findsSnapshotByNameOrID() throws {
    #expect(try UTM(runner: FakeRunner(snapshotListing)).findSnapshot("fresh INSTALL", of: windowsVM).id == "3C8C5B1F-C313-4A1C-94F8-C4E51608587F")
    #expect(try UTM(runner: FakeRunner(snapshotListing)).findSnapshot("adffdd8f-2135-4c6c-8e3e-8b5a91bca998", of: windowsVM).name == "Guest tools + 3D driver")
}

@Test func unknownSnapshotListsTheRealOnes() {
    let error = #expect(throws: ScriptError.self) {
        try UTM(runner: FakeRunner(snapshotListing)).findSnapshot("Nope", of: windowsVM)
    }
    #expect(error?.message.contains("Fresh install") == true)
}

@Test func restoreAndDeleteAddressSnapshotByID() throws {
    let runner = FakeRunner(snapshotListing)
    let utm = UTM(runner: runner)
    let snap = try utm.findSnapshot("Fresh install", of: windowsVM)
    try utm.restore(snap, of: windowsVM)
    try utm.delete(snap, of: windowsVM)
    #expect(runner.scripts[1].contains("restore snapshot id \"3C8C5B1F-C313-4A1C-94F8-C4E51608587F\" of vm"))
    #expect(runner.scripts[2].contains("delete snapshot snapshot id \"3C8C5B1F-C313-4A1C-94F8-C4E51608587F\" of vm"))
    #expect(runner.scripts.allSatisfy { $0.contains("virtual machine id \"922E5465-E21B-4263-910C-2A6A602048D7\"") })
}

@Test func createEscapesTheNameAndReturnsTheSnapshot() throws {
    let runner = FakeRunner("3C8C5B1F-C313-4A1C-94F8-C4E51608587F", snapshotListing)
    let snap = try UTM(runner: runner).createSnapshot(of: windowsVM, named: #"Before "VS" install"#)
    #expect(runner.scripts[0].contains(#"create snapshot vm named "Before \"VS\" install""#))
    #expect(snap.name == "Fresh install")
}

/// Throws the error UTM gives when snapshotting a running VM with GPU acceleration.
struct GPUErrorRunner: ScriptRunner {
    func run(_ script: String) throws -> String {
        throw ScriptError("UTM got an error: Failed to save VM snapshot. Suspend is not supported when GPU acceleration is enabled. (-2700)")
    }
}

@Test func explainsTheGPUSnapshotLimit() {
    let error = #expect(throws: ScriptError.self) {
        try UTM(runner: GPUErrorRunner()).createSnapshot(of: windowsVM, named: "x")
    }
    #expect(error?.message.contains("Stop it with stop_vm") == true)
}
