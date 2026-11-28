// utm-mcp Helper: runs inside a macOS guest, in the signed-in user's session, so utm-mcp can
// move the mouse and read controls there. Both need macOS's Accessibility permission, which
// only a program the user has allowed gets; utm-mcp itself reaches macOS guests over SSH, and
// nothing started from SSH can have it. So this app is started by launchd in the user's session,
// is the one given the permission, and answers requests on a Unix socket only its user and root
// can open. utm-mcp sends them over SSH with this same binary's `request` mode.
//
//   utm-mcp-helper serve              (launchd runs this)
//   utm-mcp-helper request '<json>'   (prints the answer as JSON)

import AppKit
import ApplicationServices
import Foundation

let helperVersion = "1"

// MARK: Socket

func socketPath(uid: uid_t) -> String { "/private/var/tmp/utm-mcp-helper-\(uid)/helper.sock" }

func makeAddress(_ path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        let bytes = Array(path.utf8.prefix(buffer.count - 1))
        buffer.copyBytes(from: bytes + [0])
    }
    return address
}

func readAll(_ fd: Int32, limit: Int = 4 << 20) -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while data.count < limit {
        let n = read(fd, &buffer, buffer.count)
        if n <= 0 { break }
        data.append(buffer, count: n)
        if data.last == 10 { break }  // one request per line
    }
    return data
}

func writeAll(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
            if n <= 0 { return }
            offset += n
        }
    }
}

// MARK: Screen

/// The main display: its size in points (what events and accessibility use) and in pixels (what
/// UTM's screenshots are).
func screenInfo() -> [String: Any] {
    let display = CGMainDisplayID()
    let bounds = CGDisplayBounds(display)
    let mode = CGDisplayCopyDisplayMode(display)
    let pixelWidth = mode?.pixelWidth ?? Int(bounds.width)
    let pixelHeight = mode?.pixelHeight ?? Int(bounds.height)
    return ["pointWidth": Int(bounds.width), "pointHeight": Int(bounds.height), "pixelWidth": pixelWidth, "pixelHeight": pixelHeight]
}

/// Pixels per point on the main display.
func pixelScale() -> Double {
    let info = screenInfo()
    let points = Double(info["pointWidth"] as? Int ?? 1), pixels = Double(info["pixelWidth"] as? Int ?? 1)
    return points > 0 ? pixels / points : 1
}

func toPoint(_ x: Double, _ y: Double) -> CGPoint {
    let scale = pixelScale()
    return CGPoint(x: x / scale, y: y / scale)
}

// MARK: Mouse

enum HelperError: Error { case message(String) }

func post(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 1) throws {
    guard let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
        throw HelperError.message("couldn't make a mouse event")
    }
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    event.post(tap: .cghidEventTap)
}

func buttonFor(_ name: String?) -> (CGMouseButton, CGEventType, CGEventType, CGEventType) {
    switch name {
    case "right": return (.right, .rightMouseDown, .rightMouseDragged, .rightMouseUp)
    case "middle": return (.center, .otherMouseDown, .otherMouseDragged, .otherMouseUp)
    default: return (.left, .leftMouseDown, .leftMouseDragged, .leftMouseUp)
    }
}

func number(_ request: [String: Any], _ key: String) -> Double? {
    if let n = request[key] as? Double { return n }
    if let n = request[key] as? Int { return Double(n) }
    return nil
}

func mouse(_ request: [String: Any]) throws -> [String: Any] {
    let op = request["op"] as? String ?? ""
    switch op {
    case "move":
        guard let x = number(request, "x"), let y = number(request, "y") else { throw HelperError.message("move needs x and y") }
        try post(.mouseMoved, at: toPoint(x, y))
    case "drag":
        guard let x1 = number(request, "x1"), let y1 = number(request, "y1"), let x2 = number(request, "x2"), let y2 = number(request, "y2") else {
            throw HelperError.message("drag needs x1, y1, x2 and y2")
        }
        let (button, down, dragged, up) = buttonFor(request["button"] as? String)
        let from = toPoint(x1, y1), to = toPoint(x2, y2)
        try post(.mouseMoved, at: from)
        usleep(150_000)
        try post(down, at: from, button: button)
        usleep(150_000)
        let steps = 24
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            try post(dragged, at: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), button: button)
            usleep(20_000)
        }
        usleep(150_000)
        try post(up, at: to, button: button)
    case "scroll":
        if let x = number(request, "x"), let y = number(request, "y") {
            try post(.mouseMoved, at: toPoint(x, y))
            usleep(100_000)
        }
        let down = Int32(number(request, "down") ?? 0), right = Int32(number(request, "right") ?? 0)
        // Line units, one notch at a time: positive wheel1 scrolls up, positive wheel2 left.
        for _ in 0..<abs(down) {
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: down > 0 ? -3 : 3, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            usleep(30_000)
        }
        for _ in 0..<abs(right) {
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: right > 0 ? -3 : 3, wheel3: 0)?.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    default:
        throw HelperError.message("unknown op \(op)")
    }
    return ["done": true]
}

// MARK: Accessibility

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    (attribute(element, name) as? String).flatMap { $0.isEmpty ? nil : $0 }
}

func frame(of element: AXUIElement) -> CGRect? {
    guard let p = attribute(element, kAXPositionAttribute), let s = attribute(element, kAXSizeAttribute),
          CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point)
    AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}

func actions(of element: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return [] }
    return list.map { $0.hasPrefix("AX") ? String($0.dropFirst(2)) : $0 }
}

/// A control's name as a person would read it: its title, else its description, its value
/// (for text and static text), its help or its placeholder.
func displayName(of element: AXUIElement, role: String) -> String {
    if let t = string(element, kAXTitleAttribute) { return t }
    if let d = string(element, kAXDescriptionAttribute) { return d }
    if ["AXStaticText", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) || role.hasSuffix("Text"),
       let v = attribute(element, kAXValueAttribute) as? String, !v.isEmpty {
        // Its text, kept to the first line: a document's whole text is no use as a name.
        let first = v.split(whereSeparator: \.isNewline).first.map(String.init) ?? v
        return first.count > 80 || first.count < v.count ? String(first.prefix(80)) + "…" : first
    }
    if let titleElement = attribute(element, kAXTitleUIElementAttribute), CFGetTypeID(titleElement) == AXUIElementGetTypeID(),
       let t = string(titleElement as! AXUIElement, kAXValueAttribute) ?? string(titleElement as! AXUIElement, kAXTitleAttribute) {
        return t
    }
    if let h = string(element, kAXHelpAttribute) { return h }
    if let p = string(element, kAXPlaceholderValueAttribute) { return p }
    return ""
}

struct Found {
    let element: AXUIElement
    let exact: Bool
    let info: [String: Any]
}

func normalised(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
}

func find(_ request: [String: Any]) throws -> [String: Any] {
    guard AXIsProcessTrusted() else { throw HelperError.message("not trusted") }
    let name = (request["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let wantedRole = (request["role"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let windowName = (request["window"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let limit = Int(number(request, "limit") ?? 30)
    let action = request["action"] as? String
    let pick = Int(number(request, "pick") ?? 0)
    let value = request["value"] as? String
    let scale = pixelScale()
    let started = Date()
    var timedOut = false
    var found: [Found] = []

    let roleWanted = wantedRole.map { normalised($0.hasPrefix("AX") ? String($0.dropFirst(2)) : $0) }
    let nameWanted = name.map(normalised)
    let windowWanted = windowName.map(normalised)

    // Apps with windows or a menu bar on screen: regular apps, plus the menu bar's own (the
    // Dock, Control Centre, the menu bar extras).
    let apps = NSWorkspace.shared.runningApplications.filter { app in
        guard !app.isHidden, !app.isTerminated else { return false }
        if app.activationPolicy == .regular { return true }
        return ["com.apple.dock", "com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.notificationcenterui"].contains(app.bundleIdentifier ?? "")
    }
    let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
    outer: for app in apps.sorted(by: { a, _ in a.processIdentifier == frontmost }) {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 2)
        let appName = app.localizedName ?? app.bundleIdentifier ?? "app"
        // The menu bar only for the frontmost app: the others' aren't on screen.
        var tops: [(AXUIElement, String)] = []
        if let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] {
            for w in windows {
                if (attribute(w, kAXMinimizedAttribute) as? Bool) == true { continue }
                let title = string(w, kAXTitleAttribute) ?? appName
                tops.append((w, title == appName ? title : "\(title) – \(appName)"))
            }
        }
        if app.processIdentifier == frontmost, let bar = attribute(root, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() {
            tops.append((bar as! AXUIElement, "Menu bar – \(appName)"))
        }
        if app.activationPolicy != .regular, let extras = attribute(root, "AXExtrasMenuBar"), CFGetTypeID(extras) == AXUIElementGetTypeID() {
            tops.append((extras as! AXUIElement, "Menu bar extras"))
        }
        if app.bundleIdentifier == "com.apple.dock", let children = attribute(root, kAXChildrenAttribute) as? [AXUIElement] {
            tops += children.map { ($0, "Dock") }
        }
        for (top, windowTitle) in tops {
            if let windowWanted, !normalised(windowTitle).contains(windowWanted) { continue }
            // Each element is clipped to its window and the scroll areas it's in: a text view's
            // own frame is the whole document, most of it scrolled out of sight.
            let screen = CGDisplayBounds(CGMainDisplayID())
            var queue: [(AXUIElement, Int, CGRect)] = [(top, 0, screen)]
            var index = 0
            while index < queue.count {
                if Date().timeIntervalSince(started) > 20 { timedOut = true; break outer }
                let (element, depth, clip) = queue[index]; index += 1
                let role = string(element, kAXRoleAttribute) ?? ""
                let shortRole = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
                let ownFrame = frame(of: element)
                let clipsChildren = depth == 0 && role == "AXWindow" || role == "AXScrollArea"
                let childClip = clipsChildren ? ownFrame.map { clip.intersection($0) } ?? clip : clip
                if depth < 40, !childClip.isNull, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] {
                    // Closed menus list every item: only walk a menu that's open (on screen).
                    if !(role == "AXMenu" && ownFrame.map { $0.width <= 0 } ?? true) || depth == 0 {
                        queue += children.prefix(500).map { ($0, depth + 1, childClip) }
                    }
                }
                guard let full = ownFrame, full.width > 0, full.height > 0 else { continue }
                let box = full.intersection(clip)
                guard !box.isNull, box.width >= 1, box.height >= 1 else { continue }  // scrolled out of sight
                if role == "AXMenuItem", depth > 2, (attribute(element, "AXParent").map { p in frame(of: p as! AXUIElement).map { $0.width <= 0 } ?? true } ?? true) { continue }
                if let roleWanted, normalised(shortRole) != roleWanted,
                   normalised(string(element, kAXSubroleAttribute).map { $0.hasPrefix("AX") ? String($0.dropFirst(2)) : $0 } ?? "") != roleWanted { continue }
                let label = displayName(of: element, role: role)
                if let nameWanted, !normalised(label).contains(nameWanted) { continue }
                if nameWanted == nil && roleWanted == nil && label.isEmpty { continue }
                var info: [String: Any] = [
                    "name": label, "type": shortRole, "window": windowTitle,
                    "x": Int((box.minX * scale).rounded()), "y": Int((box.minY * scale).rounded()),
                    "width": Int((box.width * scale).rounded()), "height": Int((box.height * scale).rounded()),
                    "enabled": (attribute(element, kAXEnabledAttribute) as? Bool) ?? true,
                    "patterns": actions(of: element),
                ]
                if let id = string(element, kAXIdentifierAttribute) { info["automationId"] = id }
                if let sub = string(element, kAXSubroleAttribute) { info["className"] = sub.hasPrefix("AX") ? String(sub.dropFirst(2)) : sub }
                found.append(Found(element: element, exact: name != nil && normalised(label) == nameWanted, info: info))
                if found.count >= 1000 { break outer }
            }
        }
    }
    let ordered = found.filter(\.exact) + found.filter { !$0.exact }
    var acted: [String: Any]?
    if let action, !action.isEmpty, !ordered.isEmpty {
        var chosen: Found?
        if pick > 0 {
            guard pick <= ordered.count else { throw HelperError.message("match \(pick) is out of range: \(ordered.count) found.") }
            chosen = ordered[pick - 1]
        } else if ordered.count == 1 { chosen = ordered[0] }
        else if ordered.filter(\.exact).count == 1 { chosen = ordered.first(where: \.exact) }
        if let chosen {
            let e = chosen.element
            switch action {
            case "invoke":
                let available = actions(of: e)
                guard let press = ["Press", "Confirm", "Pick", "ShowMenu", "Open"].first(where: available.contains) else {
                    throw HelperError.message("It can't be pressed without the mouse (it has no press action): use action click.")
                }
                let result = AXUIElementPerformAction(e, ("AX" + press) as CFString)
                guard result == .success else { throw HelperError.message("macOS didn't press it (error \(result.rawValue)).") }
            case "focus":
                if let window = attribute(e, kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() {
                    AXUIElementPerformAction(window as! AXUIElement, kAXRaiseAction as CFString)
                }
                var pid: pid_t = 0
                AXUIElementGetPid(e, &pid)
                NSRunningApplication(processIdentifier: pid)?.activate()
                let result = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                guard result == .success else { throw HelperError.message("macOS didn't focus it (error \(result.rawValue)).") }
            case "set_value":
                var settable: DarwinBoolean = false
                AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
                guard settable.boolValue else { throw HelperError.message("It has no value to set: click it and use type_text.") }
                let result = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, (value ?? "") as CFString)
                guard result == .success else { throw HelperError.message("macOS didn't set its value (error \(result.rawValue)).") }
            default:
                break  // click: utm-mcp clicks the middle with UTM's mouse
            }
            var info = chosen.info
            // Its name now, for a field whose name is its text.
            info["name"] = displayName(of: e, role: string(e, kAXRoleAttribute) ?? "")
            acted = info
        }
    }
    var out: [String: Any] = ["total": ordered.count, "timedOut": timedOut, "elements": ordered.prefix(max(limit, action == "click" ? 1000 : 0)).map(\.info)]
    if let acted { out["acted"] = acted }
    return out
}

// MARK: Serving

func handle(_ line: Data) -> Data {
    var reply: [String: Any]
    do {
        guard let request = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw HelperError.message("not a JSON object") }
        switch request["op"] as? String {
        case "status":
            reply = ["version": helperVersion, "trusted": AXIsProcessTrusted(), "screen": screenInfo(), "user": NSUserName()]
        case "prompt":
            // Adds the helper to Privacy & Security > Accessibility (switched off) and asks.
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary  // kAXTrustedCheckOptionPrompt
            reply = ["trusted": AXIsProcessTrustedWithOptions(options)]
        case "move", "drag", "scroll":
            guard AXIsProcessTrusted() else { throw HelperError.message("not trusted") }
            reply = try mouse(request)
        case "find":
            reply = try find(request)
        default:
            throw HelperError.message("unknown op")
        }
    } catch HelperError.message(let text) {
        reply = ["error": text]
    } catch {
        reply = ["error": "\(error)"]
    }
    var data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{\"error\":\"couldn't encode the answer\"}".utf8)
    data.append(10)
    return data
}

func serve() -> Never {
    let uid = getuid()
    let path = socketPath(uid: uid)
    let folder = (path as NSString).deletingLastPathComponent
    // The folder is ours alone (0700): only this user and root can reach the socket.
    mkdir(folder, 0o700)
    var info = stat()
    guard lstat(folder, &info) == 0, info.st_uid == uid, (info.st_mode & S_IFMT) == S_IFDIR else {
        FileHandle.standardError.write(Data("\(folder) isn't a folder of ours\n".utf8)); exit(1)
    }
    chmod(folder, 0o700)
    unlink(path)
    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = makeAddress(path)
    let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard bound == 0, listen(server, 8) == 0 else {
        FileHandle.standardError.write(Data("can't listen on \(path): \(String(cString: strerror(errno)))\n".utf8)); exit(1)
    }
    chmod(path, 0o600)
    DispatchQueue.global().async {
        while true {
            let client = accept(server, nil, nil)
            if client < 0 { continue }
            DispatchQueue.global().async {
                var timeout = timeval(tv_sec: 10, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                let request = readAll(client)
                // Accessibility and events from one thread at a time.
                let reply = DispatchQueue.main.sync { handle(request) }
                writeAll(client, reply)
                close(client)
            }
        }
    }
    // A run loop on the main thread: AppKit's workspace and accessibility use it.
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.run()
    exit(0)
}

func request(_ json: String, uid: uid_t) -> Never {
    let path = socketPath(uid: uid)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = makeAddress(path)
    let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard connected == 0 else {
        print("{\"error\":\"not running\"}")
        exit(3)
    }
    writeAll(fd, Data((json + "\n").utf8))
    shutdown(fd, SHUT_WR)
    let reply = readAll(fd)
    FileHandle.standardOutput.write(reply)
    exit(0)
}

let arguments = CommandLine.arguments
switch arguments.count > 1 ? arguments[1] : "" {
case "serve":
    serve()
case "request":
    // As root (over SSH): the uid of the user whose helper to ask comes third.
    let uid = arguments.count > 3 ? uid_t(arguments[3]) ?? getuid() : getuid()
    request(arguments.count > 2 ? arguments[2] : "{\"op\":\"status\"}", uid: uid)
case "--version":
    print(helperVersion)
default:
    FileHandle.standardError.write(Data("usage: utm-mcp-helper serve | request '<json>' [uid]\n".utf8))
    exit(2)
}
