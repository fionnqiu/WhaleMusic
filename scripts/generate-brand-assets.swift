#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Brand Asset Generator (WhaleMusic · 深海鲸蓝)
//
// Generates canonical SVG vector sources and rasterized PNG/ICNS assets for both
// HarmonyOS 7 (layered foreground/background + startIcon + in-app logo) and macOS (.icns).
// Using CoreGraphics guarantees consistent anti-aliased Bezier rendering without external dependencies.

let fileManager = FileManager.default
let repoRoot = URL(fileURLWithPath: fileManager.currentDirectoryPath)

func ensureDir(_ url: URL) throws {
    try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
}

// Canonical 64x64 "Whale Tail × Soundwave" SVGs matching UI shapes across platforms.
let whaleLogoSvg = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" fill="none">
  <path d="M32 50C32 42.5 29.5 36.2 24.5 31.8C19.8 27.6 12.2 26.2 9 20.5C7.4 17.6 8.8 14.5 11.8 15.1C18.5 16.5 24.5 21.8 29.2 28.4C30.3 30 31.3 31.6 32 33.4C32.7 31.6 33.7 30 34.8 28.4C39.5 21.8 45.5 16.5 52.2 15.1C55.2 14.5 56.6 17.6 55 20.5C51.8 26.2 44.2 27.6 39.5 31.8C34.5 36.2 32 42.5 32 50Z" fill="currentColor"/>
  <rect x="29.5" y="10" width="5" height="16" rx="2.5" fill="currentColor"/>
  <rect x="21" y="13.5" width="4.4" height="9.5" rx="2.2" fill="currentColor" fill-opacity="0.92"/>
  <rect x="38.6" y="13.5" width="4.4" height="9.5" rx="2.2" fill="currentColor" fill-opacity="0.92"/>
</svg>
"""

let whaleAppIconSvg = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" fill="none">
  <defs>
    <linearGradient id="whaleBg" x1="160" y1="90" x2="864" y2="934" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#34A2FF"/>
      <stop offset="100%" stop-color="#0047CC"/>
    </linearGradient>
    <linearGradient id="glassRim" x1="512" y1="80" x2="512" y2="944" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.48"/>
      <stop offset="100%" stop-color="#FFFFFF" stop-opacity="0.06"/>
    </linearGradient>
  </defs>
  <rect x="80" y="80" width="864" height="864" rx="196" fill="url(#whaleBg)"/>
  <rect x="82" y="82" width="860" height="860" rx="194" stroke="url(#glassRim)" stroke-width="4"/>
  <g transform="translate(212, 212) scale(9.375)" color="#FFFFFF">
    <path d="M32 50C32 42.5 29.5 36.2 24.5 31.8C19.8 27.6 12.2 26.2 9 20.5C7.4 17.6 8.8 14.5 11.8 15.1C18.5 16.5 24.5 21.8 29.2 28.4C30.3 30 31.3 31.6 32 33.4C32.7 31.6 33.7 30 34.8 28.4C39.5 21.8 45.5 16.5 52.2 15.1C55.2 14.5 56.6 17.6 55 20.5C51.8 26.2 44.2 27.6 39.5 31.8C34.5 36.2 32 42.5 32 50Z" fill="currentColor"/>
    <rect x="29.5" y="10" width="5" height="16" rx="2.5" fill="currentColor"/>
    <rect x="21" y="13.5" width="4.4" height="9.5" rx="2.2" fill="currentColor" fill-opacity="0.92"/>
    <rect x="38.6" y="13.5" width="4.4" height="9.5" rx="2.2" fill="currentColor" fill-opacity="0.92"/>
  </g>
</svg>
"""

let whaleOhosBgSvg = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <defs>
    <radialGradient id="ohosBg" cx="32%" cy="24%" r="82%">
      <stop offset="0%" stop-color="#34A2FF"/>
      <stop offset="100%" stop-color="#0047CC"/>
    </radialGradient>
  </defs>
  <rect width="1024" height="1024" fill="url(#ohosBg)"/>
</svg>
"""

let whaleOhosFgSvg = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" fill="none">
  <g transform="translate(224, 224) scale(9)" color="#FFFFFF">
    <path d="M32 50C32 42.5 29.5 36.2 24.5 31.8C19.8 27.6 12.2 26.2 9 20.5C7.4 17.6 8.8 14.5 11.8 15.1C18.5 16.5 24.5 21.8 29.2 28.4C30.3 30 31.3 31.6 32 33.4C32.7 31.6 33.7 30 34.8 28.4C39.5 21.8 45.5 16.5 52.2 15.1C55.2 14.5 56.6 17.6 55 20.5C51.8 26.2 44.2 27.6 39.5 31.8C34.5 36.2 32 42.5 32 50Z" fill="currentColor"/>
    <rect x="29.5" y="10" width="5" height="16" rx="2.5" fill="currentColor"/>
    <rect x="21" y="13.5" width="4.4" height="9.5" rx="2.2" fill="currentColor" fill-opacity="0.92"/>
    <rect x="38.6" y="13.5" width="4.4" height="9.5" rx="2.2" fill="currentColor" fill-opacity="0.92"/>
  </g>
</svg>
"""

// Draws the 64x64 coordinate space "Whale Tail × Soundwave" symbol in a top-left flipped context.
func drawWhaleMark(in ctx: CGContext, rect: CGRect, fillColor: CGColor, barSecondaryAlpha: CGFloat = 0.92) {
    let scale = min(rect.width, rect.height) / 64.0
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.minY)
    ctx.scaleBy(x: scale, y: scale)

    // Flowing symmetric whale tail silhouette
    let tail = CGMutablePath()
    tail.move(to: CGPoint(x: 32, y: 50))
    tail.addCurve(to: CGPoint(x: 24.5, y: 31.8), control1: CGPoint(x: 32, y: 42.5), control2: CGPoint(x: 29.5, y: 36.2))
    tail.addCurve(to: CGPoint(x: 9, y: 20.5), control1: CGPoint(x: 19.8, y: 27.6), control2: CGPoint(x: 12.2, y: 26.2))
    tail.addCurve(to: CGPoint(x: 11.8, y: 15.1), control1: CGPoint(x: 7.4, y: 17.6), control2: CGPoint(x: 8.8, y: 14.5))
    tail.addCurve(to: CGPoint(x: 29.2, y: 28.4), control1: CGPoint(x: 18.5, y: 16.5), control2: CGPoint(x: 24.5, y: 21.8))
    tail.addCurve(to: CGPoint(x: 32, y: 33.4), control1: CGPoint(x: 30.3, y: 30.0), control2: CGPoint(x: 31.3, y: 31.6))
    tail.addCurve(to: CGPoint(x: 34.8, y: 28.4), control1: CGPoint(x: 32.7, y: 31.6), control2: CGPoint(x: 33.7, y: 30.0))
    tail.addCurve(to: CGPoint(x: 52.2, y: 15.1), control1: CGPoint(x: 39.5, y: 21.8), control2: CGPoint(x: 45.5, y: 16.5))
    tail.addCurve(to: CGPoint(x: 55, y: 20.5), control1: CGPoint(x: 55.2, y: 14.5), control2: CGPoint(x: 56.6, y: 17.6))
    tail.addCurve(to: CGPoint(x: 39.5, y: 31.8), control1: CGPoint(x: 51.8, y: 26.2), control2: CGPoint(x: 44.2, y: 27.6))
    tail.addCurve(to: CGPoint(x: 32, y: 50), control1: CGPoint(x: 34.5, y: 36.2), control2: CGPoint(x: 32, y: 42.5))
    tail.closeSubpath()

    ctx.setFillColor(fillColor)
    ctx.addPath(tail)
    ctx.fillPath()

    // Three harmonic soundwave bars above the tail notch
    let centerBar = CGPath(roundedRect: CGRect(x: 29.5, y: 10, width: 5.0, height: 16.0), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
    ctx.addPath(centerBar)
    ctx.fillPath()

    ctx.setAlpha(barSecondaryAlpha)
    let leftBar = CGPath(roundedRect: CGRect(x: 21.0, y: 13.5, width: 4.4, height: 9.5), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
    let rightBar = CGPath(roundedRect: CGRect(x: 38.6, y: 13.5, width: 4.4, height: 9.5), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
    ctx.addPath(leftBar)
    ctx.fillPath()
    ctx.addPath(rightBar)
    ctx.fillPath()

    ctx.restoreGState()
}

func makeBitmapContext(pixelSize: Int) -> CGContext {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext of size \(pixelSize)")
    }
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    // Flip Y axis so (0, 0) sits at top-left, aligning with SVG/SwiftUI coordinates.
    ctx.translateBy(x: 0, y: CGFloat(pixelSize))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func savePNG(context: CGContext, to url: URL) throws {
    guard let image = context.makeImage() else {
        fatalError("Failed to make CGImage for \(url.path)")
    }
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create PNG destination at \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        fatalError("Failed to write PNG to \(url.path)")
    }
}

func renderGradientIcon(pixelSize: Int, insetRatio: CGFloat, cornerRatio: CGFloat, addShadow: Bool) -> CGContext {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    let size = CGFloat(pixelSize)
    let inset = size * insetRatio
    let tileRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = tileRect.width * cornerRatio
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let startColor = CGColor(colorSpace: colorSpace, components: [0.204, 0.635, 1.0, 1.0])!   // #34A2FF
    let endColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.278, 0.8, 1.0])!      // #0047CC
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [startColor, endColor] as CFArray, locations: [0.0, 1.0])!

    if addShadow {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.014),
            blur: size * 0.032,
            color: CGColor(colorSpace: colorSpace, components: [0.0, 0.14, 0.45, 0.34])!
        )
        ctx.addPath(tilePath)
        ctx.setFillColor(endColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: tileRect.minX + tileRect.width * 0.12, y: tileRect.minY),
        end: CGPoint(x: tileRect.maxX - tileRect.width * 0.12, y: tileRect.maxY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Subtle specular glass highlight along top edge inside the rounded tile
    let rimRect = tileRect.insetBy(dx: max(1.0, size * 0.002), dy: max(1.0, size * 0.002))
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: max(1.0, radius - 2), cornerHeight: max(1.0, radius - 2), transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.34])!)
    ctx.setLineWidth(max(1.0, size * 0.004))
    ctx.strokePath()
    ctx.restoreGState()

    // Centered crisp white Whale Tail × Soundwave mark
    let markSize = tileRect.width * 0.68
    let markRect = CGRect(
        x: (size - markSize) / 2.0,
        y: (size - markSize) / 2.0,
        width: markSize,
        height: markSize
    )
    let white = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!
    drawWhaleMark(in: ctx, rect: markRect, fillColor: white)
    return ctx
}

func renderOhosBackground(pixelSize: Int) -> CGContext {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    let size = CGFloat(pixelSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let startColor = CGColor(colorSpace: colorSpace, components: [0.204, 0.635, 1.0, 1.0])! // #34A2FF
    let endColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.278, 0.8, 1.0])!    // #0047CC
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [startColor, endColor] as CFArray, locations: [0.0, 1.0])!

    ctx.drawRadialGradient(
        gradient,
        startCenter: CGPoint(x: size * 0.32, y: size * 0.24),
        startRadius: size * 0.06,
        endCenter: CGPoint(x: size * 0.62, y: size * 0.72),
        endRadius: size * 0.92,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    return ctx
}

func renderOhosForeground(pixelSize: Int) -> CGContext {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    let size = CGFloat(pixelSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    // Keep foreground glyph ~56% of canvas so adaptive icon masking never clips the whale wings.
    let markSize = size * 0.56
    let markRect = CGRect(
        x: (size - markSize) / 2.0,
        y: (size - markSize) / 2.0,
        width: markSize,
        height: markSize
    )
    let white = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!
    drawWhaleMark(in: ctx, rect: markRect, fillColor: white)
    return ctx
}

do {
    // 1. Canonical SVGs under assets/brand/
    let brandDir = repoRoot.appendingPathComponent("assets/brand", isDirectory: true)
    try ensureDir(brandDir)
    try whaleLogoSvg.write(to: brandDir.appendingPathComponent("whale-logo.svg"), atomically: true, encoding: .utf8)
    try whaleAppIconSvg.write(to: brandDir.appendingPathComponent("whale-app-icon.svg"), atomically: true, encoding: .utf8)
    try whaleOhosBgSvg.write(to: brandDir.appendingPathComponent("whale-ohos-bg.svg"), atomically: true, encoding: .utf8)
    try whaleOhosFgSvg.write(to: brandDir.appendingPathComponent("whale-ohos-fg.svg"), atomically: true, encoding: .utf8)

    // 2. HarmonyOS 7 AppScope & entry layered icons + startIcon + in-app whale_logo
    let appScopeMedia = repoRoot.appendingPathComponent("apps/harmonyos/AppScope/resources/base/media", isDirectory: true)
    let entryMedia = repoRoot.appendingPathComponent("apps/harmonyos/entry/src/main/resources/base/media", isDirectory: true)
    try ensureDir(appScopeMedia)
    try ensureDir(entryMedia)

    let ohosBgCtx = renderOhosBackground(pixelSize: 1024)
    let ohosFgCtx = renderOhosForeground(pixelSize: 1024)
    try savePNG(context: ohosBgCtx, to: appScopeMedia.appendingPathComponent("background.png"))
    try savePNG(context: ohosFgCtx, to: appScopeMedia.appendingPathComponent("foreground.png"))
    try savePNG(context: ohosBgCtx, to: entryMedia.appendingPathComponent("background.png"))
    try savePNG(context: ohosFgCtx, to: entryMedia.appendingPathComponent("foreground.png"))

    let startIconCtx = renderGradientIcon(pixelSize: 144, insetRatio: 0.04, cornerRatio: 0.24, addShadow: false)
    try savePNG(context: startIconCtx, to: entryMedia.appendingPathComponent("startIcon.png"))

    let inAppLogoCtx = renderGradientIcon(pixelSize: 256, insetRatio: 0.0, cornerRatio: 0.24, addShadow: false)
    try savePNG(context: inAppLogoCtx, to: entryMedia.appendingPathComponent("whale_logo.png"))

    // 3. macOS .iconset -> .icns via iconutil
    let macResourcesDir = repoRoot.appendingPathComponent("apps/macos/Resources", isDirectory: true)
    try ensureDir(macResourcesDir)
    let tempIconset = fileManager.temporaryDirectory.appendingPathComponent("WhaleMusic-\(UUID().uuidString).iconset", isDirectory: true)
    try ensureDir(tempIconset)
    defer {
        try? fileManager.removeItem(at: tempIconset)
    }

    let macSizes: [(String, Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]

    for (filename, px) in macSizes {
        // Apple macOS icon grid keeps ~10% transparent margin around the squircle body.
        let ctx = renderGradientIcon(pixelSize: px, insetRatio: 0.095, cornerRatio: 0.225, addShadow: px >= 64)
        try savePNG(context: ctx, to: tempIconset.appendingPathComponent(filename))
    }

    let icnsOutput = macResourcesDir.appendingPathComponent("AppIcon.icns")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", tempIconset.path, "-o", icnsOutput.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        fatalError("iconutil exited with status \(process.terminationStatus)")
    }

    print("Brand assets generated successfully:")
    print("  - assets/brand/*.svg")
    print("  - HarmonyOS media PNGs in AppScope & entry")
    print("  - macOS \(icnsOutput.path)")
} catch {
    fputs("Error generating brand assets: \(error)\n", stderr)
    exit(1)
}
