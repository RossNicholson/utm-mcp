// Draws the utm-mcp icon: a waving computer with a face, with a second VM screen
// behind it, in the rubber-hose style of the other apps' mascots (thick ink
// outlines, house pastels, big eyes, white glove) on a lilac squircle.
//
// Usage: swift scripts/render-icon.swift docs/icon.png [pixels]

import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

enum Palette {
    static let ink = Color(hex: 0x232428)
    static let peach = Color(hex: 0xF6C3B4)
    static let peachShade = Color(hex: 0xE9A897)
    static let periwinkle = Color(hex: 0xC3C7F6)
    static let periwinkleShade = Color(hex: 0xA9AEEB)
    static let mint = Color(hex: 0xC2E6D6)
    static let mintShade = Color(hex: 0xA8D8C2)
    static let lilac = Color(hex: 0xDCD2F0)
    static let lilacLight = Color(hex: 0xECE6F8)
    static let cream = Color(hex: 0xFBF6E9)
    static let creamShade = Color(hex: 0xEFE6CF)
    static let blush = Color(hex: 0xF6C3B4)
}

struct Mascot: View {
    var size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 100
            context.scaleBy(x: scale, y: scale)
            draw(in: &context)
        }
        .frame(width: size, height: size)
    }

    private func draw(in context: inout GraphicsContext) {
        let ink = Palette.ink
        let outline = StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)

        // The second VM, behind and to the top right: a peach screen showing a little window
        let back = Path(roundedRect: CGRect(x: 50, y: 14, width: 36, height: 28), cornerRadius: 6)
        context.fill(back, with: .color(Palette.peach))
        context.drawLayer { layer in
            layer.clip(to: back)
            layer.fill(Path(CGRect(x: 72, y: 14, width: 14, height: 28)), with: .color(Palette.peachShade))
        }
        context.stroke(back, with: .color(ink), style: outline)
        let backScreen = Path(roundedRect: CGRect(x: 55, y: 19, width: 26, height: 18), cornerRadius: 3)
        context.fill(backScreen, with: .color(Palette.cream))
        context.stroke(backScreen, with: .color(ink), lineWidth: 2)
        // Window title-bar dots
        for x in [58.5, 62.5, 66.5] {
            context.fill(Path(ellipseIn: CGRect(x: x, y: 22, width: 2.6, height: 2.6)), with: .color(ink))
        }
        var titleBar = Path()
        titleBar.move(to: CGPoint(x: 55.5, y: 26.5))
        titleBar.addLine(to: CGPoint(x: 80.5, y: 26.5))
        context.stroke(titleBar, with: .color(ink.opacity(0.6)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))

        // The stand
        let neck = Path(roundedRect: CGRect(x: 44, y: 70, width: 12, height: 9), cornerRadius: 2)
        context.fill(neck, with: .color(Palette.periwinkle))
        context.stroke(neck, with: .color(ink), style: outline)
        let base = Path(roundedRect: CGRect(x: 33, y: 78, width: 34, height: 7), cornerRadius: 3.5)
        context.fill(base, with: .color(Palette.periwinkle))
        context.drawLayer { layer in
            layer.clip(to: base)
            layer.fill(Path(CGRect(x: 33, y: 82, width: 34, height: 3)), with: .color(Palette.periwinkleShade))
        }
        context.stroke(base, with: .color(ink), style: outline)

        // The main computer: cream bezel, mint screen
        let bezel = Path(roundedRect: CGRect(x: 22, y: 30, width: 56, height: 42), cornerRadius: 8)
        context.fill(bezel, with: .color(Palette.cream))
        context.drawLayer { layer in
            layer.clip(to: bezel)
            layer.fill(Path(CGRect(x: 22, y: 64, width: 56, height: 8)), with: .color(Palette.creamShade))
        }
        context.stroke(bezel, with: .color(ink), style: outline)
        // A little power light
        context.fill(Path(ellipseIn: CGRect(x: 66, y: 65.5, width: 4, height: 4)), with: .color(Color(hex: 0x4FAE87)))
        context.stroke(Path(ellipseIn: CGRect(x: 66, y: 65.5, width: 4, height: 4)), with: .color(ink), lineWidth: 1.4)

        let screen = Path(roundedRect: CGRect(x: 27, y: 35, width: 46, height: 28), cornerRadius: 5)
        context.fill(screen, with: .color(Palette.mint))
        context.drawLayer { layer in
            layer.clip(to: screen)
            layer.fill(Path(ellipseIn: CGRect(x: 44, y: 44, width: 44, height: 30)), with: .color(Palette.mintShade))
        }
        // Screen shine
        var shine = Path()
        shine.move(to: CGPoint(x: 31, y: 44))
        shine.addQuadCurve(to: CGPoint(x: 36, y: 38.5), control: CGPoint(x: 31.5, y: 39.5))
        context.stroke(shine, with: .color(.white), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        context.stroke(screen, with: .color(ink), lineWidth: 2.2)

        // Face on the screen
        for x in [38.5, 53.5] {
            let eye = Path(ellipseIn: CGRect(x: x, y: 40, width: 8, height: 10.5))
            context.fill(eye, with: .color(.white))
            context.stroke(eye, with: .color(ink), lineWidth: 2)
            context.fill(Path(ellipseIn: CGRect(x: x + 2.3, y: 43.2, width: 4.8, height: 6.4)), with: .color(ink))
            context.fill(Path(ellipseIn: CGRect(x: x + 3.2, y: 43.9, width: 1.8, height: 1.8)), with: .color(.white))
        }
        for x in [32.5, 60.5] {
            context.fill(Path(ellipseIn: CGRect(x: x, y: 52.5, width: 7, height: 3.6)), with: .color(Palette.blush))
        }
        var mouth = Path()
        mouth.move(to: CGPoint(x: 44.5, y: 54))
        mouth.addQuadCurve(to: CGPoint(x: 54.5, y: 54), control: CGPoint(x: 49.5, y: 60))
        context.stroke(mouth, with: .color(ink), style: StrokeStyle(lineWidth: 2, lineCap: .round))

        // Waving rubber-hose arm with a white glove, from the computer's left side
        var arm = Path()
        arm.move(to: CGPoint(x: 23, y: 58))
        arm.addCurve(to: CGPoint(x: 13, y: 38),
                     control1: CGPoint(x: 14, y: 60),
                     control2: CGPoint(x: 10, y: 48))
        context.stroke(arm, with: .color(ink), style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
        let glove = Path(ellipseIn: CGRect(x: 6.5, y: 27, width: 13, height: 12.5))
        context.fill(glove, with: .color(.white))
        context.stroke(glove, with: .color(ink), lineWidth: 2.2)
        let thumb = Path(ellipseIn: CGRect(x: 16, y: 31, width: 6, height: 5.5))
        context.fill(thumb, with: .color(.white))
        context.stroke(thumb, with: .color(ink), lineWidth: 2)
        for dx in [10.5, 13.5] {
            var crease = Path()
            crease.move(to: CGPoint(x: dx, y: 29.5))
            crease.addLine(to: CGPoint(x: dx, y: 33))
            context.stroke(crease, with: .color(ink), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
    }
}

/// macOS icon grid: an 824/1024 rounded square with a soft shadow, like the other apps
struct AppIcon: View {
    var side: CGFloat

    var body: some View {
        let tile = side * 824 / 1024
        ZStack {
            RoundedRectangle(cornerRadius: tile * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Palette.lilacLight, Palette.lilac], startPoint: .top, endPoint: .bottom))
                .frame(width: tile, height: tile)
                .shadow(color: .black.opacity(0.22), radius: side * 0.012, y: side * 0.01)
            Mascot(size: tile * 0.98)
        }
        .frame(width: side, height: side)
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: render-icon.swift <out.png> [pixels]\n".utf8))
    exit(1)
}
let output = URL(fileURLWithPath: arguments[1])
let pixels = arguments.count >= 3 ? CGFloat(Double(arguments[2]) ?? 512) : 512

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: AppIcon(side: pixels))
    renderer.scale = 1
    renderer.isOpaque = false
    guard let image = renderer.cgImage else {
        FileHandle.standardError.write(Data("rendering failed\n".utf8))
        exit(1)
    }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
    do {
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: output)
        print("Wrote \(output.path) (\(Int(pixels))px)")
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}
