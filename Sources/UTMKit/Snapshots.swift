import Foundation

public struct Snapshot: Equatable, Sendable, Codable {
    public let id: String
    public let name: String
    public let created: Date
    public let modified: Date
    /// Bytes on disk. UTM reports 0 for disk-only snapshots of qcow2 drives, whose data lives inside the disk image.
    public let sizeBytes: Int64
    /// Whether restoring resumes the running machine (true) or boots it from the saved disks (false).
    public let includesRunningState: Bool
    /// The data behind it has gone; it can only be deleted.
    public let dataMissing: Bool
    /// ID of the snapshot the VM was based on when this one was taken, if any.
    public let basedOn: String?

    public init(id: String, name: String, created: Date, modified: Date, sizeBytes: Int64,
                includesRunningState: Bool, dataMissing: Bool, basedOn: String?) {
        self.id = id
        self.name = name
        self.created = created
        self.modified = modified
        self.sizeBytes = sizeBytes
        self.includesRunningState = includesRunningState
        self.dataMissing = dataMissing
        self.basedOn = basedOn
    }
}

extension UTM {
    /// Snapshots of a VM, oldest first.
    public func snapshots(of vm: VirtualMachine) throws -> [Snapshot] {
        // Dates go out as seconds relative to "now" so the output doesn't depend on the Mac's date format.
        let output = try runner.run(tell(vm, """
            set out to ""
                set now to current date
                repeat with s in snapshots of vm
                    set out to out & (id of s) & tab & (name of s) & tab & (((creation date of s) - now) as text) & tab & (((modification date of s) - now) as text) & tab & ((size of s) as text) & tab & ((includes running state of s) as text) & tab & ((data missing of s) as text) & tab & (based on of s) & linefeed
                end repeat
                return out
            """))
        return Self.parseSnapshots(output, now: Date()).sorted { $0.created < $1.created }
    }

    static func parseSnapshots(_ output: String, now: Date) -> [Snapshot] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 8,
                  let created = Double(p[2]), let modified = Double(p[3]),
                  let size = Double(p[4].replacingOccurrences(of: ",", with: "."))
            else { return nil }
            return Snapshot(
                id: p[0], name: p[1],
                created: now.addingTimeInterval(created),
                modified: now.addingTimeInterval(modified),
                sizeBytes: Int64(size),
                includesRunningState: p[5] == "true",
                dataMissing: p[6] == "true",
                basedOn: p[7].isEmpty ? nil : p[7]
            )
        }
    }

    /// Finds a snapshot by UUID or by name (case-insensitive). Errors list the snapshots that do exist.
    public func findSnapshot(_ nameOrID: String, of vm: VirtualMachine) throws -> Snapshot {
        let all = try snapshots(of: vm)
        if let match = all.first(where: { $0.id.caseInsensitiveCompare(nameOrID) == .orderedSame }) {
            return match
        }
        let byName = all.filter { $0.name.caseInsensitiveCompare(nameOrID) == .orderedSame }
        if byName.count == 1 { return byName[0] }
        if byName.count > 1 {
            throw ScriptError("\(vm.name) has more than one snapshot named \"\(nameOrID)\". Use its id instead: \(byName.map(\.id).joined(separator: ", "))")
        }
        let known = all.isEmpty
            ? "\(vm.name) has no snapshots."
            : "Snapshots of \(vm.name): " + all.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
        throw ScriptError("No snapshot called \"\(nameOrID)\". \(known)")
    }

    /// Saves the VM's current state. Returns the new snapshot.
    @discardableResult
    public func createSnapshot(of vm: VirtualMachine, named name: String? = nil) throws -> Snapshot {
        if let name { try Self.checkName(name, what: "snapshot name", isPath: false) }
        let named = name.map { " named \(appleScriptLiteral($0))" } ?? ""
        let id: String
        do {
            id = try runner.run(tell(vm, """
                with timeout of 1800 seconds
                        return id of (create snapshot vm\(named))
                    end timeout
                """))
        } catch let error as ScriptError where error.message.contains("GPU acceleration") {
            throw ScriptError("\(vm.name) uses GPU acceleration, so UTM can only snapshot it while it's stopped. Stop it with stop_vm, then try again. (\(error.message))")
        } catch let error as ScriptError where error.message.contains("NVMe") {
            throw ScriptError("\(vm.name) has an NVMe disk, so UTM can only snapshot it while it's stopped. Stop it with stop_vm, then try again (start_sandbox does this by itself). (\(error.message))")
        }
        return try findSnapshot(id, of: vm)
    }

    /// Replaces the VM's current state with the snapshot. Anything since then that isn't in another snapshot is lost.
    public func restore(_ snapshot: Snapshot, of vm: VirtualMachine) throws {
        _ = try runner.run(tell(vm, """
            with timeout of 1800 seconds
                    restore \(snapshotReference(snapshot))
                end timeout
            """))
    }

    /// Deletes the snapshot and its data.
    public func delete(_ snapshot: Snapshot, of vm: VirtualMachine) throws {
        _ = try runner.run(tell(vm, "delete snapshot \(snapshotReference(snapshot))"))
    }

    /// Renames the snapshot. UTM appends a number if the name is taken. Returns the name it ended up with.
    public func rename(_ snapshot: Snapshot, of vm: VirtualMachine, to name: String) throws -> String {
        try Self.checkName(name, what: "snapshot name", isPath: false)
        return try runner.run(tell(vm, """
            set name of \(snapshotReference(snapshot)) to \(appleScriptLiteral(name))
                return name of \(snapshotReference(snapshot))
            """))
    }

    /// Replaces what the snapshot holds with the VM's current state, keeping its name.
    public func overwrite(_ snapshot: Snapshot, of vm: VirtualMachine) throws {
        do {
            _ = try runner.run(tell(vm, """
                with timeout of 1800 seconds
                        overwrite \(snapshotReference(snapshot))
                    end timeout
                """))
        } catch let error as ScriptError where error.message.contains("GPU acceleration") {
            throw ScriptError("\(vm.name) uses GPU acceleration, so UTM can only snapshot it while it's stopped. Stop it with stop_vm, then try again. (\(error.message))")
        }
    }

    func snapshotReference(_ snapshot: Snapshot) -> String {
        "snapshot id \(appleScriptLiteral(snapshot.id)) of vm"
    }
}
