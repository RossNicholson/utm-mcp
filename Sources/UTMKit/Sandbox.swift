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
        // macOS answers the power button with an "Are you sure?" dialog that waits for a click,
        // so shut it down over SSH when that works, and press the button only when it doesn't.
        if method == .request && Self.usesSSH(vm) && vm.status == "started", (try? requestGuestShutdown(vm)) == true {
            if wait == 0 { return ShutDownOutcome(status: try find(vm.id).status, how: ["shut down over SSH"]) }
            let now = try self.wait(for: vm, status: "stopped", timeout: wait)
            return ShutDownOutcome(status: now.status, how: ["shut down over SSH (the power button would only ask on screen)"])
        }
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
            // Apple Virtualization VMs (macOS guests) only take snapshots while stopped.
            || error.message.contains("must be stopped for this snapshot")
    }

    /// The sandbox `vm` is in, if any.
    public func activeSandbox(of vm: VirtualMachine) throws -> Snapshot? {
        try snapshots(of: vm).last { $0.name.hasPrefix(Sandbox.prefix) }
    }

    /// Takes the sandbox snapshot. A running VM with GPU acceleration can't be snapshotted, so it
    /// is shut down, snapshotted and started again (waiting up to `agentTimeout` for its agent).
    public func startSandbox(_ vm: VirtualMachine, label: String?, lockdown: Bool = false, agentTimeout: TimeInterval = 900) throws -> SandboxStarted {
        if let open = try activeSandbox(of: vm) {
            throw ScriptError("\(vm.name) is already in a sandbox (snapshot \"\(open.name)\", taken \(open.created.formatted(date: .abbreviated, time: .shortened))). end_sandbox it first: keep true to keep the changes, or leave keep out to roll them back.")
        }
        let name = Sandbox.snapshotName(label: label)
        if lockdown { return try startLockedSandbox(vm, name: name, agentTimeout: agentTimeout) }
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
                throw ScriptError("\(vm.name) has to be stopped for the sandbox snapshot (\(Self.usesSSH(vm) ? "Apple Virtualization VMs only take snapshots while stopped" : "it uses GPU acceleration or an NVMe disk")), but it didn't shut down within 120s (it's \(down.status)). Stop it with stop_vm, then start_sandbox again.")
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
            var notes = ["UTM can't snapshot \(vm.name) while it runs (\(Self.usesSSH(vm) ? "Apple Virtualization VMs only take snapshots while stopped" : error.message.contains("NVMe") ? "it has an NVMe disk" : "it uses GPU acceleration")), so it was shut down, snapshotted (disks only) and started again."]
            let ready = try waitFor(vm, until: .agent, timeout: agentTimeout)
            notes.append(ready.reached
                ? "\(Self.agentName(vm)) answered after \(ready.seconds)s."
                : "\(Self.agentName(vm)) hadn't answered after \(ready.seconds)s; wait_for_vm until agent before guest commands.")
            return SandboxStarted(snapshot: snapshot, restarted: true, notes: notes)
            } catch let cancelled as CallContext.Cancelled {
                if shutDownAsked { startWhenStopped(vm) }
                throw cancelled
            }
        }
    }

    static let sandboxNetworkFile = "utm-mcp-sandbox-network.json"

    /// A sandbox with the network locked down (no internet, no Mac, no clipboard or folder
    /// sharing), for trying software that shouldn't be trusted. The VM's own settings are kept in
    /// its bundle and put back by end_sandbox. Settings only change while stopped, so a running
    /// VM is shut down and started again.
    func startLockedSandbox(_ vm: VirtualMachine, name: String, agentTimeout: TimeInterval) throws -> SandboxStarted {
        guard vm.backend == "qemu" else { throw ScriptError("Lockdown sandboxes need a QEMU VM.") }
        let wasRunning = vm.status == "started"
        guard wasRunning || vm.status == "stopped" else {
            throw ScriptError("\(vm.name) is \(vm.status). Start or stop it first, then start_sandbox.")
        }
        var notes: [String] = []
        if wasRunning {
            let down = try shutDown(vm, method: .request, wait: 120)
            guard down.stopped else {
                throw ScriptError("A lockdown sandbox changes \(vm.name)'s network, which needs it stopped, but it didn't shut down within 120s (it's \(down.status)). Stop it with stop_vm, then start_sandbox again.")
            }
            notes.append("\(vm.name) was shut down to lock its network down, snapshotted (disks only) and started again.")
        }
        let before = try networkSettings(of: vm)
        let saved = URL(fileURLWithPath: try bundlePath(of: vm)).appendingPathComponent(Self.sandboxNetworkFile)
        let snapshot: Snapshot
        do {
            try JSONEncoder().encode(before).write(to: saved, options: .atomic)
            try setNetwork(vm, to: .lockdown)
            try? ejectFinishedSetup(vm)
            snapshot = try createSnapshot(of: vm, named: name)
        } catch {
            CallContext.ignoringCancel {
                try? setNetwork(vm, to: before)
                try? FileManager.default.removeItem(at: saved)
                if wasRunning { try? start(vm) }
            }
            throw error
        }
        notes.append("Locked down: no internet, no way to reach the Mac, no clipboard or folder sharing (was: \(before.mode)\(before.isolated ? ", isolated" : "")\(before.clipboard ? ", clipboard on" : "")). The guest agent still works, so commands, files and screenshots do; share_folder doesn't. end_sandbox puts the network back.")
        if wasRunning {
            try start(vm)
            let ready = try waitFor(vm, until: .agent, timeout: agentTimeout)
            notes.append(ready.reached
                ? "\(Self.agentName(vm)) answered after \(ready.seconds)s."
                : "\(Self.agentName(vm)) hadn't answered after \(ready.seconds)s; wait_for_vm until agent before guest commands.")
        }
        return SandboxStarted(snapshot: snapshot, restarted: wasRunning, notes: notes)
    }

    /// Puts back the network a lockdown sandbox saved, if there is one. The VM must be stopped.
    /// Returns a note when it did.
    func restoreSandboxNetwork(_ vm: VirtualMachine) throws -> String? {
        let saved = URL(fileURLWithPath: try bundlePath(of: vm)).appendingPathComponent(Self.sandboxNetworkFile)
        guard let data = try? Data(contentsOf: saved), let before = try? JSONDecoder().decode(NetworkSettings.self, from: data) else { return nil }
        try setNetwork(vm, to: before)
        try? FileManager.default.removeItem(at: saved)
        return "Its network is back as it was (\(before.mode)\(before.isolated ? ", isolated" : "")\(before.clipboard ? ", clipboard on" : ", clipboard off"))."
    }

    func hasLockedNetwork(_ vm: VirtualMachine) -> Bool {
        guard let bundle = try? bundlePath(of: vm) else { return false }
        return FileManager.default.fileExists(atPath: (bundle as NSString).appendingPathComponent(Self.sandboxNetworkFile))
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
            var notes: [String] = []
            let now = try find(vm.id)
            let locked = hasLockedNetwork(vm)
            // UTM only deletes a disks-only snapshot of a stopped VM, and a locked-down network
            // only changes while stopped: shut down cleanly (the changes are being kept), then
            // start again.
            let restart = now.status != "stopped" && (locked || !snapshot.includesRunningState)
            if restart {
                let down = try shutDown(now, method: .request, wait: 120)
                guard down.stopped else {
                    throw ScriptError("Keeping the sandbox needs \(vm.name) stopped for a moment (its snapshot holds only the disks\(locked ? ", and its network is locked down" : "")), but it didn't shut down within 120s (it's \(down.status)). Nothing was changed: stop it with stop_vm, then end_sandbox keep true again.")
                }
            }
            try delete(snapshot, of: vm)
            if locked, let note = try restoreSandboxNetwork(vm) { notes.append(note) }
            if restart {
                try start(vm)
                let ready = try waitFor(vm, until: .agent, timeout: agentTimeout)
                notes.append("\(vm.name) was shut down and started again for that\(ready.reached ? "; \(Self.agentName(vm).lowercased()) answered after \(ready.seconds)s" : "; wait_for_vm until agent before guest commands").")
            }
            return SandboxEnded(snapshot: snapshot, kept: true, status: try find(vm.id).status, notes: notes)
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
                if let note = try restoreSandboxNetwork(vm) { notes.append(note) }
                try start(vm)
            } catch let cancelled as CallContext.Cancelled {
                startWhenStopped(vm)
                throw cancelled
            }
            notes.append("The sandbox snapshot holds only the disks, so \(vm.name) was stopped, rolled back and started again.")
            let ready = try waitFor(vm, until: .agent, timeout: agentTimeout)
            notes.append(ready.reached
                ? "\(Self.agentName(vm)) answered after \(ready.seconds)s."
                : "\(Self.agentName(vm)) hadn't answered after \(ready.seconds)s; wait_for_vm until agent before guest commands.")
        } else {
            try restore(snapshot, of: vm)
            try delete(snapshot, of: vm)
            if current.status == "stopped", let note = try restoreSandboxNetwork(vm) { notes.append(note) }
            if snapshot.includesRunningState && current.status != "stopped" {
                notes.append("It's back exactly where it was, running. Its clock is behind until Windows next syncs the time.")
            } else if current.status == "stopped" {
                notes.append(snapshot.includesRunningState ? "It resumes from there at its next start." : "It boots from there at its next start.")
            }
        }
        return SandboxEnded(snapshot: snapshot, kept: false, status: try find(vm.id).status, notes: notes)
    }
}
