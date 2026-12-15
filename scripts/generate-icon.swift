#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

struct IconSpec {
    let filename: String
    let pixels: Int
}

private let iconSpecs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", pixels: 16),
    IconSpec(filename: "icon_16x16@2x.png", pixels: 32),
    IconSpec(filename: "icon_32x32.png", pixels: 32),
    IconSpec(filename: "icon_32x32@2x.png", pixels: 64),
    IconSpec(filename: "icon_128x128.png", pixels: 128),
    IconSpec(filename: "icon_128x128@2x.png", pixels: 256),
    IconSpec(filename: "icon_256x256.png", pixels: 256),
    IconSpec(filename: "icon_256x256@2x.png", pixels: 512),
    IconSpec(filename: "icon_512x512.png", pixels: 512),
    IconSpec(filename: "icon_512x512@2x.png", pixels: 1024)
]

private func makeRoundedSquirclePath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
}

@MainActor
private func renderIconPNG(pixels: Int) throws -> Data {
    guard let baseRep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ),
    let rep = baseRep.retagging(with: .sRGB) ?? Optional(baseRep)
    else {
        throw NSError(domain: "VoltHubIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    rep.size = NSSize(width: pixels, height: pixels)

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "VoltHubIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    defer { NSGraphicsContext.restoreGraphicsState() }

    let cg = nsCtx.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.interpolationQuality = .high

    // Work in a normalized 1024x1024 coordinate space (origin bottom-left).
    let scale = CGFloat(pixels) / 1024.0
    cg.scaleBy(x: scale, y: scale)

    let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    let cardRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cardRadius: CGFloat = 185.0
    let cardPath = makeRoundedSquirclePath(in: cardRect, cornerRadius: cardRadius)

    // 1. Outer drop shadow on macOS icon grid
    if pixels >= 32 {
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -14),
            blur: 28,
            color: CGColor(colorSpace: sRGB, components: [0.0, 0.0, 0.0, 0.34])
        )
        cg.setFillColor(CGColor(colorSpace: sRGB, components: [0.05, 0.09, 0.16, 1.0])!)
        cg.addPath(cardPath)
        cg.fillPath()
        cg.restoreGState()
    }

    // 2. Clipped squircle interior
    cg.saveGState()
    cg.addPath(cardPath)
    cg.clip()

    // Deep slate-navy background gradient (top -> bottom)
    let bgColors = [
        CGColor(colorSpace: sRGB, components: [0.09, 0.16, 0.27, 1.0])!,
        CGColor(colorSpace: sRGB, components: [0.05, 0.09, 0.17, 1.0])!,
        CGColor(colorSpace: sRGB, components: [0.03, 0.06, 0.12, 1.0])!
    ] as CFArray
    let bgLocs: [CGFloat] = [0.0, 0.55, 1.0]
    if let bgGrad = CGGradient(colorsSpace: sRGB, colors: bgColors, locations: bgLocs) {
        cg.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: 512, y: 924),
            end: CGPoint(x: 512, y: 100),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    // Ambient emerald-cyan radial glow in center
    let glowColors = [
        CGColor(colorSpace: sRGB, components: [0.10, 0.78, 0.62, 0.24])!,
        CGColor(colorSpace: sRGB, components: [0.08, 0.58, 0.85, 0.08])!,
        CGColor(colorSpace: sRGB, components: [0.05, 0.10, 0.18, 0.0])!
    ] as CFArray
    let glowLocs: [CGFloat] = [0.0, 0.55, 1.0]
    if let glowGrad = CGGradient(colorsSpace: sRGB, colors: glowColors, locations: glowLocs) {
        cg.drawRadialGradient(
            glowGrad,
            startCenter: CGPoint(x: 512, y: 520),
            startRadius: 20,
            endCenter: CGPoint(x: 512, y: 512),
            endRadius: 390,
            options: []
        )
    }

    let center = CGPoint(x: 512, y: 512)
    let dialRadius: CGFloat = 266
    let dialWidth: CGFloat = pixels <= 32 ? 66 : 56

    // Dial sweep in CG bottom-up coordinates:
    // Start at bottom-left (220 deg) clockwise through top (90 deg) to bottom-right (-40 deg).
    let startDeg: CGFloat = 220.0
    let endFullDeg: CGFloat = -40.0
    let endActiveDeg: CGFloat = -4.0 // ~86% active power gauge

    // 3. Calibrated outer tick marks (for >= 64px icons)
    if pixels >= 64 {
        let totalTicks = 24
        let outerTickR: CGFloat = 334
        for i in 0...totalTicks {
            let frac = CGFloat(i) / CGFloat(totalTicks)
            let deg = startDeg - 260.0 * frac
            let rad = deg * .pi / 180.0
            let isMajor = i.isMultiple(of: 4)
            let innerTickR = outerTickR - (isMajor ? 22 : 12)
            let p1 = CGPoint(x: center.x + cos(rad) * innerTickR, y: center.y + sin(rad) * innerTickR)
            let p2 = CGPoint(x: center.x + cos(rad) * outerTickR, y: center.y + sin(rad) * outerTickR)

            let isLit = deg >= endActiveDeg
            let strokeColor = isLit
                ? CGColor(colorSpace: sRGB, components: [0.22, 0.88, 0.74, isMajor ? 0.88 : 0.48])!
                : CGColor(colorSpace: sRGB, components: [1.0, 1.0, 1.0, isMajor ? 0.24 : 0.11])!

            cg.saveGState()
            cg.setStrokeColor(strokeColor)
            cg.setLineWidth(isMajor ? 7.5 : 4.5)
            cg.setLineCap(.round)
            cg.move(to: p1)
            cg.addLine(to: p2)
            cg.strokePath()
            cg.restoreGState()
        }
    }

    // 4. Base gauge track
    cg.saveGState()
    cg.setStrokeColor(CGColor(colorSpace: sRGB, components: [1.0, 1.0, 1.0, 0.12])!)
    cg.setLineWidth(dialWidth)
    cg.setLineCap(.round)
    cg.addArc(
        center: center,
        radius: dialRadius,
        startAngle: startDeg * .pi / 180.0,
        endAngle: endFullDeg * .pi / 180.0,
        clockwise: true
    )
    cg.strokePath()
    cg.restoreGState()

    // 5. Active emerald -> cyan gradient gauge arc
    cg.saveGState()
    if pixels >= 64 {
        cg.setShadow(
            offset: .zero,
            blur: 24,
            color: CGColor(colorSpace: sRGB, components: [0.16, 0.88, 0.68, 0.45])
        )
    }
    let activeArc = CGMutablePath()
    activeArc.addArc(
        center: center,
        radius: dialRadius,
        startAngle: startDeg * .pi / 180.0,
        endAngle: endActiveDeg * .pi / 180.0,
        clockwise: true
    )
    let strokedArc = activeArc.copy(
        strokingWithWidth: dialWidth,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 10
    )
    cg.addPath(strokedArc)
    cg.clip()

    let arcColors = [
        CGColor(colorSpace: sRGB, components: [0.06, 0.73, 0.51, 1.0])!,
        CGColor(colorSpace: sRGB, components: [0.20, 0.86, 0.65, 1.0])!,
        CGColor(colorSpace: sRGB, components: [0.16, 0.82, 0.94, 1.0])!
    ] as CFArray
    let arcLocs: [CGFloat] = [0.0, 0.55, 1.0]
    if let arcGrad = CGGradient(colorsSpace: sRGB, colors: arcColors, locations: arcLocs) {
        cg.drawLinearGradient(
            arcGrad,
            start: CGPoint(x: 240, y: 290),
            end: CGPoint(x: 784, y: 690),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    cg.restoreGState()

    // 6. Crisp central lightning bolt
    let bolt = CGMutablePath()
    bolt.move(to: CGPoint(x: 548, y: 696))
    bolt.addLine(to: CGPoint(x: 392, y: 500))
    bolt.addLine(to: CGPoint(x: 498, y: 500))
    bolt.addLine(to: CGPoint(x: 468, y: 326))
    bolt.addLine(to: CGPoint(x: 632, y: 526))
    bolt.addLine(to: CGPoint(x: 524, y: 526))
    bolt.closeSubpath()

    if pixels >= 32 {
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -8),
            blur: 22,
            color: CGColor(colorSpace: sRGB, components: [0.12, 0.90, 0.70, 0.42])
        )
        cg.setFillColor(CGColor(colorSpace: sRGB, components: [1.0, 1.0, 1.0, 1.0])!)
        cg.addPath(bolt)
        cg.fillPath()
        cg.restoreGState()
    }

    cg.saveGState()
    cg.addPath(bolt)
    cg.clip()
    let boltColors = [
        CGColor(colorSpace: sRGB, components: [1.0, 1.0, 1.0, 1.0])!,
        CGColor(colorSpace: sRGB, components: [0.80, 0.98, 0.92, 1.0])!
    ] as CFArray
    if let boltGrad = CGGradient(colorsSpace: sRGB, colors: boltColors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
            boltGrad,
            start: CGPoint(x: 512, y: 700),
            end: CGPoint(x: 512, y: 320),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    cg.restoreGState()

    // 7. Subtle glass specular inner border
    cg.saveGState()
    let insetBorder = cardRect.insetBy(dx: 4, dy: 4)
    let borderPath = makeRoundedSquirclePath(in: insetBorder, cornerRadius: cardRadius - 4)
    cg.setStrokeColor(CGColor(colorSpace: sRGB, components: [1.0, 1.0, 1.0, 0.16])!)
    cg.setLineWidth(8)
    cg.addPath(borderPath)
    cg.strokePath()
    cg.restoreGState()

    cg.restoreGState() // end squircle clip

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "VoltHubIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    return pngData
}

@MainActor
private func generateICNS(outputPath: String) throws {
    let fm = FileManager.default
    let tempBase = fm.temporaryDirectory.appendingPathComponent("VoltHubIcon-\(UUID().uuidString)", isDirectory: true)
    let iconsetDir = tempBase.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempBase) }

    var cache: [Int: Data] = [:]
    for spec in iconSpecs {
        let data: Data
        if let existing = cache[spec.pixels] {
            data = existing
        } else {
            let rendered = try renderIconPNG(pixels: spec.pixels)
            cache[spec.pixels] = rendered
            data = rendered
        }
        try data.write(to: iconsetDir.appendingPathComponent(spec.filename), options: .atomic)
    }

    let outputURL = URL(fileURLWithPath: outputPath)
    try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputURL.path]
    try proc.run()
    proc.waitUntilExit()

    guard proc.terminationStatus == 0, fm.fileExists(atPath: outputURL.path) else {
        throw NSError(
            domain: "VoltHubIcon",
            code: Int(proc.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "iconutil failed with status \(proc.terminationStatus)"]
        )
    }
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("Usage: generate-icon.swift <output.icns>\n".utf8))
    exit(1)
}

do {
    try MainActor.assumeIsolated {
        try generateICNS(outputPath: args[1])
    }
} catch {
    FileHandle.standardError.write(Data("Icon generation failed: \(error)\n".utf8))
    exit(1)
}
