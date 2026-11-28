import CoreGraphics
import Foundation
import ImageIO
import CoreML
import Vision

/// A piece of text found on a VM's screen, in screenshot pixels (origin top left), the same
/// coordinates `click` takes.
public struct TextOnScreen: Codable, Equatable, Sendable {
    /// The text that matched (or the whole line when listing everything).
    public let text: String
    /// The whole line it's part of.
    public let line: String
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public var centerX: Int { x + width / 2 }
    public var centerY: Int { y + height / 2 }
    public let confidence: Double
    /// True when no exact match was found and this is a close one (a letter or two misread).
    public var approximate: Bool?

    public init(text: String, line: String, x: Int, y: Int, width: Int, height: Int, confidence: Double, approximate: Bool? = nil) {
        self.text = text; self.line = line
        self.x = x; self.y = y; self.width = width; self.height = height
        self.confidence = confidence
        self.approximate = approximate
    }

    enum CodingKeys: String, CodingKey { case text, line, x, y, width, height, centerX, centerY, confidence }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        if line != text { try c.encode(line, forKey: .line) }
        try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
        try c.encode(width, forKey: .width); try c.encode(height, forKey: .height)
        try c.encode(centerX, forKey: .centerX); try c.encode(centerY, forKey: .centerY)
        try c.encode((confidence * 100).rounded() / 100, forKey: .confidence)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? text
        x = try c.decode(Int.self, forKey: .x); y = try c.decode(Int.self, forKey: .y)
        width = try c.decode(Int.self, forKey: .width); height = try c.decode(Int.self, forKey: .height)
        confidence = try c.decode(Double.self, forKey: .confidence)
    }

    /// The same text with its box in screenshot pixels.
    func scaled(_ size: ScreenScale) -> TextOnScreen {
        guard size.scale < 1 else { return self }
        return TextOnScreen(text: text, line: line, x: size.toScreenshot(x), y: size.toScreenshot(y),
                            width: max(1, size.toScreenshot(width)), height: max(1, size.toScreenshot(height)),
                            confidence: confidence, approximate: approximate)
    }

    /// Whether the whole line is the query (ignoring case, accents and outer spaces/punctuation).
    public func isWholeLine(_ query: String) -> Bool {
        ScreenReader.normalized(line).trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespaces))
            == ScreenReader.normalized(query).trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespaces))
    }
}

/// Reads text in screenshots with Apple's Vision framework (on the Mac, offline).
public enum ScreenReader {
    /// Small UI text reads better enlarged. 2× suits a 1024×768 VM screen.
    static let scale: CGFloat = 2

    /// Every line of text in `png`, or with `query`, each place the query appears (ignoring case
    /// and accents), top to bottom then left to right.
    public static func read(png: Data, query: String? = nil) throws -> [TextOnScreen] {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ScriptError("The screenshot isn't an image Vision can read.")
        }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        func makeRequest() -> VNRecognizeTextRequest {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false  // UI labels, file names and code aren't prose
            // Latin-script languages only. Even so Vision sometimes returns a Cyrillic "о" in "OK",
            // so lookalike letters are swapped back too (see `latinised`).
            request.recognitionLanguages = ["en-GB", "en-US", "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR"]
            return request
        }
        let big = enlarged(image)
        var request = makeRequest()
        do {
            try VNImageRequestHandler(cgImage: big, options: [:]).perform([request])
        } catch {
            // Vision's Neural Engine model now and then fails to load in a long-running process
            // (seen live: e5rtError ... 13). Once more on the CPU, which doesn't use it.
            request = makeRequest()
            if let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { return true } else { return false } }) {
                try? request.setComputeDevice(cpu, for: .main)
            }
            try VNImageRequestHandler(cgImage: big, options: [:]).perform([request])
        }

        func pixels(_ box: CGRect) -> (Int, Int, Int, Int) {
            // Vision boxes are 0…1 with the origin at the bottom left.
            (Int((box.minX * width).rounded()), Int(((1 - box.maxY) * height).rounded()),
             Int((box.width * width).rounded()), Int((box.height * height).rounded()))
        }

        var found: [TextOnScreen] = []
        var near: [TextOnScreen] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let raw = candidate.string
            // One character for one, so offsets in `line` are offsets in `raw` (Vision's string).
            let line = latinised(raw)
            guard let query, !query.isEmpty else {
                let (x, y, w, h) = pixels(observation.boundingBox)
                found.append(TextOnScreen(text: line, line: line, x: x, y: y, width: w, height: h, confidence: Double(candidate.confidence)))
                continue
            }
            func add(_ range: Range<String.Index>, to list: inout [TextOnScreen], approximate: Bool?) {
                let start = line.distance(from: line.startIndex, to: range.lowerBound), length = line.distance(from: range.lowerBound, to: range.upperBound)
                let rawStart = raw.index(raw.startIndex, offsetBy: start)
                let rawRange = rawStart ..< raw.index(rawStart, offsetBy: length)
                let box = (try? candidate.boundingBox(for: rawRange))??.boundingBox ?? observation.boundingBox
                let (x, y, w, h) = pixels(box)
                list.append(TextOnScreen(text: String(line[range]), line: line, x: x, y: y, width: w, height: h,
                                         confidence: Double(candidate.confidence), approximate: approximate))
            }
            for range in closeRanges(of: query, in: line) { add(range, to: &near, approximate: true) }
            for range in ranges(of: query, in: line) {
                let start = line.distance(from: line.startIndex, to: range.lowerBound), length = line.distance(from: range.lowerBound, to: range.upperBound)
                let rawStart = raw.index(raw.startIndex, offsetBy: start)
                let rawRange = rawStart ..< raw.index(rawStart, offsetBy: length)
                let box = (try? candidate.boundingBox(for: rawRange))??.boundingBox ?? observation.boundingBox
                let (x, y, w, h) = pixels(box)
                found.append(TextOnScreen(text: String(line[range]), line: line, x: x, y: y, width: w, height: h, confidence: Double(candidate.confidence)))
            }
        }
        // Small text over a picture is easily misread by a letter or two: with no exact match,
        // the close ones are returned, marked approximate.
        if found.isEmpty, query != nil { found = near }
        return found.sorted { abs($0.y - $1.y) > max($0.height, $1.height) / 2 ? $0.y < $1.y : $0.x < $1.x }
    }

    /// Where `query` appears in `line`, ignoring case, accents and runs of spaces.
    static func ranges(of query: String, in line: String) -> [Range<String.Index>] {
        let words = query.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty,
              let pattern = try? NSRegularExpression(pattern: words.joined(separator: "\\s+"), options: [.caseInsensitive]) else { return [] }
        // Match accent-insensitively on a folded copy; folding keeps one character per character
        // for Latin text, so the offsets carry over. Fall back to the line itself when it doesn't.
        let folded = line.folding(options: [.diacriticInsensitive], locale: nil)
        let haystack = folded.count == line.count ? folded : line
        return pattern.matches(in: haystack, range: NSRange(haystack.startIndex..., in: haystack)).compactMap { match in
            guard let r = Range(match.range, in: haystack) else { return nil }
            let lower = line.index(line.startIndex, offsetBy: haystack.distance(from: haystack.startIndex, to: r.lowerBound))
            let upper = line.index(lower, offsetBy: haystack.distance(from: r.lowerBound, to: r.upperBound))
            return lower ..< upper
        }
    }

    /// Runs of words in `line` that read as `query` with at most about one character in five
    /// wrong (and never more than 3), ignoring case and accents. Only queries of 4+ letters.
    static func closeRanges(of query: String, in line: String) -> [Range<String.Index>] {
        let target = Array(normalized(query))
        let wordCount = query.split(whereSeparator: \.isWhitespace).count
        guard target.count >= 4, wordCount > 0 else { return [] }
        let allowed = min(3, max(1, target.count / 5))
        var words: [Range<String.Index>] = []
        var index = line.startIndex
        while index < line.endIndex {
            if line[index].isWhitespace { index = line.index(after: index); continue }
            var end = index
            while end < line.endIndex && !line[end].isWhitespace { end = line.index(after: end) }
            words.append(index ..< end)
            index = end
        }
        guard words.count >= wordCount else { return [] }
        var out: [Range<String.Index>] = []
        for first in 0 ... words.count - wordCount {
            let range = words[first].lowerBound ..< words[first + wordCount - 1].upperBound
            let candidate = Array(normalized(String(line[range])))
            if abs(candidate.count - target.count) <= allowed && editDistance(candidate, target) <= allowed { out.append(range) }
        }
        return out
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let old = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = old
            }
        }
        return row[b.count]
    }

    /// Cyrillic and Greek letters that look like Latin ones, as the Latin letter.
    static let lookalikes: [Character: Character] = [
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "і": "i", "ј": "j", "ѕ": "s", "ԁ": "d", "ԛ": "q", "ԝ": "w",
        "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T", "Х": "X", "У": "Y", "І": "I", "Ј": "J", "Ѕ": "S",
        "ο": "o", "α": "a", "ν": "v", "ρ": "p", "ι": "i", "κ": "k",
        "Α": "A", "Β": "B", "Ε": "E", "Ζ": "Z", "Η": "H", "Ι": "I", "Κ": "K", "Μ": "M", "Ν": "N", "Ο": "O", "Ρ": "P", "Τ": "T", "Υ": "Y", "Χ": "X",
    ]

    /// `text` with lookalike Cyrillic/Greek letters made Latin, when it has Latin letters (so a
    /// real Russian or Greek line is left alone). Keeps one character per character.
    static func latinised(_ text: String) -> String {
        guard text.contains(where: { $0.isASCII && $0.isLetter }),
              text.contains(where: { lookalikes[$0] != nil }) else { return text }
        return String(text.map { lookalikes[$0] ?? $0 })
    }

    /// Loads Vision's text models. The first recognition in a process takes up to about 30 s (seen
    /// live: 29 s, then 0.8 s), far longer than a boot prompt waits, so do this before starting a VM
    /// whose screen has to be watched straight away.
    public static func warmUp() {
        guard let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-GB", "en-US", "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR"]
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func enlarged(_ image: CGImage) -> CGImage {
        let w = Int(CGFloat(image.width) * scale), h = Int(CGFloat(image.height) * scale)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage() ?? image
    }
}

extension UTM {
    /// Text on `vm`'s screen now (see `ScreenReader.read`).
    /// Positions are in screenshot pixels (see `ScreenScale`); the text is read at full size.
    public func findText(_ query: String?, on vm: VirtualMachine, wake: Bool = true) throws -> [TextOnScreen] {
        let png = try screenshot(vm, wake: wake)
        let (w, h) = Self.pixelSize(png) ?? (0, 0)
        let size = ScreenScale(width: w, height: h)
        ScreenSizes.shared.set(vm, size)
        return try ScreenReader.read(png: png, query: query).map { $0.scaled(size) }
    }

    /// Waits until `query` is on screen (or, with `gone`, no longer is). Returns the matches when
    /// it appeared (empty when it went), or nil if `timeout` passed first.
    public func waitForText(_ query: String, gone: Bool = false, on vm: VirtualMachine, timeout: TimeInterval,
                            every interval: TimeInterval = 2, wake allowWake: Bool = true) throws -> (matches: [TextOnScreen], seconds: Int)? {
        let start = Date()
        var lastWake = Date.distantPast
        while true {
            // Keep the display awake, but don't tap a key on every look.
            let wake = allowWake && Date().timeIntervalSince(lastWake) > 60
            if wake { lastWake = Date() }
            // Only exact matches count: a close one ("Text" for "Next") isn't the text arriving.
            let matches = try findText(query, on: vm, wake: wake).filter { $0.approximate != true }
            if gone ? matches.isEmpty : !matches.isEmpty {
                return (matches, Int(Date().timeIntervalSince(start).rounded()))
            }
            let left = timeout - Date().timeIntervalSince(start)
            if left <= 0 { return nil }
            try CallContext.pause(min(interval, left))
        }
    }
}
