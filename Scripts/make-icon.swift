// Renders the application icon (a waveform with a cut marker) and packs it
// into an .icns. Run from the project root:
//
//     swift Scripts/make-icon.swift Resources/AppIcon.icns

import AppKit

let arguments = CommandLine.arguments
let outputPath = arguments.count > 1 ? arguments[1] : "Resources/AppIcon.icns"

// File names iconutil expects, with their pixel sizes.
let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

// Relative heights of the bars between the fades, so the picture is the same on every run.
let shape: [CGFloat] = [0.55, 0.78, 0.62, 0.9, 0.7, 0.84, 0.6, 0.95, 0.74, 0.66, 0.88, 0.58, 0.8]

func colour(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Draws into a 1024×1024 space; `simple` leaves few thick bars for tiny sizes.
func drawIcon(_ ctx: CGContext, simple: Bool) {
    let plate = CGPath(
        roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
        cornerWidth: 186, cornerHeight: 186, transform: nil
    )

    ctx.saveGState()
    ctx.addPath(plate)
    ctx.clip()

    // Background: sky blue into violet.
    ctx.saveGState()
    ctx.addPath(plate)
    ctx.clip()
    let background = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [colour(0x1D4ED8), colour(0x2563EB), colour(0x7C3AED)] as CFArray,
        locations: [0, 0.55, 1]
    )!
    ctx.drawLinearGradient(background, start: CGPoint(x: 180, y: 924), end: CGPoint(x: 844, y: 100), options: [])
    // Glass highlight along the top edge.
    let highlight = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [colour(0xFFFFFF, alpha: 0.28), colour(0xFFFFFF, alpha: 0)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(highlight, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    // Waveform bars, fading in on the left and out on the right.
    let centre = CGPoint(x: 512, y: 512)
    let barWidth: CGFloat = simple ? 62 : 24
    let pitch: CGFloat = simple ? 124 : 46
    let cutGap: CGFloat = simple ? 150 : 96
    let count = simple ? 6 : shape.count
    let amplitude: CGFloat = simple ? 290 : 300
    let bar = CGMutablePath()
    var rects: [CGRect] = []
    for index in 0..<count {
        let column = index - (count - 1) / 2
        let x = centre.x + CGFloat(column) * pitch + (column < 0 ? -cutGap / 2 : cutGap / 2)
        let level: CGFloat = simple ? shape[index % shape.count] : shape[index]
        // Fade ramps: the outermost bars are the shortest.
        let fromEdge = min(index, count - 1 - index)
        let fade: CGFloat = [0.22, 0.55, 0.85][min(fromEdge, 2)]
        let height = amplitude * 2 * level * fade
        rects.append(CGRect(x: x - barWidth / 2, y: centre.y - height / 2, width: barWidth, height: height))
        bar.addRoundedRect(
            in: rects[rects.count - 1],
            cornerWidth: barWidth / 2, cornerHeight: barWidth / 2
        )
    }
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: colour(0x000000, alpha: 0.28))
    ctx.setFillColor(colour(0xFFFFFF, alpha: 0.96))
    ctx.addPath(bar)
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    // The cut marker: a dashed line with a grip at each end.
    let marker = colour(0xFBBF24)
    let top: CGFloat = 196
    let bottom: CGFloat = 828
    ctx.setStrokeColor(marker)
    ctx.setLineWidth(24)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: simple ? [300, 40] : [52, 30])
    ctx.move(to: CGPoint(x: centre.x, y: top + 60))
    ctx.addLine(to: CGPoint(x: centre.x, y: bottom - 60))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    for y in [top, bottom] {
        let grip = CGRect(x: centre.x - 44, y: y - 36, width: 88, height: 72)
        ctx.addPath(CGPath(roundedRect: grip, cornerWidth: 20, cornerHeight: 20, transform: nil))
    }
    ctx.setFillColor(marker)
    ctx.fillPath()

    ctx.restoreGState()
}

func render(pixels: Int) -> Data? {
    // A bitmap context of the exact size: NSImage would render at the Retina scale.
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon(ctx, simple: pixels <= 64)
    guard
        let image = ctx.makeImage(),
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return nil }
    return png
}

let fileManager = FileManager.default
let iconsetURL = fileManager.temporaryDirectory
    .appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: iconsetURL) }

for variant in variants {
    guard let png = render(pixels: variant.pixels) else {
        FileHandle.standardError.write(Data("Could not render \(variant.pixels) px\n".utf8))
        exit(1)
    }
    try png.write(to: iconsetURL.appendingPathComponent("\(variant.name).png"))
}

let outputURL = URL(fileURLWithPath: outputPath)
try fileManager.createDirectory(
    at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true
)

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write(Data("iconutil failed with status \(iconutil.terminationStatus)\n".utf8))
    exit(iconutil.terminationStatus)
}
print("Wrote \(outputURL.path)")
