import Foundation

/// What wait_for_vm waits for.
public enum WaitTarget: String, CaseIterable, Sendable {
    /// UTM says the VM is running (the guest may still be booting).
    case started
    case stopped
    /// Suspended with stop_vm method suspend.
    case paused
    /// The guest agent answers, so run_command and the file tools work.
    case agent
    /// Windows: someone is signed in to the desktop, so launch_app works.
    case signedIn = "signed_in"

    var needsRunningVM: Bool { self == .agent || self == .signedIn }
}

public struct WaitOutcome: Equatable, Sendable {
    public let reached: Bool
    public let status: String
    public let seconds: Int
    /// IP addresses for agent, the user for signed_in, or why it stopped waiting.
    public let detail: String?
}

extension UTM {
    /// Waits until `vm` reaches `target` or `timeout` passes, checking every `interval` seconds.
    public func waitFor(_ vm: VirtualMachine, until target: WaitTarget, timeout: TimeInterval,
                        every interval: TimeInterval = 3) throws -> WaitOutcome {
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        func outcome(_ reached: Bool, _ status: String, _ detail: String?) -> WaitOutcome {
            WaitOutcome(reached: reached, status: status, seconds: Int(Date().timeIntervalSince(start).rounded()), detail: detail)
        }

        var current = try find(vm.id)
        if target.needsRunningVM && current.status == "stopped" {
            throw ScriptError("\(vm.name) is stopped, so its guest won't answer. Start it with start_vm first, then wait.")
        }
        var lastProblem: String?
        while true {
            switch target {
            case .started, .stopped, .paused:
                if current.status == target.rawValue { return outcome(true, current.status, nil) }
            case .agent, .signedIn:
                if current.status == "stopped" {
                    return outcome(false, current.status, "\(vm.name) stopped while waiting.")
                }
                if current.status == "started" {
                    do {
                        // Each look fits in the time that's left, so the wait doesn't overrun.
                        let step = max(2, min(20, deadline.timeIntervalSinceNow))
                        let ips = try ipAddresses(of: current, timeout: step)
                        markSetupFinished(current)
                        if target == .agent { return outcome(true, current.status, ips.joined(separator: ", ")) }
                        if let user = try signedInUser(of: current, timeout: max(2, min(20, deadline.timeIntervalSinceNow))) { return outcome(true, current.status, user) }
                        lastProblem = Self.usesSSH(current) ? "SSH works, but nobody is signed in at the guest's screen yet (it's at the login window)." : "The guest agent answers, but nobody is signed in to Windows yet."
                    } catch let error as ScriptError {
                        lastProblem = error.message
                    }
                }
            }
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return outcome(false, current.status, lastProblem) }
            try CallContext.pause(min(interval, left))
            current = try find(vm.id)
        }
    }

    /// The Windows user signed in to the console, or nil if nobody is.
    func signedInUser(of vm: VirtualMachine, timeout: TimeInterval = 20) throws -> String? {
        if Self.usesSSH(vm) { return try macConsoleUser(vm, timeout: timeout) }
        // Tiny output, so the agent's own capture is safe here (no output files needed).
        let (path, args) = Self.invocation("(Get-CimInstance Win32_ComputerSystem).UserName", shell: .powershell, arguments: [])
        let output = try guestScript(vm, timeout: timeout + 10, """
            set p to execute vm at \(appleScriptLiteral(path)) with arguments {\(args.map(appleScriptLiteral).joined(separator: ", "))} output capturing true
                    set pid to id of p
                    \(Self.pollScript(timeout: timeout))
            """)
        let user = try Self.parseResult(output).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty ? nil : user
    }
}

extension UTM {
    /// Asks the guest OS to shut down through its guest agent, the way its own Shut down command
    /// does (apps get the usual chance to close). For guests that ignore UTM's power-button request.
    /// Returns false if the guest agent isn't answering.
    public func requestGuestShutdown(_ vm: VirtualMachine) throws -> Bool {
        guard (try? ipAddresses(of: vm, timeout: 20)) != nil else { return false }
        if Self.usesSSH(vm) {
            // Detached, so the reply comes back before the connection goes.
            _ = try ssh(vm, Self.rootCommand("(sleep 1; /sbin/shutdown -h now) > /dev/null 2>&1 &"), timeout: 30)
            return true
        }
        let windows = try guestIsWindows(shell: .none, command: "shutdown", in: vm)
        let (path, arguments) = windows
            ? ("shutdown.exe", ["/s", "/t", "0"])
            : ("/sbin/shutdown", ["-h", "now"])
        // No output capturing: the agent goes away as the guest shuts down.
        _ = try guestScript(vm, timeout: 60, "execute vm at \(appleScriptLiteral(path)) with arguments {\(arguments.map(appleScriptLiteral).joined(separator: ", "))}")
        return true
    }
}
