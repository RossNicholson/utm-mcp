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

@Test func checksumsInEveryFormat() {
    let debian = "3942cc527cb142f1cd8f5382b6411e9fe5e8f06b8f33cc2800faef9dff658fbdec4f0ac395a4eae02e8e1706f9dd71224ebbee8d5c5f763773d39e75a1321d81  debian-13-genericcloud-arm64.qcow2"
    #expect(UTM.checksum(for: "debian-13-genericcloud-arm64.qcow2", in: debian)?.count == 128)
    let fedora = """
        -----BEGIN PGP SIGNED MESSAGE-----
        # Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2: 596705280 bytes
        SHA256 (Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2) = 1632acc8bc14d45b6c9596a0acc71b070d3748d1abdcf1a519be5c983bb0286c
        """
    #expect(UTM.checksum(for: "Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2", in: fedora) == "1632acc8bc14d45b6c9596a0acc71b070d3748d1abdcf1a519be5c983bb0286c")
    #expect(UTM.checksum(for: "Fedora-Cloud-Base-Generic-45-1.4.aarch64", in: fedora) == nil)
}

@Test func eachDistributionGetsItsOwnSetup() {
    let fedora = CloudSetup(hostname: "f", distro: .fedora).userData()
    #expect(fedora.contains("groups: [wheel, adm]") && fedora.contains("package_update: true"))
    #expect(fedora.contains("chcon -t bin_t /usr/bin/qemu-ga") && fedora.contains("FILTER_RPC_ARGS"))
    let debian = CloudSetup(hostname: "d", distro: .debian).userData()
    #expect(debian.contains("groups: [sudo, adm]") && debian.contains("package_update: true") && !debian.contains("setsebool"))
    #expect(CloudSetup(hostname: "u").userData().contains("package_update: false"))
}

@Test func knownSourcesForUbuntuAndDebian() throws {
    let utm = UTM(runner: FakeRunner())
    let debian = try utm.cloudSource(.debian, release: nil)
    #expect(debian.imageURL == "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-arm64.qcow2" && debian.shaBits == 512)
    #expect(try utm.cloudSource(.ubuntu, release: "22.04").imageName == "jammy-server-cloudimg-arm64.img")
    #expect(throws: ScriptError.self) { try utm.cloudSource(.debian, release: "11") }
}
