// Draws this fork's own artwork — a white "Y" on a black rounded square — so the app carries no
// third-party logo. Writes App/AppIcon.png (512), App/MenuIcon.png (16) and App/MenuIcon@2x.png
// (32); tools/make-icon.sh then builds AppIcon.icns and the menu TIFFs from them.
//
// Usage: swift tools/draw-icons.swift <path to App/>
import AppKit

func draw(pixels: Int, inset: CGFloat, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let side = CGFloat(pixels)
    let box = NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * inset, dy: side * inset)
    let radius = box.width * 0.22
    NSColor.black.setFill()
    NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()

    let font = NSFont.systemFont(ofSize: box.width * 0.74, weight: .bold)
    let text = NSAttributedString(string: "Y", attributes: [.font: font, .foregroundColor: NSColor.white])
    // Centre on the glyph's own outline rather than its line box, so the Y sits optically centred.
    let line = CTLineCreateWithAttributedString(text)
    let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let origin = CGPoint(x: box.midX - ink.midX, y: box.midY - ink.midY)
    let context = NSGraphicsContext.current!.cgContext
    context.textPosition = origin
    CTLineDraw(line, context)
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
// The app icon keeps a margin, as macOS app icons do; the 16/32 px menu icons fill their square.
try draw(pixels: 512, inset: 0.09, to: app.appendingPathComponent("AppIcon.png"))
try draw(pixels: 16, inset: 0, to: app.appendingPathComponent("MenuIcon.png"))
try draw(pixels: 32, inset: 0, to: app.appendingPathComponent("MenuIcon@2x.png"))
