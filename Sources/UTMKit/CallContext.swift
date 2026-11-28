import Foundation

/// The tool call the current thread is working on, so that a cancel from the client can stop it:
/// the processes it runs (osascript, curl, …) are terminated and its waits end early.
///
/// Each call runs on its own thread (see the server), which holds its context in its thread
/// dictionary; code with no context (tests, the CLI) just runs.
public final class CallContext: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var processes: [ObjectIdentifier: Process] = [:]

    public init() {}

    static let key = "utm-mcp.call"

    /// The current thread's call, if any.
    public static var current: CallContext? { Thread.current.threadDictionary[key] as? CallContext }

    /// Runs `work` on this thread as part of `context`.
    public static func run<T>(_ context: CallContext, _ work: () throws -> T) rethrows -> T {
        Thread.current.threadDictionary[key] = context
        defer { Thread.current.threadDictionary.removeObject(forKey: key) }
        return try work()
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }

    /// Marks the call cancelled and stops whatever it's running.
    public func cancel() {
        let running = lock.withLock { () -> [Process] in
            cancelled = true
            return Array(processes.values)
        }
        for process in running where process.isRunning { process.terminate() }
    }

    func started(_ process: Process) -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            processes[ObjectIdentifier(process)] = process
            return true
        }
    }

    func finished(_ process: Process) {
        _ = lock.withLock { processes.removeValue(forKey: ObjectIdentifier(process)) }
    }

    public struct Cancelled: Error, CustomStringConvertible {
        public var description: String { "Cancelled." }
    }

    /// Throws if the current call has been cancelled.
    public static func check() throws {
        if current?.isCancelled == true { throw Cancelled() }
    }

    /// Runs `work` as if no call were running, so a cancelled call can still put things back.
    public static func ignoringCancel<T>(_ work: () throws -> T) rethrows -> T {
        let saved = Thread.current.threadDictionary[key]
        Thread.current.threadDictionary.removeObject(forKey: key)
        defer { if let saved { Thread.current.threadDictionary[key] = saved } }
        return try work()
    }

    /// Sleeps, waking early (and throwing) if the call is cancelled.
    public static func pause(_ seconds: TimeInterval) throws {
        let end = Date().addingTimeInterval(seconds)
        while true {
            try check()
            let left = end.timeIntervalSinceNow
            if left <= 0 { return }
            Thread.sleep(forTimeInterval: min(left, 0.25))
        }
    }

    /// Runs a started process to the end, terminating it if the call is cancelled meanwhile.
    /// Call it after `process.run()`.
    static func track(_ process: Process, until done: () -> Void) throws {
        let context = current
        if let context, !context.started(process) {
            process.terminate()
            throw Cancelled()
        }
        done()
        context?.finished(process)
        try check()
    }
}
