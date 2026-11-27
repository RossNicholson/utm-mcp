import Foundation
import Testing
@testable import UTMKit

@Test func privateFoldersInsideAFolderAreFound() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-home-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: home + "/Library/Keychains", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: home + "/Projects", withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: home) }
    let inHome = UTM.privateFolders(inside: home, home: home)
    #expect(inHome.contains(".ssh") && inHome.contains("Library/Keychains"))
    #expect(UTM.privateFolders(inside: home + "/Library", home: home).contains("Keychains"))
    #expect(UTM.privateFolders(inside: home + "/Projects", home: home).isEmpty)
}

@Test func folderSizesCountFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-size-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: folder + "/a/b", withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    FileManager.default.createFile(atPath: folder + "/one.txt", contents: Data(count: 10))
    FileManager.default.createFile(atPath: folder + "/a/b/two.bin", contents: Data(count: 5))
    let size = UTM.folderSize(folder)
    #expect(size.files == 2 && size.bytes == 15)
}

@Test func guestPathsKnowTheirSystem() {
    #expect(UTM.isWindowsPath("C:\\Users\\dev"))
    #expect(!UTM.isWindowsPath("/home/dev"))
}
