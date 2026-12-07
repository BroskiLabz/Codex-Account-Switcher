#!/usr/bin/env swift
/// Generates the dark macOS app tile and a simplified vector menu-bar template.

import AppKit
import Foundation
import SwiftUI

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let rootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let assetsURL = rootURL.appendingPathComponent("assets", isDirectory: true)
let logoURL = assetsURL.appendingPathComponent("account-switcher-logo.png")
let masterPNGURL = assetsURL.appendingPathComponent("app-icon-1024.png")
let icnsURL = assetsURL.appendingPathComponent("AppIcon.icns")
let menuBarURL = rootURL.appendingPathComponent("Sources/CodexAccountSwitcher/Resources/menu-bar-logo.pdf")

guard let logoData = try? Data(contentsOf: logoURL),
      let logoProvider = CGDataProvider(data: logoData as CFData),
      let logoCG = CGImage(
          pngDataProviderSource: logoProvider,
          decode: nil,
          shouldInterpolate: true,
          intent: .defaultIntent
      ) else {
    fputs("Failed to load \(logoURL.path)\n", stderr)
    exit(1)
}

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func renderMenuBarTemplate() throws {
    let symbolURL = assetsURL.appendingPathComponent("openai-symbol.pdf")
    guard let symbol = CGPDFDocument(symbolURL as CFURL)?.page(at: 1) else {
        fputs("Failed to load \(symbolURL.path)\n", stderr)
        exit(1)
    }
    let data = NSMutableData()
    var bounds = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    guard let consumer = CGDataConsumer(data: data),
          let ctx = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
        fputs("Failed to create menu-bar PDF\n", stderr)
        exit(1)
    }
    ctx.beginPDFPage(nil)
    ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
    ctx.setLineWidth(44)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for x in [40.0, 574.0] {
        let card = CGRect(x: x, y: 305, width: 410, height: 410)
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: 80, cornerHeight: 80, transform: nil))
        ctx.strokePath()
        ctx.saveGState()
        ctx.concatenate(symbol.getDrawingTransform(.mediaBox, rect: card.insetBy(dx: 55, dy: 55), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(symbol)
        ctx.restoreGState()
    }
    // Outline cards and flat arrows preserve detail when macOS tints the 17.5pt template.
    ctx.move(to: CGPoint(x: 220, y: 790))
    ctx.addCurve(to: CGPoint(x: 804, y: 790), control1: CGPoint(x: 400, y: 990), control2: CGPoint(x: 624, y: 990))
    ctx.move(to: CGPoint(x: 780, y: 915))
    ctx.addLine(to: CGPoint(x: 804, y: 790))
    ctx.addLine(to: CGPoint(x: 674, y: 820))
    ctx.move(to: CGPoint(x: 804, y: 234))
    ctx.addCurve(to: CGPoint(x: 220, y: 234), control1: CGPoint(x: 624, y: 34), control2: CGPoint(x: 400, y: 34))
    ctx.move(to: CGPoint(x: 244, y: 109))
    ctx.addLine(to: CGPoint(x: 220, y: 234))
    ctx.addLine(to: CGPoint(x: 350, y: 204))
    ctx.strokePath()
    ctx.endPDFPage()
    ctx.closePDF()
    guard let document = CGPDFDocument(CGDataProvider(data: data as CFData)!),
          document.numberOfPages == 1,
          document.page(at: 1)?.getBoxRect(.mediaBox) == bounds else {
        fputs("Invalid menu-bar PDF\n", stderr)
        exit(1)
    }
    try (data as Data).write(to: menuBarURL)
}

func renderIcon(pixels: Int) -> Data {
    let scale = CGFloat(pixels) / 1024.0
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Failed to create CGContext for \(pixels)px\n", stderr)
        exit(1)
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: scale, y: scale)

    // macOS 11+ HIG icon grid: 824x824 continuous squircle centered at (100, 100).
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = RoundedRectangle(cornerRadius: 185.4, style: .continuous)
        .path(in: tileRect)
        .cgPath

    // Soft downward drop shadow well inside the 100px outer margin (negative Y in CG coords).
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -12 * scale),
        blur: 24 * scale,
        color: CGColor(gray: 0, alpha: 0.25)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.035, 0.035, 0.035, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to the dark tile so the white mark stays legible in both Dock appearances.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(colorSpace: colorSpace, components: [0.055, 0.055, 0.055, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.016, 0.016, 0.016, 1.0])!,
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 100, y: 924),
        end: CGPoint(x: 924, y: 100),
        options: []
    )

    ctx.draw(logoCG, in: CGRect(x: 140, y: 140, width: 744, height: 744))

    // A subtle rim separates the black tile from a dark Dock.
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.22, 0.22, 0.22, 0.82])!)
    ctx.setLineWidth(5)
    ctx.strokePath()
    ctx.restoreGState()

    guard let image = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for \(pixels)px\n", stderr)
        exit(1)
    }
    return png
}

let masterPNG = renderIcon(pixels: 1024)
try masterPNG.write(to: masterPNGURL)
try renderMenuBarTemplate()

let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("codex-account-switcher-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let iconsetSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

var renderedBySize: [Int: Data] = [1024: masterPNG]
for (filename, pixels) in iconsetSpecs {
    let data = renderedBySize[pixels] ?? {
        let rendered = renderIcon(pixels: pixels)
        renderedBySize[pixels] = rendered
        return rendered
    }()
    try data.write(to: iconsetDir.appendingPathComponent(filename))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    fputs("iconutil failed with exit status \(iconutil.terminationStatus)\n", stderr)
    exit(iconutil.terminationStatus)
}

print("Generated \(masterPNGURL.path), \(icnsURL.path), and \(menuBarURL.path)")
