import Foundation

/// What a clone cost. On APFS, a copy within one volume is a clone: the files share their blocks
/// with the original until either changes them, so even a 38 GB VM copies in a second and takes
/// almost no space (measured: 1 s, 0 MB; then 1.1 GB after writing 1 GB in the copy). It doesn't
/// depend on the original afterwards, unlike a qcow2 linked clone. Across volumes it's a full copy.
public struct CloneResult: Sendable {
    public let vm: VirtualMachine
    public let path: String
    public let seconds: Int
    /// Made as an APFS clone (same APFS volume as the original).
    public let copyOnWrite: Bool
    /// The original bundle's size on disk, in bytes.
    public let size: Int64
}

public enum Volumes {
    static func statfsOf(_ path: String) -> statfs? {
        var s = statfs()
        return statfs(path, &s) == 0 ? s : nil
    }

    static func fileSystemType(of path: String) -> String? {
        guard var s = statfsOf(path) else { return nil }
        return withUnsafeBytes(of: &s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Whether two paths are on the same APFS volume, so a copy between them is a clone.
    static func sameAPFSVolume(_ a: String, _ b: String) -> Bool {
        guard let sa = statfsOf(a), let sb = statfsOf(b), fileSystemType(of: a) == "apfs" else { return false }
        return sa.f_fsid.val.0 == sb.f_fsid.val.0 && sa.f_fsid.val.1 == sb.f_fsid.val.1
    }

    static func freeSpace(at path: String) -> Int64? {
        let url = URL(fileURLWithPath: path)
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage, free > 0 { return free }
        guard let s = statfsOf(path) else { return nil }
        return Int64(s.f_bavail) * Int64(s.f_bsize)
    }

    /// Bytes a folder takes on disk.
    static func allocatedSize(of folder: String) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    public static func gigabytes(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000
        return gb >= 10 ? String(format: "%.0f GB", gb) : String(format: "%.1f GB", gb)
    }
}
