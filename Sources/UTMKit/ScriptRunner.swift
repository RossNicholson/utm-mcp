import Foundation

/// Runs an AppleScript and returns what it printed. A protocol so tests can fake UTM.
public protocol ScriptRunner: Sendable {
    func run(_ script: String) throws -> String
}

public struct ScriptError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Runs scripts with /usr/bin/osascript, passing the script on stdin so nothing needs shell quoting.
public struct OsascriptRunner: ScriptRunner {
    public init() {}

    public func run(_ script: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-"]

        let input = Pipe(), output = Pipe(), error = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error

        try process.run()
        var outData = Data(), errData = Data()
        try CallContext.track(process) {
            input.fileHandleForWriting.write(Data(script.utf8))
            try? input.fileHandleForWriting.close()
            // Read stderr on the side so neither pipe can fill up and deadlock.
            let errorRead = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                errData = error.fileHandleForReading.readDataToEndOfFile()
                errorRead.signal()
            }
            outData = output.fileHandleForReading.readDataToEndOfFile()
            errorRead.wait()
            process.waitUntilExit()
        }

        guard process.terminationStatus == 0 else {
            let text = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ScriptError(UTMErrors.friendly(text))
        }
        // osascript adds one trailing newline to the result.
        var text = String(decoding: outData, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }
}

/// Quotes a Swift string as an AppleScript string literal.
public func appleScriptLiteral(_ value: String) -> String {
    let escaped = value
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
}

enum UTMErrors {
    /// Turns common osascript failures into advice a person (or Claude) can act on.
    static func friendly(_ raw: String) -> String {
        if raw.contains("-1743") {
            return "macOS blocked control of UTM. Allow it in System Settings > Privacy & Security > Automation, then try again. (\(raw))"
        }
        if raw.contains("-600") || raw.contains("isn’t running") {
            return "UTM isn't running and couldn't be started. (\(raw))"
        }
        if raw.isEmpty { return "AppleScript failed with no message." }
        // "145:184: execution error: UTM got an error: failed to open file … (-2700)" reads as
        // "UTM: failed to open file …".
        var text = raw.replacingOccurrences(of: #"^\d+:\d+: execution error: "#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*\(-\d+\)$"#, with: "", options: .regularExpression)
        if text.hasPrefix("UTM got an error: ") { text = "UTM: " + text.dropFirst("UTM got an error: ".count) }
        if raw.contains("-1728") && raw.contains("virtual machine") {
            return "UTM no longer has that VM (it may have been deleted, or UTM was restarted): list_vms shows what's there. (\(text))"
        }
        if raw.contains("-1712") { return "UTM took too long to answer (AppleScript timed out). (\(text))" }
        return text
    }
}
