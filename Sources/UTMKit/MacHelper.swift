import CryptoKit
import Foundation

/// utm-mcp Helper (Sources/utm-mcp-helper): a small app installed in macOS guests that moves the
/// mouse and reads controls with macOS's Accessibility permission, which nothing started over
/// SSH can have. It runs as a launch agent in the signed-in user's session and answers on a Unix
/// socket that only that user and root can open; utm-mcp asks it over SSH with the same binary's
/// `request` mode.
extension UTM {
    static let helperAppName = "utm-mcp Helper.app"
    static let helperIdentifier = "com.rossnicholson.utm-mcp.helper"
    static let helperGuestFolder = "/Library/Application Support/utm-mcp"
    static var helperGuestApp: String { helperGuestFolder + "/" + helperAppName }
    static var helperGuestBinary: String { helperGuestApp + "/Contents/MacOS/utm-mcp-helper" }
    static let helperAgentPlist = "/Library/LaunchAgents/com.rossnicholson.utm-mcp.helper.plist"

    /// The helper's Info.plist (packaging/helper/Info.plist is the same, for release builds).
    static let helperInfoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>CFBundleDisplayName</key>
        \t<string>utm-mcp Helper</string>
        \t<key>CFBundleExecutable</key>
        \t<string>utm-mcp-helper</string>
        \t<key>CFBundleIdentifier</key>
        \t<string>com.rossnicholson.utm-mcp.helper</string>
        \t<key>CFBundleName</key>
        \t<string>utm-mcp Helper</string>
        \t<key>CFBundlePackageType</key>
        \t<string>APPL</string>
        \t<key>CFBundleShortVersionString</key>
        \t<string>1</string>
        \t<key>CFBundleVersion</key>
        \t<string>1</string>
        \t<key>LSMinimumSystemVersion</key>
        \t<string>14.0</string>
        \t<key>LSUIElement</key>
        \t<true/>
        </dict>
        </plist>

        """

    /// The helper app on this Mac: `UTM_MCP_HELPER`, else next to the utm-mcp binary (as in the
    /// release zip), in ../libexec (Homebrew), or, in a development build, made from the
    /// utm-mcp-helper binary SwiftPM built beside it (signed ad hoc).
    static func hostHelperApp() throws -> URL {
        let fm = FileManager.default
        if let given = ProcessInfo.processInfo.environment["UTM_MCP_HELPER"], !given.isEmpty {
            guard fm.fileExists(atPath: given) else { throw ScriptError("UTM_MCP_HELPER is \(given), which doesn't exist.") }
            return URL(fileURLWithPath: given)
        }
        // The real binary (Homebrew's bin/utm-mcp is a link into its Cellar folder).
        let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        let folder = executable.deletingLastPathComponent()
        for candidate in [folder.appendingPathComponent(helperAppName),
                          folder.deletingLastPathComponent().appendingPathComponent("libexec").appendingPathComponent(helperAppName)]
        where fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        let binary = folder.appendingPathComponent("utm-mcp-helper")
        guard fm.fileExists(atPath: binary.path) else {
            throw ScriptError("utm-mcp Helper isn't next to utm-mcp (\(folder.path)), so the mouse and controls can't be used in macOS guests. Reinstall utm-mcp, or set UTM_MCP_HELPER to the app.")
        }
        return try assembleHelperApp(from: binary)
    }

    /// Wraps a bare helper binary in an app (signed ad hoc), in the cache, keyed by its hash.
    static func assembleHelperApp(from binary: URL) throws -> URL {
        let data = try Data(contentsOf: binary)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(16)
        let base = URL(fileURLWithPath: (cacheFolder as NSString).appendingPathComponent("helper/\(hash)"))
        let app = base.appendingPathComponent(helperAppName)
        if FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/_CodeSignature").path) { return app }
        try? FileManager.default.removeItem(at: base)
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try data.write(to: macOS.appendingPathComponent("utm-mcp-helper"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: macOS.appendingPathComponent("utm-mcp-helper").path)
        try Data(helperInfoPlist.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        _ = try tool("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", helperIdentifier, app.path])
        return app
    }

    /// Root script: $1 the uploaded tar.gz of the app, $2 the signed-in user's uid, $3 the
    /// sha-256 of the app's binary. Installs (or keeps) the app and its launch agent, and starts
    /// it in that user's session. Prints "installed" or "kept".
    static let helperInstallScript = """
        set -e
        umask 022
        tgz="$1"; uid="$2"; want="$3"
        folder="\(helperGuestFolder)"; app="\(helperGuestApp)"; bin="\(helperGuestBinary)"
        plist="\(helperAgentPlist)"; label="\(helperIdentifier)"
        have=$(shasum -a 256 "$bin" 2>/dev/null | cut -d' ' -f1 || true)
        if [ "$have" = "$want" ] && [ -f "$plist" ]; then
            rm -f "$tgz"; result=kept
        else
            mkdir -p "$folder"; chmod 755 "$folder"
            work=$(mktemp -d /var/tmp/utm-mcp-helper-XXXXXX)
            tar -xzf "$tgz" -C "$work"; rm -f "$tgz"
            rm -rf "$app"; mv "$work/\(helperAppName)" "$app"; rm -rf "$work"
            chown -R root:wheel "$app"; chmod -R go-w,a+rX "$app"
            xattr -cr "$app" 2>/dev/null || true
            cat > "$plist" <<PLIST
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Label</key><string>$label</string>
        <key>ProgramArguments</key><array><string>$bin</string><string>serve</string></array>
        <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
        <key>LimitLoadToSessionType</key><string>Aqua</string>
        <key>ProcessType</key><string>Interactive</string>
        </dict></plist>
        PLIST
            chmod 644 "$plist"; chown root:wheel "$plist"
            launchctl bootout "gui/$uid/$label" 2>/dev/null || true
            result=installed
        fi
        launchctl print "gui/$uid/$label" > /dev/null 2>&1 || launchctl bootstrap "gui/$uid" "$plist"
        i=0
        while [ $i -lt 20 ] && [ ! -S "/private/var/tmp/utm-mcp-helper-$uid/helper.sock" ]; do sleep 0.5; i=$((i + 1)); done
        echo "$result"
        """

    /// Root script that sends one request ($1, JSON) to user $2's helper and prints the answer.
    static let helperRequestScript = """
        bin="\(helperGuestBinary)"
        [ -x "$bin" ] || { echo '{"error":"not installed"}'; exit 0; }
        "$bin" request "$1" "$2"
        exit 0
        """

    /// The signed-in user's uid and name, or nil at the login window.
    func macConsoleUID(_ vm: VirtualMachine) throws -> (uid: String, user: String)? {
        let out = try macScript(vm, "stat -f '%u %Su' /dev/console", timeout: 20).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = out.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[1] != "root", parts[0] != "0" else { return nil }
        return (parts[0], parts[1])
    }

    /// One request to the helper. Throws its error, except "not running", "not installed" and
    /// "not trusted", which come back as `["error": …]` for `ensureHelper` to fix.
    func helperRequest(_ request: [String: Any], uid: String, in vm: VirtualMachine, timeout: TimeInterval = 60) throws -> [String: Any] {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let out = try macScript(vm, Self.helperRequestScript, arguments: [json, uid], timeout: timeout)
        guard let line = out.split(whereSeparator: \.isNewline).last,
              let reply = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw ScriptError("utm-mcp Helper in \(vm.name) gave an answer utm-mcp can't read: \(out.prefix(300))")
        }
        if let error = reply["error"] as? String, !["not running", "not installed", "not trusted"].contains(error) {
            throw ScriptError(error)
        }
        return reply
    }

    /// Installs the helper in a macOS guest (or keeps the one there if it's the same) and starts it
    /// in the signed-in user's session. Returns "installed" or "kept".
    @discardableResult
    func installHelper(_ vm: VirtualMachine, uid: String) throws -> String {
        let app = try Self.hostHelperApp()
        let binary = app.appendingPathComponent("Contents/MacOS/utm-mcp-helper")
        let hash = SHA256.hash(data: try Data(contentsOf: binary)).map { String(format: "%02x", $0) }.joined()
        let tgz = FileManager.default.temporaryDirectory.appendingPathComponent("utm-mcp-helper-\(UUID().uuidString).tgz")
        defer { try? FileManager.default.removeItem(at: tgz) }
        _ = try Self.tool("/usr/bin/tar", ["-czf", tgz.path, "-C", app.deletingLastPathComponent().path, app.lastPathComponent])
        let guestTgz = "/var/tmp/utm-mcp-helper-upload.tgz"
        try macWriteFile(guestTgz, fromHostFile: tgz.path, append: false, private: true, in: vm)
        return try macScript(vm, Self.helperInstallScript, arguments: [guestTgz, uid, hash], timeout: 120)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The helper running, up to date and allowed to use Accessibility, for the signed-in user.
    /// Returns its status (with the screen's size in points and pixels).
    func ensureHelper(_ vm: VirtualMachine) throws -> (status: [String: Any], uid: String) {
        guard let (uid, user) = try macConsoleUID(vm) else {
            throw ScriptError("Nobody is signed in to \(vm.name), so there's no desktop for the mouse or controls. Sign in first (wait_for_vm until signed_in).")
        }
        // Installed (or checked) once per VM run; the hash check makes it quick.
        if !HelperChecks.shared.done(vm, uid: uid) {
            try installHelper(vm, uid: uid)
            HelperChecks.shared.mark(vm, uid: uid)
        }
        var status = try helperRequest(["op": "status"], uid: uid, in: vm)
        if status["error"] != nil {
            try installHelper(vm, uid: uid)
            status = try helperRequest(["op": "status"], uid: uid, in: vm)
            if let error = status["error"] as? String {
                throw ScriptError("utm-mcp Helper won't start in \(vm.name) (\(error)). Look in the guest's Login Items & Extensions: it may have been turned off there.")
            }
        }
        if status["trusted"] as? Bool != true {
            try grantHelperAccess(vm, uid: uid, user: user)
            status = try helperRequest(["op": "status"], uid: uid, in: vm)
        }
        return (status, uid)
    }

    /// Turns on Accessibility for the helper in the guest's System Settings, as a person would:
    /// the helper asks (which lists it, switched off), the Accessibility page is opened, its
    /// switch clicked, and the account's password typed into the dialog that follows.
    func grantHelperAccess(_ vm: VirtualMachine, uid: String, user: String) throws {
        let access = try requireSSHAccess(vm)
        let manual = "Turn it on by hand in \(vm.name): System Settings > Privacy & Security > Accessibility, switch on utm-mcp Helper (screenshot and click can do it)."
        guard let password = access.password, access.username == user else {
            throw ScriptError("utm-mcp Helper needs Accessibility permission in \(vm.name), and macOS asks for \(user)'s password to give it, which utm-mcp doesn't have. \(manual)")
        }
        // A fresh entry, switched off: an old one (from a helper with another signature) can be
        // listed as on while not counting, and clicking it would switch it off.
        // macOS only asks once per run of a program, so the helper is restarted after the reset.
        _ = try macScript(vm, """
            pkill -x 'System Settings'; pkill -x universalAccessAuthWarn
            tccutil reset Accessibility \(Self.helperIdentifier) > /dev/null 2>&1
            sock="/private/var/tmp/utm-mcp-helper-$1/helper.sock"; rm -f "$sock"
            launchctl kickstart -k "gui/$1/\(Self.helperIdentifier)" > /dev/null 2>&1 &
            i=0; while [ $i -lt 30 ] && [ ! -S "$sock" ]; do sleep 0.5; i=$((i + 1)); done
            true
            """, arguments: [uid], timeout: 40)
        _ = try helperRequest(["op": "prompt"], uid: uid, in: vm)
        try CallContext.pause(1.5)
        // Straight to the list (the prompt's own button is in the guest's language).
        _ = try macRun("open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'",
                       shell: .sh, arguments: [], input: nil, timeout: 30, asUser: true, in: vm)
        guard let found = try waitForText("utm-mcp Helper", on: vm, timeout: 20, every: 1)?.matches,
              let row = found.first(where: { $0.line.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("utm-mcp Helper") == .orderedSame }) else {
            throw ScriptError("utm-mcp Helper needs Accessibility permission in \(vm.name), but its switch didn't show up in System Settings. \(manual)")
        }
        // The switch is at the right of its row: System Settings' width is fixed, so it's a fixed
        // distance from the name (404 points, seen live in macOS 27).
        let size = try screenSize(of: vm)
        let pointsWide = Double((try? helperRequest(["op": "status"], uid: uid, in: vm))?["screen"].flatMap { ($0 as? [String: Any])?["pointWidth"] as? Int } ?? size.width / 2)
        let pixelsPerPoint = Double(size.width) / max(pointsWide, 1)
        let switchX = row.x + size.toScreenshot(Int((404 * pixelsPerPoint).rounded()))
        try click(vm, x: switchX, y: row.centerY)
        try CallContext.pause(2.5)
        // The password dialog opens with the password field focused. Typed in the guest's own
        // layout (a pasted password isn't possible: the field refuses the clipboard).
        let layout = macKeyboardLayout(of: vm).flatMap(Self.layout(forMacName:)) ?? .us
        try type(password, layout: layout, into: vm)
        try press(["return"], on: vm)
        for _ in 0..<10 {
            try CallContext.pause(1)
            if (try? helperRequest(["op": "status"], uid: uid, in: vm))?["trusted"] as? Bool == true {
                // System Settings, and the helper's own "would like to control this Mac" prompt.
                _ = try? macScript(vm, "pkill -x 'System Settings'; pkill -x universalAccessAuthWarn; true", timeout: 20)
                return
            }
        }
        throw ScriptError("utm-mcp Helper still doesn't have Accessibility permission in \(vm.name) after switching it on (look with screenshot: the password may have been refused). \(manual)")
    }

    /// Sets up the helper now, so the first mouse or find_elements call doesn't wait for it.
    /// Never throws: says what happened, for the end of a tool's result.
    public func prepareHelper(_ vm: VirtualMachine) -> String {
        do {
            guard try macConsoleUID(vm) != nil else {
                return "utm-mcp Helper (for mouse, find_elements and click_element) is set up the first time they're used, once someone is signed in."
            }
            _ = try ensureHelper(vm)
            return "utm-mcp Helper is installed and has Accessibility permission, so mouse, find_elements and click_element work too."
        } catch {
            return "utm-mcp Helper (for mouse, find_elements and click_element) couldn't be set up yet: \((error as? ScriptError)?.message ?? "\(error)") It's tried again the first time they're used."
        }
    }

    // MARK: Mouse and controls

    func macMouse(_ action: MouseAction, in vm: VirtualMachine) throws {
        let (_, uid) = try ensureHelper(vm)
        func point(_ x: Int, _ y: Int) throws -> (Int, Int) { try guestPoint(x, y, on: vm) }
        var request: [String: Any]
        switch action {
        case .move(let x, let y):
            let (gx, gy) = try point(x, y); request = ["op": "move", "x": gx, "y": gy]
        case .drag(let x1, let y1, let x2, let y2, let button):
            let (a, b) = try point(x1, y1), (c, d) = try point(x2, y2)
            request = ["op": "drag", "x1": a, "y1": b, "x2": c, "y2": d, "button": button.rawValue]
        case .scroll(let x, let y, let down, let right):
            request = ["op": "scroll", "down": down, "right": right]
            if let x, let y { let (gx, gy) = try point(x, y); request["x"] = gx; request["y"] = gy }
        }
        let reply = try helperRequest(request, uid: uid, in: vm)
        if let error = reply["error"] as? String { throw ScriptError("The mouse action didn't run in \(vm.name): \(error).") }
    }

    func macUIAutomation(_ search: UISearch, limit: Int, action: UIAction?, pick: Int?, value: String?, in vm: VirtualMachine) throws -> UIResult {
        let (_, uid) = try ensureHelper(vm)
        var request: [String: Any] = ["op": "find", "limit": action == .click ? 1000 : limit]
        if let name = search.name { request["name"] = name }
        if let role = search.controlType { request["role"] = role }
        if let window = search.window { request["window"] = window }
        if let action, action != .click { request["action"] = action.rawValue }
        if let pick { request["pick"] = pick }
        if let value { request["value"] = value }
        let reply = try helperRequest(request, uid: uid, in: vm, timeout: 90)
        if let error = reply["error"] as? String { throw ScriptError("Couldn't read \(vm.name)'s controls: \(error).") }
        let data = try JSONSerialization.data(withJSONObject: reply)
        struct Raw: Decodable { let total: Int; let timedOut: Bool; let acted: UIElement?; let elements: [UIElement]? }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        return try finishUIResult(total: raw.total, timedOut: raw.timedOut, acted: raw.acted, elements: raw.elements ?? [],
                                  search: search, limit: limit, action: action, pick: pick, in: vm)
    }
}

/// VMs whose helper has been installed or checked since utm-mcp started (per signed-in user).
final class HelperChecks: @unchecked Sendable {
    static let shared = HelperChecks()
    private let lock = NSLock()
    private var checked: Set<String> = []
    func done(_ vm: VirtualMachine, uid: String) -> Bool { lock.withLock { checked.contains(vm.id + "/" + uid) } }
    func mark(_ vm: VirtualMachine, uid: String) { _ = lock.withLock { checked.insert(vm.id + "/" + uid) } }
}
