import Foundation
import Testing
@testable import UTMKit

@Test func shareNamesComeFromTheVMName() {
    #expect(UTM.shareName(for: windowsVM) == "Windows 11 Dev")
    let odd = VirtualMachine(id: "X", name: "Ross's VM: test/1", status: "started", backend: "qemu")
    #expect(UTM.shareName(for: odd) == "Ross-s VM- test-1")
}

@Test func sharePasswordsAreRandomLettersAndDigits() {
    let a = UTM.sharePassword(), b = UTM.sharePassword()
    #expect(a.count == 24 && a != b)
    #expect(a.allSatisfy { $0.isLetter || $0.isNumber })
}

@Test func shareScriptQuotesAndLimitsTheFirewall() {
    let script = UTM.shareScript(folder: "C:\\Bob's files", share: "Windows 11 Dev", password: "abc")
    #expect(script.contains("$folder = 'C:\\Bob''s files'"))
    #expect(script.contains("-RemoteAddress LocalSubnet"))
    #expect(script.contains("ConvertTo-SecureString 'abc'"))
    #expect(script.contains("SpecialAccounts\\UserList"))
}

@Test func unshareKeepsTheFiles() {
    let script = UTM.unshareScript(share: "Windows 11 Dev")
    #expect(script.contains("Remove-SmbShare -Name $share"))
    #expect(!script.contains("Remove-Item "))  // Remove-ItemProperty is fine
}

@Test func recognisesItsMounts() {
    let from = "//utm-mcp-share@192.168.64.2/Windows%2011%20Dev"
    #expect(UTM.mountedFrom(from, matches: "Windows 11 Dev", at: "192.168.64.2"))
    #expect(UTM.mountedFrom(from, matches: "windows 11 dev", at: nil))
    #expect(!UTM.mountedFrom(from, matches: "Windows 11 Dev", at: "192.168.64.9"))
    #expect(!UTM.mountedFrom(from, matches: "Other", at: nil))
}

@Test func findsNothingMountedForAnUnknownShare() {
    #expect(UTM.mountPoint(of: "no such share \(UUID())") == nil)
}

@Test func clonesOnOneAPFSVolumeAreCopyOnWrite() {
    let temp = FileManager.default.temporaryDirectory.path
    #expect(Volumes.fileSystemType(of: temp) == "apfs")
    #expect(Volumes.sameAPFSVolume(temp, NSHomeDirectory()) == (Volumes.statfsOf(temp)?.f_fsid.val.0 == Volumes.statfsOf(NSHomeDirectory())?.f_fsid.val.0))
    #expect(Volumes.sameAPFSVolume(temp, temp))
    #expect(!Volumes.sameAPFSVolume(temp, "/dev"))  // devfs
}

@Test func sizesReadPlainly() {
    #expect(Volumes.gigabytes(38_400_000_000) == "38 GB")
    #expect(Volumes.gigabytes(1_150_000_000) == "1.1 GB")
}

@Test func riskyFoldersAreNotShared() {
    for folder in ["C:\\", "c:", "D:\\", "C:\\Windows", "C:\\Windows\\System32", "C:\\Program Files\\App", "C:\\Users", "C:\\Users\\dev", "c:/users/dev/", "\\\\server\\share"] {
        #expect(UTM.refusedShareReason(folder) != nil, "\(folder)")
    }
    for folder in ["C:\\Shared", "C:\\Users\\dev\\Desktop\\Builds", "D:\\Data"] {
        #expect(UTM.refusedShareReason(folder) == nil, "\(folder)")
    }
}

@Test func shareGrantsOnlyItsAccountAndUnshareTakesItBack() {
    let share = UTM.shareScript(folder: "C:\\Shared", share: "VM", password: "p")
    #expect(!share.contains("'Users'"))
    #expect(share.contains("-FullAccess $user |"))
    let unshare = UTM.unshareScript(share: "VM")
    #expect(unshare.contains("RemoveAccessRuleSpecific"))
}
