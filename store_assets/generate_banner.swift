#!/usr/bin/env swift

import AppKit
import CoreText
import Foundation

let canvasWidth = 1024
let canvasHeight = 500

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let screenshotUrl = rootDir.appendingPathComponent("store_assets/raw/01_home.png")
let iconUrl = rootDir.appendingPathComponent("android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_foreground.png")
let boldFontUrl = rootDir.appendingPathComponent("assets/fonts/Satoshi-Bold.otf")
let regularFontUrl = rootDir.appendingPathComponent("assets/fonts/Satoshi-Regular.otf")
let bannerDir = rootDir.appendingPathComponent("store_assets/banner")
let outputUrl = bannerDir.appendingPathComponent("feature_graphic.png")

func loadFont(at url: URL, size: CGFloat) -> NSFont {
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
       let first = descriptors.first {
        return CTFontCreateWithFontDescriptor(first, size, nil) as NSFont
    }
    return NSFont.systemFont(ofSize: size)
}

func makeRGBColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

guard let screenshot = NSImage(contentsOf: screenshotUrl) else {
    fputs("Failed to load screenshot at \(screenshotUrl.path)\n", stderr)
    exit(1)
}
guard let iconImage = NSImage(contentsOf: iconUrl) else {
    fputs("Failed to load app icon at \(iconUrl.path)\n", stderr)
    exit(1)
}

try FileManager.default.createDirectory(at: bannerDir, withIntermediateDirectories: true)

// Draw into opaque 32-bit RGBA bitmap, then strip to strict 24-bit RGB PNG (no alpha).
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

// Same brand gradient as the screenshot gallery (AtelierTheme.brandPrimary #B8926A).
let bgGradient = NSGradient(
    colorsAndLocations:
        (makeRGBColor(0x98724D), 0.0),
        (makeRGBColor(0xB8926A), 0.55),
        (makeRGBColor(0xC9A57F), 1.0)
)!
bgGradient.draw(in: fullRect, angle: 90)

// Left column inside 80px safe area (x >= 80, y in [80..420]).
let leftX: CGFloat = 86
let iconSize: CGFloat = 104
let iconY: CGFloat = 252 // bottom of icon in bottom-up coords -> top at 356 (144px from top)
let iconRect = NSRect(x: leftX, y: iconY, width: iconSize, height: iconSize)
let iconPath = NSBezierPath(roundedRect: iconRect, xRadius: 24, yRadius: 24)

// Soft shadow behind app icon.
NSGraphicsContext.saveGraphicsState()
let iconShadow = NSShadow()
iconShadow.shadowColor = NSColor(srgbRed: 0.08, green: 0.05, blue: 0.03, alpha: 0.28)
iconShadow.shadowOffset = NSSize(width: 0, height: -8)
iconShadow.shadowBlurRadius = 18
iconShadow.set()
makeRGBColor(0xE6E6DC).setFill()
iconPath.fill()
NSGraphicsContext.restoreGraphicsState()

// Draw adaptive foreground center square (288x288 inside 432x432) clipped cleanly.
NSGraphicsContext.saveGraphicsState()
iconPath.addClip()
let srcInset = iconImage.size.width * (72.0 / 432.0)
let srcRect = NSRect(
    x: srcInset,
    y: srcInset,
    width: iconImage.size.width - srcInset * 2.0,
    height: iconImage.size.height - srcInset * 2.0
)
iconImage.draw(in: iconRect, from: srcRect, operation: .sourceOver, fraction: 1.0)
NSGraphicsContext.restoreGraphicsState()

makeRGBColor(0xFFFFFF, alpha: 0.35).setStroke()
iconPath.lineWidth = 1.2
iconPath.stroke()

// Bold app name "Atelier" next to the app icon.
let titleFont = loadFont(at: boldFontUrl, size: 68)
let titleAttributes: [NSAttributedString.Key: Any] = [
    .font: titleFont,
    .foregroundColor: makeRGBColor(0x1E1510),
    .kern: -1.4,
]
let titleAttr = NSAttributedString(string: "Atelier", attributes: titleAttributes)
let titleSize = titleAttr.size()
let titleRect = NSRect(
    x: leftX + iconSize + 24,
    y: iconRect.midY - titleSize.height / 2.0 - 2,
    width: 360,
    height: titleSize.height + 6
)
titleAttr.draw(in: titleRect)

// Tagline below icon + app name, keeping inside the 80px safe area.
let taglineFont = loadFont(at: regularFontUrl, size: 30)
let taglineStyle = NSMutableParagraphStyle()
taglineStyle.alignment = .left
taglineStyle.lineHeightMultiple = 1.18

let taglineAttributes: [NSAttributedString.Key: Any] = [
    .font: taglineFont,
    .foregroundColor: makeRGBColor(0x231812),
    .paragraphStyle: taglineStyle,
    .kern: -0.3,
]
let taglineAttr = NSAttributedString(
    string: "Tailor measurements,\nalways at hand",
    attributes: taglineAttributes
)
let taglineRect = NSRect(x: leftX, y: 120, width: 470, height: 108)
taglineAttr.draw(with: taglineRect, options: [.usesLineFragmentOrigin, .usesFontLeading])

// Modern Android phone frame on the right, slightly cropped off the bottom edge.
let screenW: CGFloat = 296
let screenH: CGFloat = 526
let bezelX: CGFloat = 9
let bezelY: CGFloat = 10
let frameW = screenW + bezelX * 2
let frameH = screenH + bezelY * 2
let frameX: CGFloat = 634
let frameY: CGFloat = -102 // top edge at 444 (56px below canvas top), bottom cropped by 102px

let frameRect = NSRect(x: frameX, y: frameY, width: frameW, height: frameH)
let screenRect = NSRect(x: frameX + bezelX, y: frameY + bezelY, width: screenW, height: screenH)
let outerRadius: CGFloat = 28
let screenRadius: CGFloat = 20

// Subtle hardware buttons on right edge.
makeRGBColor(0x2B2521).setFill()
NSBezierPath(
    roundedRect: NSRect(x: frameRect.maxX - 0.5, y: frameRect.maxY - 165, width: 3, height: 34),
    xRadius: 1.5,
    yRadius: 1.5
).fill()
NSBezierPath(
    roundedRect: NSRect(x: frameRect.maxX - 0.5, y: frameRect.maxY - 235, width: 3, height: 54),
    xRadius: 1.5,
    yRadius: 1.5
).fill()

// Soft drop shadow behind phone frame.
let framePath = NSBezierPath(roundedRect: frameRect, xRadius: outerRadius, yRadius: outerRadius)
NSGraphicsContext.saveGraphicsState()
let phoneShadow = NSShadow()
phoneShadow.shadowColor = NSColor(srgbRed: 0.08, green: 0.05, blue: 0.03, alpha: 0.40)
phoneShadow.shadowOffset = NSSize(width: -6, height: -14)
phoneShadow.shadowBlurRadius = 28
phoneShadow.set()
makeRGBColor(0x1C1917).setFill()
framePath.fill()
NSGraphicsContext.restoreGraphicsState()

makeRGBColor(0x473D35).setStroke()
framePath.lineWidth = 1.5
framePath.stroke()

// Clipped home screenshot inside phone screen.
let screenPath = NSBezierPath(roundedRect: screenRect, xRadius: screenRadius, yRadius: screenRadius)
NSGraphicsContext.saveGraphicsState()
screenPath.addClip()
screenshot.draw(
    in: screenRect,
    from: NSRect(origin: .zero, size: screenshot.size),
    operation: .copy,
    fraction: 1.0
)

// Punch-hole camera.
let camSize: CGFloat = 9
let camRect = NSRect(
    x: screenRect.midX - camSize / 2.0,
    y: screenRect.maxY - 16,
    width: camSize,
    height: camSize
)
makeRGBColor(0x171514).setFill()
NSBezierPath(ovalIn: camRect).fill()
NSGraphicsContext.restoreGraphicsState()

makeRGBColor(0x0F0D0C, alpha: 0.45).setStroke()
screenPath.lineWidth = 1.0
screenPath.stroke()

NSGraphicsContext.restoreGraphicsState()

// Convert to strict 24-bit RGB PNG (no alpha channel).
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
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: outputUrl)
print("Generated \(outputUrl.path)")
