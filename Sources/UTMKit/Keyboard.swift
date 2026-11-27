import Foundation

/// The guest's keyboard layout. Text is typed as PC scan codes for this layout, so what
/// arrives doesn't depend on the Mac's own layout (UTM's `input keystroke` uses the Mac's).
public enum KeyboardLayout: String, CaseIterable, Sendable {
    case us
    case gb
}

/// PC AT scan codes, set 1. Extended keys are 0xE0xx; a release is the press code with 0x80 set.
public enum ScanCode {
    static let leftShift = 0x2A
    static let leftCtrl = 0x1D
    static let leftAlt = 0x38
    static let leftWin = 0xE05B

    static func release(_ code: Int) -> Int { code | 0x80 }

    /// Named keys for press_keys. Letters and digits are handled separately.
    static let named: [String: Int] = {
        var keys: [String: Int] = [
            "esc": 0x01, "escape": 0x01,
            "backspace": 0x0E, "tab": 0x0F, "enter": 0x1C, "return": 0x1C, "space": 0x39,
            "capslock": 0x3A, "numlock": 0x45, "scrolllock": 0x46,
            "minus": 0x0C, "equals": 0x0D, "comma": 0x33, "period": 0x34, "slash": 0x35,
            "semicolon": 0x27, "quote": 0x28, "backtick": 0x29, "backslash": 0x2B,
            "leftbracket": 0x1A, "rightbracket": 0x1B,
            "insert": 0xE052, "delete": 0xE053, "del": 0xE053,
            "home": 0xE047, "end": 0xE04F, "pageup": 0xE049, "pagedown": 0xE051,
            "up": 0xE048, "down": 0xE050, "left": 0xE04B, "right": 0xE04D,
            "menu": 0xE05D, "printscreen": 0xE037,
            "ctrl": leftCtrl, "control": leftCtrl, "shift": leftShift, "alt": leftAlt, "option": leftAlt,
            "win": leftWin, "windows": leftWin, "super": leftWin, "cmd": leftWin, "command": leftWin, "meta": leftWin,
            "rightctrl": 0xE01D, "rightshift": 0x36, "rightalt": 0xE038, "altgr": 0xE038,
        ]
        let fKeys = [0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58]
        for (i, code) in fKeys.enumerated() { keys["f\(i + 1)"] = code }
        for (char, code) in zip("1234567890", 0x02...0x0B) { keys[String(char)] = code }
        for (char, code) in letterCodes { keys[String(char)] = code }
        return keys
    }()

    static let modifiers: Set<Int> = [leftCtrl, leftShift, leftAlt, leftWin, 0xE01D, 0x36, 0xE038]

    static let letterCodes: [Character: Int] = {
        var map: [Character: Int] = [:]
        for (row, start) in [("qwertyuiop", 0x10), ("asdfghjkl", 0x1E), ("zxcvbnm", 0x2C)] {
            for (i, char) in row.enumerated() { map[char] = start + i }
        }
        return map
    }()

    /// The key and whether Shift is held, for each character a layout can type.
    static func characterMap(_ layout: KeyboardLayout) -> [Character: (code: Int, shift: Bool)] {
        var map: [Character: (code: Int, shift: Bool)] = [:]
        for (char, code) in letterCodes {
            map[char] = (code, false)
            map[Character(char.uppercased())] = (code, true)
        }
        let digits = Array("1234567890")
        for (i, char) in digits.enumerated() { map[char] = (0x02 + i, false) }
        // Shifted digits, US first
        for (i, char) in Array("!@#$%^&*()").enumerated() { map[char] = (0x02 + i, true) }
        let us: [(Character, Int, Bool)] = [
            ("-", 0x0C, false), ("_", 0x0C, true), ("=", 0x0D, false), ("+", 0x0D, true),
            ("[", 0x1A, false), ("{", 0x1A, true), ("]", 0x1B, false), ("}", 0x1B, true),
            (";", 0x27, false), (":", 0x27, true), ("'", 0x28, false), ("\"", 0x28, true),
            ("`", 0x29, false), ("~", 0x29, true), ("\\", 0x2B, false), ("|", 0x2B, true),
            (",", 0x33, false), ("<", 0x33, true), (".", 0x34, false), (">", 0x34, true),
            ("/", 0x35, false), ("?", 0x35, true),
            (" ", 0x39, false), ("\n", 0x1C, false), ("\t", 0x0F, false),
        ]
        for (char, code, shift) in us { map[char] = (code, shift) }
        if layout == .gb {
            let gb: [(Character, Int, Bool)] = [
                ("\"", 0x03, true), ("£", 0x04, true), ("@", 0x28, true),
                ("#", 0x2B, false), ("~", 0x2B, true),
                ("\\", 0x56, false), ("|", 0x56, true),
                ("`", 0x29, false), ("¬", 0x29, true),
            ]
            for (char, code, shift) in gb { map[char] = (code, shift) }
        }
        map["\r"] = nil
        return map
    }

    /// Scan codes that type `text` on a guest using `layout`. Throws on characters the layout can't type.
    public static func codes(forText text: String, layout: KeyboardLayout) throws -> [Int] {
        let map = characterMap(layout)
        var codes: [Int] = []
        var unsupported: [Character] = []
        for char in text.replacingOccurrences(of: "\r\n", with: "\n") {
            guard let key = map[char] else {
                if !unsupported.contains(char) { unsupported.append(char) }
                continue
            }
            if key.shift { codes.append(leftShift) }
            codes += [key.code, release(key.code)]
            if key.shift { codes.append(release(leftShift)) }
        }
        guard unsupported.isEmpty else {
            let list = unsupported.map { "\"\($0)\"" }.joined(separator: ", ")
            throw ScriptError("Can't type \(list) with the \(layout.rawValue) keyboard layout. Write the text to a file with write_guest_file instead, or type it without those characters.")
        }
        return codes
    }

    /// Scan codes for a combination like "ctrl+alt+delete", "win+r" or "f5".
    public static func codes(forCombo combo: String) throws -> [Int] {
        let names = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !names.isEmpty, !names.contains(where: \.isEmpty) else {
            throw ScriptError("Empty key in \"\(combo)\". Use names joined by +, like ctrl+shift+esc.")
        }
        let keys = try names.map { name -> Int in
            guard let code = named[name] else {
                throw ScriptError("Unknown key \"\(name)\" in \"\(combo)\". Use letters, digits, f1-f12, enter, esc, tab, space, backspace, delete, insert, home, end, pageup, pagedown, up, down, left, right, menu, printscreen, and the modifiers ctrl, shift, alt, win.")
            }
            return code
        }
        return keys + keys.reversed().map(release)
    }
}

extension UTM {
    /// Sends raw scan codes in chunks; UTM waits 20 ms between codes.
    public func sendScanCodes(_ codes: [Int], to vm: VirtualMachine) throws {
        var index = 0
        while index < codes.count {
            let chunk = codes[index ..< min(index + 500, codes.count)]
            let list = chunk.map(String.init).joined(separator: ", ")
            _ = try runner.run(tell(vm, """
                with timeout of 600 seconds
                        input scan code vm codes {\(list)}
                    end timeout
                """))
            index += chunk.count
        }
    }

    public func type(_ text: String, layout: KeyboardLayout, into vm: VirtualMachine) throws {
        try sendScanCodes(try ScanCode.codes(forText: text, layout: layout), to: vm)
    }

    public func press(_ combos: [String], on vm: VirtualMachine) throws {
        let codes = try combos.flatMap { try ScanCode.codes(forCombo: $0) }
        try sendScanCodes(codes, to: vm)
    }
}

public enum MouseButton: String, CaseIterable, Sendable {
    case left, right, middle
}

extension UTM {
    /// Clicks at a point in screenshot pixels (see `ScreenScale`).
    public func click(_ vm: VirtualMachine, x: Int, y: Int, button: MouseButton = .left, count: Int = 1) throws {
        let (gx, gy) = try guestPoint(x, y, on: vm)
        let one = "input mouse click vm at {\(gx), \(gy)} with mouse button \(button.rawValue)"
        _ = try runner.run(tell(vm, Array(repeating: one, count: max(1, min(count, 3))).joined(separator: "\n    ")))
    }
}
