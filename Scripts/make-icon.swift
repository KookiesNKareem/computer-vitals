#!/usr/bin/env swift
// Generates the Computer Vitals application icon.
//
// The mark is original: a pulse trace crossing a dark rounded square, with the
// waveform in the product's own electric cyan. It is drawn in code rather than
// hand-authored so it is reproducible and reviewable as a diff, and the rendered
// .icns is checked in so a clean clone builds without running this.
//
// Usage:  swift Scripts/make-icon.swift Resources
//         (writes AppIcon.icns, via a temporary .iconset that iconutil consumes)

import AppKit
import Foundation

let outputDirectory = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources"
let iconsetPath = (outputDirectory as NSString).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(
    atPath: iconsetPath, withIntermediateDirectories: true
)

/// The palette, matching `VitalsTheme`. Duplicated deliberately: this script runs
/// outside the package and must not depend on it.
let ground = NSColor(srgbRed: 6 / 255, green: 8 / 255, blue: 10 / 255, alpha: 1)
let panel = NSColor(srgbRed: 13 / 255, green: 17 / 255, blue: 22 / 255, alpha: 1)
let brand = NSColor(srgbRed: 63 / 255, green: 224 / 255, blue: 240 / 255, alpha: 1)
let hairline = NSColor(srgbRed: 35 / 255, green: 44 / 255, blue: 53 / 255, alpha: 1)

func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let context = NSGraphicsContext.current?.cgContext else { return image }
    context.setShouldAntialias(true)

    // macOS icons sit inside a rounded square with breathing room around it.
    let inset = size * 0.055
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let corner = rect.width * 0.225

    let squircle = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)

    // A vertical wash so the tile reads as a physical instrument face rather than flat fill.
    context.saveGState()
    squircle.addClip()
    let gradient = NSGradient(colors: [panel, ground])
    gradient?.draw(in: rect, angle: 90)
    context.restoreGState()

    // Hairline edge, the same one the panels use.
    hairline.setStroke()
    squircle.lineWidth = max(1, size * 0.008)
    squircle.stroke()

    // A faint baseline the trace departs from, so the spike has something to be measured
    // against.
    let midY = rect.midY
    let traceInset = rect.width * 0.14
    let baseline = NSBezierPath()
    baseline.move(to: CGPoint(x: rect.minX + traceInset, y: midY))
    baseline.line(to: CGPoint(x: rect.maxX - traceInset, y: midY))
    brand.withAlphaComponent(0.18).setStroke()
    baseline.lineWidth = max(1, size * 0.012)
    baseline.stroke()

    // The pulse itself.
    let left = rect.minX + traceInset
    let right = rect.maxX - traceInset
    let span = right - left
    let amplitude = rect.height * 0.26

    let trace = NSBezierPath()
    trace.lineJoinStyle = .round
    trace.lineCapStyle = .round
    trace.lineWidth = max(1.5, size * 0.062)
    trace.move(to: CGPoint(x: left, y: midY))
    trace.line(to: CGPoint(x: left + span * 0.28, y: midY))
    trace.line(to: CGPoint(x: left + span * 0.40, y: midY + amplitude))
    trace.line(to: CGPoint(x: left + span * 0.55, y: midY - amplitude * 0.82))
    trace.line(to: CGPoint(x: left + span * 0.66, y: midY))
    trace.line(to: CGPoint(x: right, y: midY))

    // A soft glow under the stroke: instrument traces bloom, and it keeps the mark
    // legible at 16pt where the stroke alone would thin out.
    context.saveGState()
    context.setShadow(
        offset: .zero, blur: size * 0.06, color: brand.withAlphaComponent(0.55).cgColor
    )
    brand.setStroke()
    trace.stroke()
    context.restoreGState()

    return image
}

/// The sizes `iconutil` expects, including the @2x variants.
let variants: [(name: String, pixels: CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1_024),
]

for variant in variants {
    let image = drawIcon(size: variant.pixels)
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:])
    else {
        FileHandle.standardError.write(Data("failed to render \(variant.name)\n".utf8))
        exit(1)
    }
    let path = (iconsetPath as NSString).appendingPathComponent("\(variant.name).png")
    try png.write(to: URL(fileURLWithPath: path))
}

// iconutil is the supported way to produce an .icns and ships with macOS.
let icnsPath = (outputDirectory as NSString).appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetPath, "-o", icnsPath]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write(Data("iconutil failed\n".utf8))
    exit(1)
}

// The iconset is an intermediate; only the .icns is checked in.
try? FileManager.default.removeItem(atPath: iconsetPath)
print("wrote \(icnsPath)")
