import Foundation

/// How a shut-down went.
public struct ShutDownOutcome: Sendable {
    public let status: String
    /// What it took, e.g. "power button sent twice: the first went unanswered".
    public let how: [String]
    public var stopped: Bool { status == "stopped" }
}

extension UTM {
    /// Stops `vm` and waits up to `wait` seconds. With `request`, an unanswered power button is
    /// pressed again after 15 s, and after 30 s the guest is asked through its guest agent.
    public func shutDown(_ vm: VirtualMachine, method: StopMethod, wait: TimeInterval) throws -> ShutDownOutcome {
        try stop(vm, method: method)
        if wait == 0 { return ShutDownOutcome(status: try find(vm.id).status, how: []) }
        var now = try self.wait(for: vm, status: "stopped", timeout: method == .request ? min(wait, 15) : wait)
        var how: [String] = []
        if method == .request && now.status != "started" && now.status != "stopped" && wait > 15 {
            // Already on its way down: wait for the rest of the time.
            now = try self.wait(for: vm, status: "stopped", timeout: wait - 15)
        } else if method == .request && now.status == "started" && wait > 15 {
            // An idle guest often takes the first ACPI power button press as "wake the display"
            // (Windows does, seen live), so ask once more.
            try stop(vm, method: .request)
            how.append("power button sent twice: the first went unanswered")
            now = try self.wait(for: vm, status: "stopped", timeout: min(wait - 15, 15))
            // Windows sometimes ignores the power button altogether (seen live, twice in a row):
            // ask the guest itself to shut down, as its Shut down command would.
            if now.status == "started" && wait > 30 {
                if try requestGuestShutdown(vm) {
                    how = ["the guest ignored the power button, so it was asked to shut down through its guest agent"]
                }
                now = try self.wait(for: vm, status: "stopped", timeout: wait - 30)
            } else if now.status != "stopped" && wait > 30 {
                now = try self.wait(for: vm, status: "stopped", timeout: wait - 30)
            }
        }
        return ShutDownOutcome(status: now.status, how: how)
    }
}

/// A sandbox is a snapshot with this name prefix: start_sandbox takes it, end_sandbox rolls back
/// to it and deletes it. Kept in UTM, so it survives utm-mcp restarting.
public enum Sandbox {
    public static let prefix = "utm-mcp sandbox"

    static func snapshotName(label: String?) -> String {
        // Tabs and new lines would split the snapshot list read back from UTM.
        let flat = label.map { String($0.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }) }
        guard let label = flat?.trimmingCharacters(in: .whitespaces), !label.isEmpty else { return prefix }
        return "\(prefix): \(label.prefix(150))"
    }
}

public struct SandboxStarted: Sendable {
    public let snapshot: Snapshot
    /// The VM had to be shut down for the snapshot (GPU acceleration) and was started again.
    public let restarted: Bool
    public let notes: [String]
}

public struct SandboxEnded: Sendable {
    public let snapshot: Snapshot
    public let kept: Bool
    public let status: String
    public let notes: [String]
}

extension UTM {
    /// Whether UTM refused a running snapshot because of the VM's hardware: GPU acceleration, or an
    /// NVMe disk ("Suspend is not supported when an emulated NVMe device is active", seen live;
    /// every Windows 11 VM UTM's wizard or create_vm makes has one).
    static func needsStoppedSnapshot(_ error: ScriptError) -> Bool {
        error.message.contains("GPU acceleration") || error.message.contains("NVMe")
            || error.message.contains("does not support snapshots")
    }

    /// The sandbox `vm` is in, if any.
    public func activeSandbox(of vm: VirtualMachine) throws -> Snapshot? {
        try snapshots(of: vm).last { $0.name.hasPrefix(Sandbox.prefix) }
    }

    /// Takes the sandbox snapshot. A running VM with GPU acceleration can't be snapshotted, so it
    /// is shut down, snapshotted and started again (waiting up to `agentTimeout` for its agent).
    public func startSandbox(_ vm: VirtualMachine, label: String?, agentTimeout: TimeInterval = 900) throws -> SandboxStarted {
        if let open = try activeSandbox(of: vm) {
            throw ScriptError("\(vm.name) is already in a sandbox (snapshot \"\(open.name)\", taken \(open.created.formatted(date: .abbreviated, time: .shortened))). end_sandbox it first: keep true to keep the changes, or leave keep out to roll them back.")
        }
        let name = Sandbox.snapshotName(label: label)
        do {
            let snapshot = try createSnapshot(of: vm, named: name)
            return SandboxStarted(snapshot: snapshot, restarted: false, notes: [])
        } catch let error as ScriptError where Self.needsStoppedSnapshot(error) && vm.status == "started" {
            // Cancelled part way: it was running, so it's started again once it has stopped.
            var shutDownAsked = false
            do {
            shutDownAsked = true
            let down = try shutDown(vm, method: .request, wait: 120)
            guard down.stopped else {
                throw ScriptError("\(vm.name) uses GPU acceleration, so it has to be stopped for the sandbox snapshot, but it didn't shut down within 120s (it's \(down.status)). Stop it with stop_vm, then start_sandbox again.")
            }
            try? ejectFinishedSetup(vm)
            let snapshot: Snapshot
            do {
                snapshot = try createSnapshot(of: vm, named: name)
            } catch {
                // Don't leave it stopped: it was running when this began.
                try? start(vm)
                throw ScriptError("\(vm.name) was shut down for the sandbox snapshot, but UTM couldn't take it, so it was started again and no sandbox began. UTM said: \((error as? ScriptError)?.message ?? "\(error)")")
            }
            try start(vm)
            var notes = ["UTM can't snapshot \(vm.name) while it runs (\(error.message.contains("NVMe") ? "it has an NVMe disk" : "it uses GPU acceleration")), so it was shut down, snapshotted (disks only) and started again."]
            let ready = try waitFor(vm, until: .agent, timeout: agentTimeout)
            notes.append(ready.reached
                ? "Its guest agent answered after \(ready.seconds)s."
                : "Its guest agent hadn't answered after \(ready.seconds)s; wait_for_vm until agent before guest commands.")
            return SandboxStarted(snapshot: snapshot, restarted: true, notes: notes)
            } catch let cancelled as CallContext.Cancelled {
                if shutDownAsked { startWhenStopped(vm) }
                throw cancelled
            }
        }
    }

    /// After a cancelled call that had stopped a running VM: starts it again in the background
    /// once it has stopped (within 3 minutes), so cancelling doesn't leave it shut down.
    func startWhenStopped(_ vm: VirtualMachine) {
        let utm = self
        Thread.detachNewThread {
            let deadline = Date().addingTimeInterval(180)
            while Date() < deadline {
                guard let now = try? utm.find(vm.id) else { return }
                if now.status == "started" { return }
                if now.status == "stopped" { try? utm.start(now); return }
                Thread.sleep(forTimeInterval: 2)
            }
        }
    }

    /// Rolls `vm` back to its sandbox snapshot and deletes it, or with `keep`, just deletes it.
    public func endSandbox(_ vm: VirtualMachine, keep: Bool, agentTimeout: TimeInterval = 900) throws -> SandboxEnded {
        guard let snapshot = try activeSandbox(of: vm) else {
            throw ScriptError("\(vm.name) isn't in a sandbox: it has no \"\(Sandbox.prefix)\" snapshot. start_sandbox starts one.")
        }
        if keep {
            try delete(snapshot, of: vm)
            return SandboxEnded(snapshot: snapshot, kept: true, status: try find(vm.id).status, notes: [])
        }
        var notes: [String] = []
        let current = try find(vm.id)
        if !snapshot.includesRunningState && current.status != "stopped" {
            // Disks only, so the running machine has to go first. Its changes are being thrown
            // away anyway, so there's nothing to save: stop it straight away.
            do {
                let down = try shutDown(current, method: .force, wait: 60)
                guard down.stopped else {
                    throw ScriptError("\(vm.name) didn't stop (it's \(down.status)), so it couldn't be rolled back. The sandbox snapshot is still there; try end_sandbox again.")
                }
                try restore(snapshot, of: vm)
                try delete(snapshot, of: vm)
                try? ejectFinishedSetup(vm)
                try start(vm)
            } catch let cancelled as CallContext.Cancelled {
                startWhenStopped(vm)
                throw cancelled
            }
            notes.append("The sandbox snapshot holds only the disks, so \(vm.name) was stopped, rolled back and started again.")
            let ready = try waitFor(vm, until: .agent, timeout: agentTimeout)
            notes.append(ready.reached
                ? "Its guest agent answered after \(ready.seconds)s."
                : "Its guest agent hadn't answered after \(ready.seconds)s; wait_for_vm until agent before guest commands.")
        } else {
            try restore(snapshot, of: vm)
            try delete(snapshot, of: vm)
            if snapshot.includesRunningState && current.status != "stopped" {
                notes.append("It's back exactly where it was, running. Its clock is behind until Windows next syncs the time.")
            } else if current.status == "stopped" {
                notes.append(snapshot.includesRunningState ? "It resumes from there at its next start." : "It boots from there at its next start.")
            }
        }
        return SandboxEnded(snapshot: snapshot, kept: false, status: try find(vm.id).status, notes: notes)
    }
}
