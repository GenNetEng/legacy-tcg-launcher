#!/usr/bin/env swift
// Renders the SparkLab icon SVGs into Resources/AppIcon.icns (AppKit + iconutil, no dependency).
// Usage: swift tools/make-icon.swift [svgDir] [outDir]
//   svgDir default docs/design/icon, outDir default Resources
// Art by size: full art for 64 px and up, simplified chip at 32 px, cards-only glyph at 16 px.
import AppKit
import Foundation

let args = CommandLine.arguments
let svgDir = args.count > 1 ? args[1] : "docs/design/icon"
let outDir = args.count > 2 ? args[2] : "Resources"

/// Temp work dir, removed on every exit path (exit() skips defers, so fail() cleans up itself).
nonisolated(unsafe) var workDir: URL?

func fail(_ message: String) -> Never {
    if let workDir { try? FileManager.default.removeItem(at: workDir) }
    FileHandle.standardError.write(Data("make-icon: \(message)\n".utf8))
    exit(1)
}

func loadSVG(_ name: String) -> NSImage {
    let url = URL(fileURLWithPath: svgDir).appendingPathComponent(name)
    guard let image = NSImage(contentsOf: url), image.isValid else { fail("cannot load \(url.path)") }
    return image
}

let full = loadSVG("sparklab-icon.svg")
let small = loadSVG("sparklab-icon-small.svg")
let tiny = loadSVG("sparklab-icon-tiny.svg")

func art(forPixels px: Int) -> NSImage {
    if px >= 64 { return full }
    if px >= 32 { return small }
    return tiny
}

func png(pixels px: Int) -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { fail("cannot allocate \(px) px bitmap") }
    rep.size = NSSize(width: px, height: px)
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { fail("no graphics context") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    art(forPixels: px).draw(in: NSRect(x: 0, y: 0, width: px, height: px),
                            from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else { fail("png encode failed") }
    return data
}

// (file name, pixel size)
let entries: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

let fm = FileManager.default
let work = fm.temporaryDirectory.appendingPathComponent("sparklab-iconset-\(UUID().uuidString)")
workDir = work
let iconset = work.appendingPathComponent("AppIcon.iconset")
do {
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
    for (name, px) in entries {
        try png(pixels: px).write(to: iconset.appendingPathComponent(name))
    }
    try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)
} catch { fail("\(error)") }

let out = URL(fileURLWithPath: outDir).appendingPathComponent("AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out.path]
do { try task.run() } catch { fail("cannot run iconutil: \(error)") }
task.waitUntilExit()
guard task.terminationStatus == 0 else { fail("iconutil failed (\(task.terminationStatus))") }
try? fm.removeItem(at: work)
print("Wrote \(out.path)")
