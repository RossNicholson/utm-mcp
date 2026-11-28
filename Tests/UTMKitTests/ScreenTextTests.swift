import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import UTMKit

@Test func matchesIgnoringCaseAccentsAndSpaces() {
    let line = "Café   Settings and SETTINGS"
    let ranges = ScreenReader.ranges(of: "settings", in: line)
    #expect(ranges.map { String(line[$0]) } == ["Settings", "SETTINGS"])
    #expect(ScreenReader.ranges(of: "cafe settings", in: line).map { String(line[$0]) } == ["Café   Settings"])
    #expect(ScreenReader.ranges(of: "(x)", in: "a (x) b").count == 1, "regex characters are literal")
    #expect(ScreenReader.ranges(of: "   ", in: "abc").isEmpty)
}

@Test func wholeLineMatchIgnoresCaseAndPunctuation() {
    let button = TextOnScreen(text: "Next", line: "Next >", x: 0, y: 0, width: 10, height: 10, confidence: 1)
    #expect(button.isWholeLine("next"))
    let sentence = TextOnScreen(text: "next", line: "Click next to continue", x: 0, y: 0, width: 10, height: 10, confidence: 1)
    #expect(!sentence.isWholeLine("next"))
}

/// A white 1024×768 PNG with black text drawn at the given top-left positions.
func screen(_ items: [(String, CGFloat, CGFloat, CGFloat)]) -> Data {
    let w = 1024, h = 768
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for (string, x, top, size) in items {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributed = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ])
        ctx.textPosition = CGPoint(x: x, y: CGFloat(h) - top - size)  // CG's origin is bottom left
        CTLineDraw(CTLineCreateWithAttributedString(attributed), ctx)
    }
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

/// Runs Vision on a GCD thread. Its synchronous perform waits on work that needs a Swift
/// concurrency thread, so calling it from a test (which runs on that small pool) can deadlock
/// on a machine with few cores, as GitHub's 3-core runners did. The server runs calls on its own
/// queue, so it isn't affected.
func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try work() }) }
    }
}

@Test func readsTextWhereItWasDrawn() async throws {
    let png = screen([("Install Wizard", 100, 80, 28), ("Cancel", 600, 600, 14), ("Install", 800, 600, 14)])
    let all = try await offPool { try ScreenReader.read(png: png) }
    #expect(all.map(\.text).contains("Install Wizard"))

    let install = try await offPool { try ScreenReader.read(png: png, query: "install") }
    #expect(install.count == 2)
    // Sorted top to bottom: the title first, then the small button
    #expect(install[0].line == "Install Wizard")
    #expect(install[0].text == "Install")
    #expect(abs(install[0].x - 100) < 8 && abs(install[0].y - 80) < 14)
    // The title's match box covers only "Install", not the whole line
    #expect(install[0].width < 150)
    #expect(abs(install[1].centerX - 822) < 20 && abs(install[1].centerY - 608) < 10)
    #expect(install[1].isWholeLine("install") && !install[0].isWholeLine("install"))

    #expect(try await offPool { try ScreenReader.read(png: png, query: "Finish") }.isEmpty)
}

@Test func encodesCentresAndHidesRepeatedLine() throws {
    let found = TextOnScreen(text: "OK", line: "OK", x: 10, y: 20, width: 30, height: 10, confidence: 0.987)
    let json = String(decoding: try JSONEncoder().encode(found), as: UTF8.self)
    #expect(json.contains("\"centerX\":25") && json.contains("\"centerY\":25"))
    #expect(!json.contains("\"line\""))
    #expect(json.contains("0.99"))
}

@Test func readOnlyAllowsTheLookingTextTools() {
    #expect(Policy(readOnly: true).offers("find_text"))
    #expect(Policy(readOnly: true).offers("find_text"))
    #expect(!Policy(readOnly: true).offers("click"))
}

@Test func lookalikeLettersBecomeLatin() {
    #expect(ScreenReader.latinised("\u{043E}K") == "oK")          // Cyrillic о, as Vision read "OK"
    #expect(ScreenReader.latinised("Сancel") == "Cancel")        // Cyrillic С
    #expect(ScreenReader.latinised("Отмена") == "Отмена", "all-Cyrillic text is left alone")
    #expect(ScreenReader.ranges(of: "ok", in: ScreenReader.latinised("\u{043E}K")).count == 1)
}

// Vision reads small text differently on GitHub's virtual Macs (no Neural Engine), so this one
// only runs on real hardware.
@Test(.disabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "Vision differs on virtual CI Macs"))
func readsTheRealWindowsDialog() async throws {
    // A real winver screenshot from Windows 11 Dev (1024×768), checked in as a fixture.
    let url = Bundle.module.url(forResource: "winver", withExtension: "png", subdirectory: "Fixtures")!
    let png = try Data(contentsOf: url)
    let ok = try await offPool { try ScreenReader.read(png: png, query: "OK") }
    #expect(ok.count == 1)
    #expect(ok.first?.text == "oK" || ok.first?.text == "OK")
    #expect(try await offPool { try ScreenReader.read(png: png, query: "Version 26H2") }.count == 1)
}

@Test func closeMatchesAllowAFewMisreadLetters() {
    let line = "Regydle Bin  Learn about"
    let hits = ScreenReader.closeRanges(of: "Recycle Bin", in: line)
    #expect(hits.map { String(line[$0]) } == ["Regydle Bin"])
    #expect(ScreenReader.closeRanges(of: "Cancel", in: "Install now").isEmpty)
    #expect(ScreenReader.closeRanges(of: "OK", in: "On").isEmpty)  // too short to guess
    #expect(ScreenReader.editDistance(Array("kitten"), Array("sitting")) == 3)
}
