import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import UTMKit

@Test func screenshotsFitWhatAModelSees() {
    let windows = ScreenScale(width: 1400, height: 1050)
    #expect(windows.scale < 1)
    #expect(Double(windows.scaledWidth * windows.scaledHeight) <= ScreenScale.maxPixels + 2000)
    #expect(max(windows.scaledWidth, windows.scaledHeight) <= 1280)
    let small = ScreenScale(width: 1024, height: 768)
    #expect(small.scale == 1 && small.scaledWidth == 1024)
    let wide = ScreenScale(width: 2560, height: 1440)
    #expect(wide.scaledWidth == 1280 && wide.scaledHeight == 720)
    // Screenshot pixels map back onto the real screen, and stay on it.
    #expect(wide.toGuest(640, 360) == (1280, 720))
    #expect(wide.toGuest(5000, -3) == (2559, 0))
    #expect(wide.toScreenshot(1280) == 640)
}

@Test func resizedScreenshotsHaveTheScaledSize() throws {
    let context = CGContext(data: nil, width: 1400, height: 1050, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1400, height: 1050))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(destination))
    let size = ScreenScale(width: 1400, height: 1050)
    let small = UTM.resized(data as Data, to: size)
    #expect(UTM.pixelSize(small)! == (size.scaledWidth, size.scaledHeight))
}

@Test func textBoxesScaleToScreenshotPixels() {
    let found = TextOnScreen(text: "OK", line: "OK", x: 1000, y: 500, width: 40, height: 20, confidence: 1)
    let scaled = found.scaled(ScreenScale(width: 2560, height: 1440))
    #expect(scaled.x == 500 && scaled.y == 250 && scaled.width == 20 && scaled.centerX == 510)
    #expect(found.scaled(ScreenScale(width: 800, height: 600)) == found)
}

@Test func mouseScriptsUseWindowsInput() {
    let drag = UTM.mouseScript(.drag(fromX: 10, fromY: 20, toX: 110, toY: 220, button: .left))
    #expect(drag.contains("SetProcessDPIAware") && drag.contains("[UtmMouse]::Move(10, 20)"))
    #expect(drag.contains("[UtmMouse]::Button(0x0002)") && drag.contains("[UtmMouse]::Button(0x0004)"))
    let scroll = UTM.mouseScript(.scroll(x: nil, y: nil, down: 3, right: 0))
    #expect(scroll.contains("foreach ($i in 1..3) { [UtmMouse]::Wheel(-120, $false)") && !scroll.contains("[UtmMouse]::Move("))
    let left = UTM.mouseScript(.scroll(x: 5, y: 6, down: 0, right: -2))
    #expect(left.contains("[UtmMouse]::Move(5, 6)") && left.contains("Wheel(-120, $true)"))
}

@Test func windowsLayoutsMapToScanCodeLayouts() {
    #expect(UTM.layout(forWindowsID: "00000809") == .gb)
    #expect(UTM.layout(forWindowsID: "00000409") == .us)
    #expect(UTM.layout(forWindowsID: "00000407") == nil)  // German
    #expect(UTM.canType("Hello, world! @#", layout: .gb))
    #expect(!UTM.canType("café", layout: .us))
}

@Test func screenshotsUseTheSmallerFormat() throws {
    let url = Bundle.module.url(forResource: "winver", withExtension: "png", subdirectory: "Fixtures")!
    let png = try Data(contentsOf: url)
    let size = ScreenScale(width: 1024, height: 768)
    let smallest = UTM.encoded(png, to: size, smallest: true)
    #expect(smallest.count <= png.count)
    #expect(UTM.encoded(png, to: size, smallest: false) == png)  // png: untouched at full size
}
