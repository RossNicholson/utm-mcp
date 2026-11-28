import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: Screenshot pixels

/// Screenshots are scaled down to what a model sees without resizing them itself (Claude shrinks
/// images past 1568 pixels or about 1.15 megapixels), so the pixel a model picks in a screenshot
/// is the pixel that gets clicked. Every tool that takes or gives a screen position (screenshot,
/// find_text, click, mouse) works in these screenshot pixels; they're turned into the guest's
/// real pixels using the screen size last seen for that VM.
public struct ScreenScale: Equatable, Sendable {
    public let width: Int, height: Int
    public let scale: Double

    public static let maxEdge = 1280.0
    public static let maxPixels = 1_150_000.0

    public init(width: Int, height: Int) {
        self.width = width; self.height = height
        let w = Double(max(width, 1)), h = Double(max(height, 1))
        scale = min(1, Self.maxEdge / max(w, h), (Self.maxPixels / (w * h)).squareRoot())
    }

    /// The screenshot's size.
    public var scaledWidth: Int { Int((Double(width) * scale).rounded()) }
    public var scaledHeight: Int { Int((Double(height) * scale).rounded()) }

    /// A screenshot pixel as a guest pixel.
    public func toGuest(_ x: Int, _ y: Int) -> (Int, Int) {
        (min(width - 1, max(0, Int((Double(x) / scale).rounded()))), min(height - 1, max(0, Int((Double(y) / scale).rounded()))))
    }

    /// A guest-pixel length or position in screenshot pixels.
    public func toScreenshot(_ value: Int) -> Int { Int((Double(value) * scale).rounded()) }
}

/// The screen size last seen for each VM.
final class ScreenSizes: @unchecked Sendable {
    static let shared = ScreenSizes()
    private let lock = NSLock()
    private var sizes: [String: ScreenScale] = [:]
    func set(_ vm: VirtualMachine, _ size: ScreenScale) { lock.withLock { sizes[vm.id] = size } }
    func get(_ vm: VirtualMachine) -> ScreenScale? { lock.withLock { sizes[vm.id] } }
}

public struct Screenshot: Sendable {
    /// The image in screenshot pixels: JPEG unless PNG was asked for.
    public let data: Data
    public let mimeType: String
    public let size: ScreenScale
}

extension UTM {
    static func pixelSize(_ png: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// The screen scaled to `size` as PNG, or with `smallest`, as JPEG when that's smaller (a
    /// desktop's JPEG is about a fifth of its PNG, and MCP apps limit how big a result may be;
    /// a text console is smaller as PNG).
    static func encoded(_ png: Data, to size: ScreenScale, smallest: Bool) -> Data {
        let scaled = resized(png, to: size)
        guard smallest, let source = CGImageSourceCreateWithData(scaled as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return scaled }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return scaled }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) && out.length < scaled.count ? out as Data : scaled
    }

    static func resized(_ png: Data, to size: ScreenScale) -> Data {
        guard size.scale < 1, let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: size.scaledWidth, height: size.scaledHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return png }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.scaledWidth, height: size.scaledHeight))
        let out = NSMutableData()
        guard let scaled = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return png }
        CGImageDestinationAddImage(destination, scaled, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : png
    }

    /// The VM's screen, scaled to screenshot pixels. Remembers its real size for clicks.
    public func scaledScreenshot(_ vm: VirtualMachine, wake: Bool = true, smallest: Bool = true) throws -> Screenshot {
        let png = try screenshot(vm, wake: wake)
        let (w, h) = Self.pixelSize(png) ?? (0, 0)
        let size = ScreenScale(width: w, height: h)
        ScreenSizes.shared.set(vm, size)
        let data = Self.encoded(png, to: size, smallest: smallest)
        let isJPEG = data.starts(with: [0xFF, 0xD8])
        return Screenshot(data: data, mimeType: isJPEG ? "image/jpeg" : "image/png", size: size)
    }

    /// The VM's screen size as last seen, looking now if it hasn't been yet.
    public func screenSize(of vm: VirtualMachine) throws -> ScreenScale {
        if let known = ScreenSizes.shared.get(vm) { return known }
        return try scaledScreenshot(vm, wake: false, smallest: false).size
    }

    /// A screenshot pixel as the guest's own pixel.
    func guestPoint(_ x: Int, _ y: Int, on vm: VirtualMachine) throws -> (Int, Int) {
        try screenSize(of: vm).toGuest(x, y)
    }
}

// MARK: Mouse in Windows

public enum MouseAction: Sendable, Equatable {
    case move(x: Int, y: Int)
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int, button: MouseButton)
    /// Positive `down` scrolls down, positive `right` scrolls right, in wheel notches.
    case scroll(x: Int?, y: Int?, down: Int, right: Int)
}

extension UTM {
    /// PowerShell that does `action` (in guest pixels) with Windows' own input, in the signed-in
    /// user's session. DPI aware, so the pixels are the screen's real ones, as in a screenshot.
    static func mouseScript(_ action: MouseAction) -> String {
        var steps: [String] = []
        switch action {
        case .move(let x, let y):
            steps = ["[UtmMouse]::Move(\(x), \(y))"]
        case .drag(let x1, let y1, let x2, let y2, let button):
            let (down, up) = switch button { case .left: ("0x0002", "0x0004"); case .right: ("0x0008", "0x0010"); case .middle: ("0x0020", "0x0040") }
            steps = [
                "[UtmMouse]::Move(\(x1), \(y1)); Start-Sleep -Milliseconds 150",
                "[UtmMouse]::Button(\(down)); Start-Sleep -Milliseconds 150",
                "foreach ($i in 1..24) { [UtmMouse]::Move([int](\(x1) + (\(x2 - x1)) * $i / 24), [int](\(y1) + (\(y2 - y1)) * $i / 24)); Start-Sleep -Milliseconds 20 }",
                "Start-Sleep -Milliseconds 150; [UtmMouse]::Button(\(up))",
            ]
        case .scroll(let x, let y, let down, let right):
            if let x, let y { steps.append("[UtmMouse]::Move(\(x), \(y)); Start-Sleep -Milliseconds 100") }
            // One notch is 120; the wheel's positive direction is up (and right for the tilt wheel).
            if down != 0 { steps.append("foreach ($i in 1..\(abs(down))) { [UtmMouse]::Wheel(\(down > 0 ? -120 : 120), $false); Start-Sleep -Milliseconds 30 }") }
            if right != 0 { steps.append("foreach ($i in 1..\(abs(right))) { [UtmMouse]::Wheel(\(right > 0 ? 120 : -120), $true); Start-Sleep -Milliseconds 30 }") }
        }
        return """
            $ErrorActionPreference = 'Stop'
            Add-Type @'
            using System; using System.Runtime.InteropServices;
            public static class UtmMouse {
                [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
                [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
                [DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, int data, UIntPtr extra);
                static UtmMouse() { SetProcessDPIAware(); }
                public static void Move(int x, int y) { SetCursorPos(x, y); }
                public static void Button(uint flags) { mouse_event(flags, 0, 0, 0, UIntPtr.Zero); }
                public static void Wheel(int delta, bool horizontal) { mouse_event(horizontal ? 0x1000u : 0x0800u, 0, 0, delta, UIntPtr.Zero); }
            }
            '@
            \(steps.joined(separator: "\n"))
            'done'
            """
    }

    /// Moves, drags or scrolls with the mouse in a Windows guest. Positions are screenshot pixels.
    public func mouse(_ action: MouseAction, elevated: Bool = false, in vm: VirtualMachine) throws {
        if Self.usesSSH(vm) { return try macMouse(action, in: vm) }
        func point(_ x: Int, _ y: Int) throws -> (Int, Int) { try guestPoint(x, y, on: vm) }
        let real: MouseAction
        switch action {
        case .move(let x, let y):
            let (gx, gy) = try point(x, y); real = .move(x: gx, y: gy)
        case .drag(let x1, let y1, let x2, let y2, let button):
            let (a, b) = try point(x1, y1), (c, d) = try point(x2, y2)
            real = .drag(fromX: a, fromY: b, toX: c, toY: d, button: button)
        case .scroll(let x, let y, let down, let right):
            if let x, let y { let (gx, gy) = try point(x, y); real = .scroll(x: gx, y: gy, down: down, right: right) }
            else { real = action }
        }
        let result = try runAsUser(Self.mouseScript(real), shell: .powershell, elevated: elevated, timeout: 60, in: vm)
        guard result.exited, result.exitCode == 0, result.stdout.contains("done") else {
            throw ScriptError("The mouse action didn't run in \(vm.name)'s desktop session: \((result.note ?? "") + " " + result.stdout + result.stderr)".trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

// MARK: Keyboard layout and pasting

/// Keyboard layouts found in Windows guests, by VM.
final class GuestLayouts: @unchecked Sendable {
    static let shared = GuestLayouts()
    private let lock = NSLock()
    private var layouts: [String: (id: String?, when: Date)] = [:]
    func set(_ vm: VirtualMachine, _ id: String?) { lock.withLock { layouts[vm.id] = (id, Date()) } }
    /// .some(nil): looked recently and found none. Asked again after 5 minutes either way, as the
    /// user can change layouts.
    func get(_ vm: VirtualMachine) -> String?? {
        lock.withLock {
            guard let known = layouts[vm.id], Date().timeIntervalSince(known.when) <= 300 else { return .none }
            return .some(known.id)
        }
    }
}

extension UTM {
    /// The signed-in Windows user's first keyboard layout id, e.g. 00000809 (UK) or 00000409 (US),
    /// read as SYSTEM from their registry. nil when nobody's signed in or it isn't Windows.
    public func windowsKeyboardLayout(of vm: VirtualMachine) -> String? {
        if let known = GuestLayouts.shared.get(vm) { return known }
        guard vm.status == "started" else { return nil }
        guard let result = try? run("""
            $p = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Select-Object -First 1
            if ($p) { $sid = (Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid).Sid
                $k = "Registry::HKEY_USERS\\$sid\\Keyboard Layout"
                $id = (Get-ItemProperty -LiteralPath "$k\\Preload" -ErrorAction SilentlyContinue).'1'
                # A UK keyboard with US English, Dvorak and the like are substitutes for the language's own layout.
                $sub = if ($id) { (Get-ItemProperty -LiteralPath "$k\\Substitutes" -ErrorAction SilentlyContinue).$id }
                if ($sub) { $sub } else { $id } }
            """, shell: .powershell, timeout: 30, in: vm), result.exitCode == 0 else {
            GuestLayouts.shared.set(vm, nil)
            return nil
        }
        let id = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.count == 8, id.allSatisfy(\.isHexDigit) else {
            GuestLayouts.shared.set(vm, nil)
            return nil
        }
        GuestLayouts.shared.set(vm, id)
        return id
    }

    /// The signed-in macOS user's keyboard layout name (e.g. "British", "U.S.", "ABC"), or nil.
    public func macKeyboardLayout(of vm: VirtualMachine) -> String? {
        if let known = GuestLayouts.shared.get(vm) { return known }
        guard vm.status == "started", let result = try? macRun("""
            defaults read com.apple.HIToolbox AppleSelectedInputSources 2>/dev/null | grep '"KeyboardLayout Name"' | head -1 | sed 's/.*= //; s/;$//; s/"//g'
            """, shell: .sh, arguments: [], input: nil, timeout: 30, asUser: true, in: vm), result.exitCode == 0 else {
            GuestLayouts.shared.set(vm, nil)
            return nil
        }
        let name = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        GuestLayouts.shared.set(vm, name.isEmpty ? nil : name)
        return name.isEmpty ? nil : name
    }

    /// The scan-code layout for a macOS keyboard layout name, if it's one utm-mcp can type with.
    public static func layout(forMacName name: String) -> KeyboardLayout? {
        switch name {
        case "U.S.", "US", "ABC", "U.S. International - PC": return name.contains("International") ? nil : .us
        case "British", "British - PC", "ABC - UK": return .gb
        default: return nil
        }
    }

    /// The scan-code layout for a Windows keyboard layout id, if it's one utm-mcp can type with.
    /// Only the plain layouts: 00010409 (Dvorak), 00020409 (US International) and the like aren't.
    public static func layout(forWindowsID id: String) -> KeyboardLayout? {
        switch id.uppercased() {
        case "00000409": return .us
        case "00000809": return .gb
        default: return nil
        }
    }

    /// Whether every character of `text` is on `layout`'s keys.
    public static func canType(_ text: String, layout: KeyboardLayout) -> Bool {
        (try? ScanCode.codes(forText: text, layout: layout)) != nil
    }

    /// Types `text` by putting it on the signed-in user's clipboard and pressing Ctrl+V: any
    /// characters, whatever the keyboard layout. Windows guests.
    public func paste(_ text: String, into vm: VirtualMachine) throws {
        if Self.usesSSH(vm) {
            let result = try macRun("pbcopy && echo set", shell: .sh, arguments: [], input: text, timeout: 60, asUser: true, in: vm)
            guard result.exited, result.exitCode == 0, result.stdout.contains("set") else {
                throw ScriptError("Couldn't put the text on \(vm.name)'s clipboard: \(result.stderr)")
            }
            try CallContext.pause(0.3)  // the app sees the new clipboard
            return try press(["cmd+v"], on: vm)
        }
        let result = try runAsUser("Set-Clipboard -Value ([Console]::In.ReadToEnd()); 'set'", shell: .powershell, input: text,
                                   elevated: false, timeout: 60, in: vm)
        guard result.exited, result.exitCode == 0, result.stdout.contains("set") else {
            throw ScriptError("Couldn't put the text on \(vm.name)'s clipboard: \((result.note ?? "") + " " + result.stderr)".trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try press(["ctrl+v"], on: vm)
    }
}
