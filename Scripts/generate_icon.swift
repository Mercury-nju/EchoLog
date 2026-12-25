#!/usr/bin/env swift
import Foundation
import AppKit

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderStudio3DWhiteIcon(pixelSize: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    nsCtx.imageInterpolation = .high
    NSGraphicsContext.current = nsCtx

    let s = CGFloat(pixelSize)
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // Standard macOS squircle tile (~9.6% margin on 1024px canvas)
    let inset = s * 0.096
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = tileRect.width * 0.2237
    let tilePath = NSBezierPath(roundedRect: tileRect, xRadius: cornerRadius, yRadius: cornerRadius)

    // 1. Tile outer drop shadow
    ctx.saveGState()
    let tileShadow = NSShadow()
    tileShadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
    tileShadow.shadowOffset = NSSize(width: 0, height: -s * 0.015)
    tileShadow.shadowBlurRadius = s * 0.028
    tileShadow.set()
    NSColor.white.setFill()
    tilePath.fill()
    ctx.restoreGState()

    // 2. Sculpted 3D ceramic-white base surface
    ctx.saveGState()
    tilePath.addClip()

    let baseGrad = NSGradient(colorsAndLocations:
        (NSColor(calibratedRed: 1.00, green: 1.00, blue: 1.00, alpha: 1.0), 0.0),
        (NSColor(calibratedRed: 0.975, green: 0.980, blue: 0.990, alpha: 1.0), 0.52),
        (NSColor(calibratedRed: 0.915, green: 0.925, blue: 0.945, alpha: 1.0), 1.0)
    )!
    baseGrad.draw(in: tilePath, angle: -90)

    // Subtle overhead softbox radial sheen
    let sheenCenter = CGPoint(x: tileRect.midX - tileRect.width * 0.12, y: tileRect.maxY - tileRect.height * 0.14)
    let sheenColors = [
        NSColor.white.withAlphaComponent(0.85).cgColor,
        NSColor.white.withAlphaComponent(0.0).cgColor
    ] as CFArray
    if let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sheenColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            sheen,
            startCenter: sheenCenter,
            startRadius: 0,
            endCenter: sheenCenter,
            endRadius: tileRect.width * 0.62,
            options: []
        )
    }

    // Subtle recessed circular ceramic well in the center for tactile 3D depth
    let wellDiameter = tileRect.width * 0.78
    let wellRect = CGRect(
        x: tileRect.midX - wellDiameter / 2,
        y: tileRect.midY - wellDiameter / 2,
        width: wellDiameter,
        height: wellDiameter
    )
    let wellGrad = NSGradient(colorsAndLocations:
        (NSColor(calibratedRed: 0.89, green: 0.905, blue: 0.93, alpha: 0.52), 0.0),
        (NSColor(calibratedRed: 0.96, green: 0.965, blue: 0.98, alpha: 0.25), 0.55),
        (NSColor.white.withAlphaComponent(0.65), 1.0)
    )!
    wellGrad.draw(in: NSBezierPath(ovalIn: wellRect), angle: -90)

    // Subtle warm coral ambient bounce glow on the white ceramic floor behind the red center bar
    let coralGlowCenter = CGPoint(x: tileRect.midX, y: tileRect.midY - tileRect.height * 0.03)
    let coralGlowColors = [
        NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.23, alpha: 0.20).cgColor,
        NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.23, alpha: 0.0).cgColor
    ] as CFArray
    if let coralGlow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: coralGlowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            coralGlow,
            startCenter: coralGlowCenter,
            startRadius: 0,
            endCenter: coralGlowCenter,
            endRadius: tileRect.width * 0.34,
            options: []
        )
    }

    // 3. Five chunky, sculpted 3D capsule waveform bars
    // Bold proportions so every bar reads crisply even at 32px / 64px in Finder & Dock
    let barFractions: [CGFloat] = [0.23, 0.43, 0.60, 0.43, 0.23]
    let barWidth = tileRect.width * 0.102
    let barSpacing = tileRect.width * 0.044
    let totalW = CGFloat(barFractions.count) * barWidth + CGFloat(barFractions.count - 1) * barSpacing
    let startX = tileRect.midX - totalW / 2.0
    let centerY = tileRect.midY

    for (idx, hFrac) in barFractions.enumerated() {
        let isCenter = (idx == 2)
        let h = tileRect.height * hFrac
        let x = startX + CGFloat(idx) * (barWidth + barSpacing)
        let y = centerY - h / 2.0
        let barRect = CGRect(x: x, y: y, width: barWidth, height: h)
        let r = barWidth / 2.0
        let barPath = NSBezierPath(roundedRect: barRect, xRadius: r, yRadius: r)

        // (a) Soft wide studio cast shadow (filled with bar's own base color so zero dark fringe ever peeks out!)
        let baseFillColor = isCenter
            ? NSColor(calibratedRed: 0.95, green: 0.24, blue: 0.22, alpha: 1.0)
            : NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.22, alpha: 1.0)

        ctx.saveGState()
        let wideShadow = NSShadow()
        wideShadow.shadowColor = isCenter
            ? NSColor(calibratedRed: 0.85, green: 0.18, blue: 0.16, alpha: 0.34)
            : NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.16, alpha: 0.28)
        wideShadow.shadowOffset = NSSize(width: s * 0.008, height: -s * 0.022)
        wideShadow.shadowBlurRadius = s * 0.032
        wideShadow.set()
        baseFillColor.setFill()
        barPath.fill()
        ctx.restoreGState()

        // (b) Tight contact shadow directly under the capsule
        ctx.saveGState()
        let tightShadow = NSShadow()
        tightShadow.shadowColor = isCenter
            ? NSColor(calibratedRed: 0.72, green: 0.12, blue: 0.12, alpha: 0.30)
            : NSColor.black.withAlphaComponent(0.28)
        tightShadow.shadowOffset = NSSize(width: s * 0.002, height: -s * 0.007)
        tightShadow.shadowBlurRadius = s * 0.010
        tightShadow.set()
        baseFillColor.setFill()
        barPath.fill()
        ctx.restoreGState()

        // (c) 3D cylindrical capsule body gradient
        ctx.saveGState()
        barPath.addClip()

        if isCenter {
            // Vivid glossy vermilion / coral-red 3D capsule
            let verticalGrad = NSGradient(colorsAndLocations:
                (NSColor(calibratedRed: 1.00, green: 0.42, blue: 0.35, alpha: 1.0), 0.0),
                (NSColor(calibratedRed: 0.96, green: 0.22, blue: 0.20, alpha: 1.0), 0.48),
                (NSColor(calibratedRed: 0.76, green: 0.10, blue: 0.12, alpha: 1.0), 1.0)
            )!
            verticalGrad.draw(in: barPath, angle: -82)

            // Cylindrical horizontal rim shading
            let cylGrad = NSGradient(colorsAndLocations:
                (NSColor.white.withAlphaComponent(0.28), 0.0),
                (NSColor.white.withAlphaComponent(0.05), 0.28),
                (NSColor.black.withAlphaComponent(0.0), 0.55),
                (NSColor.black.withAlphaComponent(0.22), 1.0)
            )!
            cylGrad.draw(in: barPath, angle: 0)
        } else {
            // Deep satin obsidian-graphite 3D capsule
            let verticalGrad = NSGradient(colorsAndLocations:
                (NSColor(calibratedRed: 0.30, green: 0.33, blue: 0.39, alpha: 1.0), 0.0),
                (NSColor(calibratedRed: 0.15, green: 0.17, blue: 0.21, alpha: 1.0), 0.50),
                (NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.13, alpha: 1.0), 1.0)
            )!
            verticalGrad.draw(in: barPath, angle: -82)

            // Cylindrical horizontal shading for round 3D volume
            let cylGrad = NSGradient(colorsAndLocations:
                (NSColor.white.withAlphaComponent(0.20), 0.0),
                (NSColor.white.withAlphaComponent(0.04), 0.30),
                (NSColor.black.withAlphaComponent(0.0), 0.58),
                (NSColor.black.withAlphaComponent(0.28), 1.0)
            )!
            cylGrad.draw(in: barPath, angle: 0)
        }

        // (d) Soft ray-traced radial dome specular highlight on upper-left cap of each 3D capsule
        let domeCenter = CGPoint(x: barRect.minX + barWidth * 0.36, y: barRect.maxY - barWidth * 0.44)
        let domeColors = [
            NSColor.white.withAlphaComponent(isCenter ? 0.50 : 0.32).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ] as CFArray
        if let domeGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: domeColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                domeGrad,
                startCenter: domeCenter,
                startRadius: 0,
                endCenter: domeCenter,
                endRadius: barWidth * 0.95,
                options: []
            )
        }

        ctx.restoreGState()
    }

    // 4. Inner 3D ceramic bevel highlight along top edge of tile
    let innerRect = tileRect.insetBy(dx: max(1.0, s * 0.005), dy: max(1.0, s * 0.005))
    let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: cornerRadius - s * 0.004, yRadius: cornerRadius - s * 0.004)
    NSColor.white.withAlphaComponent(0.85).setStroke()
    innerPath.lineWidth = max(1.0, s * 0.007)
    innerPath.stroke()

    ctx.restoreGState()

    // 5. Crisp subtle outer rim so the white tile stays razor-sharp on any Finder/Dock wallpaper
    NSColor.black.withAlphaComponent(0.10).setStroke()
    tilePath.lineWidth = max(1.0, s * 0.004)
    tilePath.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let specs: [(name: String, size: Int)] = [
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

for spec in specs {
    let rep = renderStudio3DWhiteIcon(pixelSize: spec.size)
    if let pngData = rep.representation(using: .png, properties: [:]) {
        try pngData.write(to: outputDir.appendingPathComponent(spec.name))
    }
}
