#!/usr/bin/env swift
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - Brand Asset Generator (WhaleMusic)
//
// Generates all HarmonyOS 7 and macOS brand icons & transparent in-app logo cutouts
// from `assets/brand/whale-app-icon-source.jpg` using Vision foreground segmentation
// plus CoreGraphics / CoreImage / iconutil.

let fileManager = FileManager.default
let repoRoot = URL(fileURLWithPath: fileManager.currentDirectoryPath)
let ciContext = CIContext(options: [.useSoftwareRenderer: false])

func ensureDir(_ url: URL) throws {
    try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
}

func loadCGImage(at url: URL) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fatalError("Failed to load source image at \(url.path)")
    }
    return img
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
    return ctx
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create PNG destination at \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        fatalError("Failed to write PNG to \(url.path)")
    }
}

/// Uses macOS Vision foreground instance segmentation to cut out the vinyl + whale-note mark
/// cleanly from the studio backdrop, then crops to its tight non-transparent bounding box.
func extractForegroundCutout(from sourceImage: CGImage) throws -> CGImage {
    let request = VNGenerateForegroundInstanceMaskRequest()
    let handler = VNImageRequestHandler(cgImage: sourceImage, options: [:])
    try handler.perform([request])

    guard let result = request.results?.first else {
        fatalError("Vision foreground segmentation produced no result")
    }

    let maskPixelBuffer = try result.generateScaledMaskForImage(
        forInstances: result.allInstances,
        from: handler
    )
    let srcCI = CIImage(cgImage: sourceImage)
    let maskCI = CIImage(cvPixelBuffer: maskPixelBuffer)
    let transparentCI = CIImage(color: .clear).cropped(to: srcCI.extent)

    guard let blendFilter = CIFilter(name: "CIBlendWithMask") else {
        fatalError("CIBlendWithMask filter unavailable")
    }
    blendFilter.setValue(srcCI, forKey: kCIInputImageKey)
    blendFilter.setValue(transparentCI, forKey: kCIInputBackgroundImageKey)
    blendFilter.setValue(maskCI, forKey: kCIInputMaskImageKey)

    guard let outputCI = blendFilter.outputImage,
          let maskedCG = ciContext.createCGImage(outputCI, from: srcCI.extent) else {
        fatalError("Failed to composite foreground cutout")
    }

    return cropToVisibleBounds(maskedCG, alphaThreshold: 12)
}

/// Tightly crops a transparent CGImage to the bounding box of pixels with alpha >= alphaThreshold.
func cropToVisibleBounds(_ image: CGImage, alphaThreshold: UInt8) -> CGImage {
    let w = image.width
    let h = image.height
    let bytesPerPixel = 4
    let bytesPerRow = w * bytesPerPixel
    var pixels = [UInt8](repeating: 0, count: h * bytesPerRow)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: &pixels,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return image
    }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

    var minX = w
    var minY = h
    var maxX = 0
    var maxY = 0
    for y in 0..<h {
        let rowStart = y * bytesPerRow
        for x in 0..<w {
            let a = pixels[rowStart + x * 4 + 3]
            if a >= alphaThreshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }

    guard maxX >= minX, maxY >= minY else {
        return image
    }

    // Keep a small 4px breathing margin so anti-aliased edge pixels are never clipped.
    let pad = 4
    let cropX = max(0, minX - pad)
    let cropY = max(0, minY - pad)
    let cropW = min(w - cropX, (maxX - minX + 1) + pad * 2)
    let cropH = min(h - cropY, (maxY - minY + 1) + pad * 2)
    let cropRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
    return image.cropping(to: cropRect) ?? image
}

/// Renders a transparent cutout centered inside a square canvas at the given fill ratio.
func renderCenteredCutout(
    _ cutout: CGImage,
    pixelSize: Int,
    fillRatio: CGFloat,
    addSoftShadow: Bool = false
) -> CGImage {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    let canvas = CGFloat(pixelSize)
    let maxSide = canvas * fillRatio
    let srcW = CGFloat(cutout.width)
    let srcH = CGFloat(cutout.height)
    let scale = min(maxSide / srcW, maxSide / srcH)
    let drawW = srcW * scale
    let drawH = srcH * scale
    let drawRect = CGRect(
        x: (canvas - drawW) / 2.0,
        y: (canvas - drawH) / 2.0,
        width: drawW,
        height: drawH
    )

    if addSoftShadow {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -canvas * 0.016),
            blur: canvas * 0.036,
            color: CGColor(colorSpace: colorSpace, components: [0.06, 0.14, 0.28, 0.18])!
        )
        ctx.draw(cutout, in: drawRect)
        ctx.restoreGState()
    } else {
        ctx.draw(cutout, in: drawRect)
    }

    guard let result = ctx.makeImage() else {
        fatalError("Failed to render centered cutout")
    }
    return result
}

/// Renders the soft off-white luminous studio backdrop for HarmonyOS 7 layered icons.
func renderOhosStudioBackground(pixelSize: Int) -> CGImage {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    let size = CGFloat(pixelSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let centerColor = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!
    let edgeColor = CGColor(colorSpace: colorSpace, components: [0.925, 0.949, 0.976, 1.0])!
    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [centerColor, edgeColor] as CFArray,
        locations: [0.0, 1.0]
    )!

    ctx.drawRadialGradient(
        gradient,
        startCenter: CGPoint(x: size * 0.36, y: size * 0.68),
        startRadius: size * 0.04,
        endCenter: CGPoint(x: size * 0.50, y: size * 0.50),
        endRadius: size * 0.80,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    guard let result = ctx.makeImage() else {
        fatalError("Failed to render HarmonyOS studio background")
    }
    return result
}

/// Renders a macOS squircle icon tile clipped directly from the high-res brand artwork.
func renderMacSquircleIcon(from sourceImage: CGImage, pixelSize: Int) -> CGImage {
    let ctx = makeBitmapContext(pixelSize: pixelSize)
    let size = CGFloat(pixelSize)
    let inset = size * 0.095
    let tileRect = CGRect(x: inset, y: inset, width: size - inset * 2.0, height: size - inset * 2.0)
    let radius = tileRect.width * 0.225
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    if pixelSize >= 64 {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.015),
            blur: size * 0.032,
            color: CGColor(colorSpace: colorSpace, components: [0.04, 0.10, 0.24, 0.22])!
        )
        ctx.addPath(tilePath)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.96, 0.97, 0.99, 1.0])!)
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    // Slightly zoom the source artwork (1.06x) so the vinyl disc and whale note sit generously inside the macOS tile.
    let zoom: CGFloat = 1.06
    let drawW = tileRect.width * zoom
    let drawH = tileRect.height * zoom
    let drawRect = CGRect(
        x: tileRect.midX - drawW / 2.0,
        y: tileRect.midY - drawH / 2.0,
        width: drawW,
        height: drawH
    )
    ctx.draw(sourceImage, in: drawRect)

    // Subtle crisp glass border around the white studio tile so it stays defined on light macOS Docks.
    let rimInset = max(0.5, size * 0.002)
    let rimRect = tileRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: max(1.0, radius - rimInset), cornerHeight: max(1.0, radius - rimInset), transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.10, 0.22, 0.42, 0.14])!)
    ctx.setLineWidth(max(1.0, size * 0.004))
    ctx.strokePath()
    ctx.restoreGState()

    guard let result = ctx.makeImage() else {
        fatalError("Failed to render macOS squircle icon of size \(pixelSize)")
    }
    return result
}

do {
    let brandDir = repoRoot.appendingPathComponent("assets/brand", isDirectory: true)
    try ensureDir(brandDir)

    let sourceUrl = brandDir.appendingPathComponent("whale-app-icon-source.jpg")
    guard fileManager.fileExists(atPath: sourceUrl.path) else {
        fatalError("Missing source artwork at \(sourceUrl.path)")
    }

    let sourceImage = loadCGImage(at: sourceUrl)
    let tightCutout = try extractForegroundCutout(from: sourceImage)

    // 1. Canonical high-res transparent cutout in assets/brand/
    let brandCutout = renderCenteredCutout(tightCutout, pixelSize: 1024, fillRatio: 0.90, addSoftShadow: false)
    try savePNG(brandCutout, to: brandDir.appendingPathComponent("whale-logo-cutout.png"))

    // 2. HarmonyOS 7 AppScope & entry layered icons + startIcon + in-app whale_logo
    let appScopeMedia = repoRoot.appendingPathComponent("apps/harmonyos/AppScope/resources/base/media", isDirectory: true)
    let entryMedia = repoRoot.appendingPathComponent("apps/harmonyos/entry/src/main/resources/base/media", isDirectory: true)
    try ensureDir(appScopeMedia)
    try ensureDir(entryMedia)

    let ohosBg = renderOhosStudioBackground(pixelSize: 1024)
    // Keep foreground subject at ~72% so HarmonyOS adaptive squircle/circle masking frames the glass vinyl + whale note cleanly.
    let ohosFg = renderCenteredCutout(tightCutout, pixelSize: 1024, fillRatio: 0.72, addSoftShadow: true)
    try savePNG(ohosBg, to: appScopeMedia.appendingPathComponent("background.png"))
    try savePNG(ohosFg, to: appScopeMedia.appendingPathComponent("foreground.png"))
    try savePNG(ohosBg, to: entryMedia.appendingPathComponent("background.png"))
    try savePNG(ohosFg, to: entryMedia.appendingPathComponent("foreground.png"))

    let startIcon = renderCenteredCutout(tightCutout, pixelSize: 256, fillRatio: 0.86, addSoftShadow: false)
    try savePNG(startIcon, to: entryMedia.appendingPathComponent("startIcon.png"))

    let inAppOhosLogo = renderCenteredCutout(tightCutout, pixelSize: 512, fillRatio: 0.92, addSoftShadow: false)
    try savePNG(inAppOhosLogo, to: entryMedia.appendingPathComponent("whale_logo.png"))

    // 3. macOS .iconset -> .icns + SwiftPM bundled PNGs (AppIcon.png & WhaleLogoCutout.png)
    let macResourcesDir = repoRoot.appendingPathComponent("apps/macos/Resources", isDirectory: true)
    let macBundledResDir = repoRoot.appendingPathComponent("apps/macos/Sources/WhaleMusic/Resources", isDirectory: true)
    try ensureDir(macResourcesDir)
    try ensureDir(macBundledResDir)

    let macBundledAppIcon = renderMacSquircleIcon(from: sourceImage, pixelSize: 512)
    try savePNG(macBundledAppIcon, to: macBundledResDir.appendingPathComponent("AppIcon.png"))
    try savePNG(inAppOhosLogo, to: macBundledResDir.appendingPathComponent("WhaleLogoCutout.png"))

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
        let iconImg = renderMacSquircleIcon(from: sourceImage, pixelSize: px)
        try savePNG(iconImg, to: tempIconset.appendingPathComponent(filename))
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

    print("Brand assets generated successfully from \(sourceUrl.lastPathComponent):")
    print("  - Cutout tight bounds: \(tightCutout.width)x\(tightCutout.height)")
    print("  - assets/brand/whale-logo-cutout.png")
    print("  - HarmonyOS media PNGs in AppScope & entry")
    print("  - macOS \(icnsOutput.path) + bundled AppIcon.png & WhaleLogoCutout.png")
} catch {
    fputs("Error generating brand assets: \(error)\n", stderr)
    exit(1)
}
