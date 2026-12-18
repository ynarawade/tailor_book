#!/usr/bin/env swift

import AppKit
import CoreText
import Foundation

struct SlideSpec {
    let inputFile: String
    let outputFile: String
    let caption: String
}

let canvasWidth = 1080
let canvasHeight = 1920

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let rawDir = rootDir.appendingPathComponent("store_assets/raw")
let galleryDir = rootDir.appendingPathComponent("store_assets/gallery")
let fontUrl = rootDir.appendingPathComponent("assets/fonts/Satoshi-Bold.otf")

let slides: [SlideSpec] = [
    SlideSpec(
        inputFile: "01_home.png",
        outputFile: "01_home.png",
        caption: "Find any customer's\nmeasurements in seconds"
    ),
    SlideSpec(
        inputFile: "02_add_customer.png",
        outputFile: "02_add_customer.png",
        caption: "Save measurements\nwith a photo"
    ),
    SlideSpec(
        inputFile: "03_settings.png",
        outputFile: "03_settings.png",
        caption: "Back up your\ndata safely"
    ),
]

func loadFont(at url: URL, size: CGFloat) -> NSFont {
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
       let first = descriptors.first {
        return CTFontCreateWithFontDescriptor(first, size, nil) as NSFont
    }
    return NSFont.boldSystemFont(ofSize: size)
}

func makeRGBColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

try FileManager.default.createDirectory(at: galleryDir, withIntermediateDirectories: true)

let captionFont = loadFont(at: fontUrl, size: 62)
let paragraphStyle = NSMutableParagraphStyle()
paragraphStyle.alignment = .center
paragraphStyle.lineHeightMultiple = 1.12

let captionAttributes: [NSAttributedString.Key: Any] = [
    .font: captionFont,
    .foregroundColor: makeRGBColor(0x1E1510),
    .paragraphStyle: paragraphStyle,
    .kern: -1.0,
]

for slide in slides {
    let inputUrl = rawDir.appendingPathComponent(slide.inputFile)
    guard let screenshot = NSImage(contentsOf: inputUrl) else {
        fputs("Failed to load \(inputUrl.path)\n", stderr)
        exit(1)
    }

    // Draw into an opaque 32-bit RGBA bitmap (CoreGraphics requirement), then strip to 24-bit RGB PNG.
    guard let drawBitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: canvasWidth,
        pixelsHigh: canvasHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bitmapFormat: [],
        bytesPerRow: canvasWidth * 4,
        bitsPerPixel: 32
    ) else {
        fputs("Failed to allocate draw bitmap\n", stderr)
        exit(1)
    }
    drawBitmap.size = NSSize(width: canvasWidth, height: canvasHeight)

    guard let ctx = NSGraphicsContext(bitmapImageRep: drawBitmap) else {
        fputs("Failed to create graphics context\n", stderr)
        exit(1)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    ctx.shouldAntialias = true

    let fullRect = NSRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)

    // Subtle vertical gradient centered on AtelierTheme.brandPrimary (#B8926A).
    let bgGradient = NSGradient(
        colorsAndLocations:
            (makeRGBColor(0x98724D), 0.0),
            (makeRGBColor(0xB8926A), 0.55),
            (makeRGBColor(0xC9A57F), 1.0)
    )!
    bgGradient.draw(in: fullRect, angle: 90)

    // Top-centered caption (bottom-up CoreGraphics coordinates).
    let captionRect = NSRect(x: 72, y: 1580, width: canvasWidth - 144, height: 225)
    let attrCaption = NSAttributedString(string: slide.caption, attributes: captionAttributes)
    let measured = attrCaption.boundingRect(
        with: NSSize(width: captionRect.width, height: captionRect.height),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    let centeredCaptionRect = NSRect(
        x: captionRect.minX,
        y: captionRect.midY - measured.height / 2.0,
        width: captionRect.width,
        height: measured.height + 8
    )
    attrCaption.draw(with: centeredCaptionRect, options: [.usesLineFragmentOrigin, .usesFontLeading])

    // Modern Android phone frame geometry (1080x1920 -> 9:16 screen inside thin bezel).
    let screenW: CGFloat = 804
    let screenH: CGFloat = 1429 // 804 * 1920 / 1080 = 1429.33
    let bezelX: CGFloat = 18
    let bezelY: CGFloat = 20
    let frameW = screenW + bezelX * 2
    let frameH = screenH + bezelY * 2
    let frameX = (CGFloat(canvasWidth) - frameW) / 2.0
    let frameY: CGFloat = 96 // bottom margin in bottom-up coords (top edge at 96+1469 = 1565)

    let frameRect = NSRect(x: frameX, y: frameY, width: frameW, height: frameH)
    let screenRect = NSRect(x: frameX + bezelX, y: frameY + bezelY, width: screenW, height: screenH)
    let outerRadius: CGFloat = 60
    let screenRadius: CGFloat = 44

    // Subtle side hardware buttons (power + volume).
    let buttonColor = makeRGBColor(0x2B2521)
    buttonColor.setFill()
    NSBezierPath(
        roundedRect: NSRect(x: frameRect.maxX - 1, y: frameRect.maxY - 430, width: 5, height: 88),
        xRadius: 2.5,
        yRadius: 2.5
    ).fill()
    NSBezierPath(
        roundedRect: NSRect(x: frameRect.maxX - 1, y: frameRect.maxY - 620, width: 5, height: 145),
        xRadius: 2.5,
        yRadius: 2.5
    ).fill()

    // Soft ambient + drop shadow behind the phone frame.
    let framePath = NSBezierPath(roundedRect: frameRect, xRadius: outerRadius, yRadius: outerRadius)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(srgbRed: 0.08, green: 0.05, blue: 0.03, alpha: 0.42)
    shadow.shadowOffset = NSSize(width: 0, height: -24)
    shadow.shadowBlurRadius = 46
    shadow.set()
    makeRGBColor(0x1C1917).setFill()
    framePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Metallic rim highlight on bezel.
    NSGraphicsContext.saveGraphicsState()
    makeRGBColor(0x473D35).setStroke()
    framePath.lineWidth = 2.5
    framePath.stroke()
    NSGraphicsContext.restoreGraphicsState()

    // Clipped screenshot inside modern rounded Android screen.
    let screenPath = NSBezierPath(roundedRect: screenRect, xRadius: screenRadius, yRadius: screenRadius)
    NSGraphicsContext.saveGraphicsState()
    screenPath.addClip()
    screenshot.draw(
        in: screenRect,
        from: NSRect(origin: .zero, size: screenshot.size),
        operation: .copy,
        fraction: 1.0
    )

    // Subtle punch-hole camera centered in top status area.
    let camSize: CGFloat = 20
    let camRect = NSRect(
        x: screenRect.midX - camSize / 2.0,
        y: screenRect.maxY - 38,
        width: camSize,
        height: camSize
    )
    makeRGBColor(0x171514).setFill()
    NSBezierPath(ovalIn: camRect).fill()
    makeRGBColor(0x2F2B28).setFill()
    NSBezierPath(ovalIn: camRect.insetBy(dx: 5.5, dy: 5.5)).fill()
    NSGraphicsContext.restoreGraphicsState()

    // Thin inner glass border for crisp separation.
    makeRGBColor(0x0F0D0C, alpha: 0.45).setStroke()
    screenPath.lineWidth = 1.5
    screenPath.stroke()

    NSGraphicsContext.restoreGraphicsState()

    // Convert opaque 32-bit RGBA buffer into a strict 24-bit RGB bitmap (no alpha channel).
    guard let rgbBitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: canvasWidth,
        pixelsHigh: canvasHeight,
        bitsPerSample: 8,
        samplesPerPixel: 3,
        hasAlpha: false,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bitmapFormat: [],
        bytesPerRow: canvasWidth * 3,
        bitsPerPixel: 24
    ),
    let srcPtr = drawBitmap.bitmapData,
    let dstPtr = rgbBitmap.bitmapData else {
        fputs("Failed to allocate RGB output bitmap\n", stderr)
        exit(1)
    }

    let pixelCount = canvasWidth * canvasHeight
    for i in 0..<pixelCount {
        let s = i * 4
        let d = i * 3
        dstPtr[d] = srcPtr[s]
        dstPtr[d + 1] = srcPtr[s + 1]
        dstPtr[d + 2] = srcPtr[s + 2]
    }

    guard let pngData = rgbBitmap.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for \(slide.outputFile)\n", stderr)
        exit(1)
    }

    let outputUrl = galleryDir.appendingPathComponent(slide.outputFile)
    try pngData.write(to: outputUrl)
    print("Generated \(outputUrl.path)")
}
