import Foundation
import Testing
@testable import UTMKit

@Test func hostnamesComeFromVMNames() {
    #expect(CloudSetup.hostname(for: "Ubuntu Dev") == "ubuntu-dev")
    #expect(CloudSetup.hostname(for: "Ross's VM: test/1!") == "ross-s-vm-test-1")
    #expect(CloudSetup.hostname(for: "🚀") == "linux")
    #expect(CloudSetup.hostname(for: String(repeating: "a", count: 80)).count == 63)
}

@Test func userDataWithoutPasswordSignsInOnTheConsole() {
    let data = CloudSetup(hostname: "box").userData()
    #expect(data.hasPrefix("#cloud-config\n"))
    #expect(data.contains("lock_passwd: true"))
    #expect(data.contains("--autologin dev"))
    #expect(data.contains("packages: [\"qemu-guest-agent\"]"))
    #expect(data.contains("package_update: false"))
    #expect(data.contains("NOPASSWD:ALL"))
    #expect(!data.contains("ssh_authorized_keys"))
}

@Test func userDataWithPasswordKeysAndPackages() {
    let setup = CloudSetup(username: "ross", password: "pa\"ss", sshKeys: ["ssh-ed25519 AAAA me@mac"], hostname: "box", packages: ["git", "qemu-guest-agent"])
    let data = setup.userData()
    #expect(data.contains("plain_text_passwd: \"pa\\\"ss\""))
    #expect(!data.contains("autologin"))
    #expect(data.contains("      - \"ssh-ed25519 AAAA me@mac\""))
    #expect(data.contains("packages: [\"qemu-guest-agent\", \"git\"]"))
    #expect(data.contains("package_update: true"))
}

@Test func readsUbuntuChecksums() {
    let sums = """
        50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e *noble-server-cloudimg-arm64.img
        1111111111111111111111111111111111111111111111111111111111111111 *noble-server-cloudimg-amd64.img
        """
    #expect(UTM.checksum(for: "noble-server-cloudimg-arm64.img", in: sums) == "50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e")
    #expect(UTM.checksum(for: "missing.img", in: sums) == nil)
}

@Test func cloudVMsUseVirtIOForTheSeed() {
    let record = UTM.cloudConfigurationRecord(name: "U", memoryMiB: 4096, cpuCores: 4, image: "/c/i.img", seed: "/t/s.iso")
    #expect(record.contains("{interface:VirtIO, source:POSIX file \"/c/i.img\"}, {interface:VirtIO, source:POSIX file \"/t/s.iso\"}"))
    #expect(!record.contains("removable"))
}

@Test func seedISOIsLabelledCidata() throws {
    let iso = try UTM.makeSeedISO(CloudSetup(hostname: "box"))
    defer { try? FileManager.default.removeItem(atPath: (iso as NSString).deletingLastPathComponent) }
    let data = try Data(contentsOf: URL(fileURLWithPath: iso))
    // ISO 9660 primary volume descriptor at sector 16; volume ID at offset 40.
    let label = String(decoding: data[(16 * 2048 + 40)..<(16 * 2048 + 72)], as: UTF8.self).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{0}")))
    #expect(label.lowercased() == "cidata")
}
