// Generates Boss Audio's brand assets from app/Assets/star-alt-3.svg geometry.
//
//   swiftc -O make-icons.swift -o /tmp/boss-audio-make-icons
//   /tmp/boss-audio-make-icons ../..    # repo root
//
// The Contents.json files are checked in; this rewrites only the PDF and PNGs.
// See app/Assets/README.md and the root CREDITS.md.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The source is a 24x24 outline star (stroke 2, round caps/joins).
// Keeping the path in its own coordinate space and transforming the context
// preserves the source proportions at every size.

func starPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 12, y: 3))
    path.addLine(to: CGPoint(x: 14.0357, y: 8.16153))
    path.addCurve(
        to: CGPoint(x: 14.4614, y: 9.0771),
        control1: CGPoint(x: 14.2236, y: 8.63799),
        control2: CGPoint(x: 14.3175, y: 8.87622)
    )
    path.addCurve(
        to: CGPoint(x: 14.9229, y: 9.53859),
        control1: CGPoint(x: 14.5889, y: 9.25516),
        control2: CGPoint(x: 14.7448, y: 9.41106)
    )
    path.addCurve(
        to: CGPoint(x: 15.8385, y: 9.96432),
        control1: CGPoint(x: 15.1238, y: 9.68245),
        control2: CGPoint(x: 15.362, y: 9.77641)
    )
    path.addLine(to: CGPoint(x: 21, y: 12))
    path.addLine(to: CGPoint(x: 15.8385, y: 14.0357))
    path.addCurve(
        to: CGPoint(x: 14.9229, y: 14.4614),
        control1: CGPoint(x: 15.362, y: 14.2236),
        control2: CGPoint(x: 15.1238, y: 14.3175)
    )
    path.addCurve(
        to: CGPoint(x: 14.4614, y: 14.9229),
        control1: CGPoint(x: 14.7448, y: 14.5889),
        control2: CGPoint(x: 14.5889, y: 14.7448)
    )
    path.addCurve(
        to: CGPoint(x: 14.0357, y: 15.8385),
        control1: CGPoint(x: 14.3175, y: 15.1238),
        control2: CGPoint(x: 14.2236, y: 15.362)
    )
    path.addLine(to: CGPoint(x: 12, y: 21))
    path.addLine(to: CGPoint(x: 9.96432, y: 15.8385))
    path.addCurve(
        to: CGPoint(x: 9.53859, y: 14.9229),
        control1: CGPoint(x: 9.77641, y: 15.362),
        control2: CGPoint(x: 9.68245, y: 15.1238)
    )
    path.addCurve(
        to: CGPoint(x: 9.0771, y: 14.4614),
        control1: CGPoint(x: 9.41106, y: 14.7448),
        control2: CGPoint(x: 9.25516, y: 14.5889)
    )
    path.addCurve(
        to: CGPoint(x: 8.16153, y: 14.0357),
        control1: CGPoint(x: 8.87622, y: 14.3175),
        control2: CGPoint(x: 8.63799, y: 14.2236)
    )
    path.addLine(to: CGPoint(x: 3, y: 12))
    path.addLine(to: CGPoint(x: 8.16153, y: 9.96432))
    path.addCurve(
        to: CGPoint(x: 9.0771, y: 9.53859),
        control1: CGPoint(x: 8.63799, y: 9.77641),
        control2: CGPoint(x: 8.87622, y: 9.68245)
    )
    path.addCurve(
        to: CGPoint(x: 9.53859, y: 9.0771),
        control1: CGPoint(x: 9.25516, y: 9.41106),
        control2: CGPoint(x: 9.41106, y: 9.25516)
    )
    path.addCurve(
        to: CGPoint(x: 9.96432, y: 8.16153),
        control1: CGPoint(x: 9.68245, y: 8.87622),
        control2: CGPoint(x: 9.77641, y: 8.63799)
    )
    path.closeSubpath()
    return path
}

func drawStar(in context: CGContext, viewBoxWidth: CGFloat = 24) {
    context.saveGState()
    context.setLineWidth(2)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.addPath(starPath())
    context.strokePath()
    context.restoreGState()
}

func makeMenuBarPDF(at url: URL) {
    guard let consumer = CGDataConsumer(url: url as CFURL) else {
        fatalError("could not create PDF consumer")
    }
    var mediaBox = CGRect(x: 0, y: 0, width: 18, height: 18)
    guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
        fatalError("could not create PDF context")
    }
    context.beginPDFPage(nil)
    context.setShouldAntialias(true)
    context.setStrokeColor(CGColor(gray: 0, alpha: 1))
    // SVG space (y down, 24x24) -> 18x18 points.
    context.translateBy(x: 0, y: 18)
    context.scaleBy(x: 0.75, y: -0.75)
    drawStar(in: context)
    context.endPDFPage()
    context.closePDF()
}

func makeAppIcon(size: Int, at url: URL) {
    guard let context = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("could not create bitmap context")
    }
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    let canvas = CGFloat(size)
    let tile = canvas * 824 / 1024
    let inset = (canvas - tile) / 2
    let tileRect = CGRect(x: inset, y: inset, width: tile, height: tile)
    let radius = tile * 185 / 824

    // Rounded orange tile.
    let tilePath = CGPath(
        roundedRect: tileRect,
        cornerWidth: radius,
        cornerHeight: radius,
        transform: nil
    )
    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let colors = [
        CGColor(red: 1.0, green: 0.7686, blue: 0.4196, alpha: 1),
        CGColor(red: 0.9490, green: 0.4157, blue: 0.0392, alpha: 1),
    ] as CFArray
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: tileRect.minX, y: tileRect.maxY),
        end: CGPoint(x: tileRect.maxX, y: tileRect.minY),
        options: []
    )
    context.restoreGState()

    // White outline star: visible ink is 58% of the tile width.
    // The ink spans 20 viewBox units (18 shape units plus a 1-unit stroke on
    // each side), so the viewBox maps to 58% * tile * 24 / 20.
    let viewBox = 0.58 * tile * 24 / 20
    let scale = viewBox / 24
    context.saveGState()
    context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.translateBy(
        x: canvas / 2 - viewBox / 2,
        y: canvas / 2 + viewBox / 2
    )
    context.scaleBy(x: scale, y: -scale)
    drawStar(in: context)
    context.restoreGState()

    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(
              url as CFURL,
              UTType.png.identifier as CFString,
              1,
              nil
          )
    else {
        fatalError("could not encode \(url.lastPathComponent)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("could not write \(url.lastPathComponent)")
    }
}

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let assets = root.appendingPathComponent("app/Assets.xcassets")
let menuSet = assets.appendingPathComponent("MenuBarStar.imageset")
let appSet = assets.appendingPathComponent("AppIcon.appiconset")

try FileManager.default.createDirectory(at: menuSet, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: appSet, withIntermediateDirectories: true)

makeMenuBarPDF(at: menuSet.appendingPathComponent("MenuBarStar.pdf"))

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]
for (size, name) in sizes {
    makeAppIcon(size: size, at: appSet.appendingPathComponent(name))
}
