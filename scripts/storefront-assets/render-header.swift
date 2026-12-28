import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Deterministic sRGB opaque RGB8 renderer for CodexBar's iOS 27 App Store Product Page Header (21:9).
// Run with the selected Xcode toolchain. This script never builds or launches the app.

struct HeaderError: Error, CustomStringConvertible {
    let description: String
}

struct HeaderOptions {
    let output: URL
    let proof: URL?
    let report: URL

    init(arguments: [String]) throws {
        var values: [String: String] = [:]
        let allowed = ["--output", "--proof", "--report"]
        var index = 1
        while index < arguments.count {
            let key = arguments[index]
            guard allowed.contains(key), values[key] == nil, index + 1 < arguments.count else {
                throw HeaderError(description: "Usage: render-header.swift --output PATH --report PATH [--proof PATH]")
            }
            values[key] = arguments[index + 1]
            index += 2
        }
        guard let outputPath = values["--output"], let reportPath = values["--report"] else {
            throw HeaderError(description: "--output and --report are required.")
        }
        output = URL(fileURLWithPath: outputPath).standardizedFileURL
        proof = values["--proof"].map { URL(fileURLWithPath: $0).standardizedFileURL }
        report = URL(fileURLWithPath: reportPath).standardizedFileURL
    }
}

struct SafeArea: Encodable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

struct BarEndpoint: Encodable {
    let name: String
    let x: Double
    let y: Double
    let height: Double
}

struct OverlayLuminance: Encodable {
    let topBandMean: Double
    let bottomBandMean: Double
}

struct HeaderReport: Encodable {
    let schemaVersion = 1
    let assetKind = "product_page_header"
    let concept = "three-glowing-bars"
    let renderer = "AppKit / CoreGraphics / sRGB / RGB8"
    let width: Int
    let height: Int
    let pngColorType = "RGB8"
    let safeArea: SafeArea
    let barEndpoints: [BarEndpoint]
    let overlayLuminance: OverlayLuminance
    let toolSha256: String
    let outputSha256: String
    let proofSha256: String?
    let macos: String
}

struct BarSpec {
    let name: String
    let centerY: CGFloat
    let fillEndX: CGFloat
    let startColor: NSColor
    let endColor: NSColor
    let glowColor: NSColor
}

enum HeaderCanvas {
    static let width = 3840
    static let height = 1646
    static let safeArea = SafeArea(x: 1097, y: 493, width: 1646, height: 661)
    static let trackHeight: CGFloat = 132
    static let fillInset: CGFloat = 16
    static var fillHeight: CGFloat { trackHeight - fillInset * 2 }

    static let bars: [BarSpec] = [
        BarSpec(
            name: "cyan",
            centerY: 618,
            fillEndX: 2540,
            startColor: srgb(10, 148, 255),
            endColor: srgb(76, 224, 255),
            glowColor: srgb(38, 198, 255, 0.55)
        ),
        BarSpec(
            name: "emerald",
            centerY: 823,
            fillEndX: 2150,
            startColor: srgb(38, 194, 46),
            endColor: srgb(122, 246, 68),
            glowColor: srgb(82, 232, 58, 0.52)
        ),
        BarSpec(
            name: "amber",
            centerY: 1028,
            fillEndX: 1680,
            startColor: srgb(245, 132, 0),
            endColor: srgb(255, 204, 56),
            glowColor: srgb(255, 168, 24, 0.55)
        ),
    ]
}

func srgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
}

func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func flipRect(_ rect: CGRect, canvasHeight: CGFloat) -> CGRect {
    CGRect(
        x: rect.origin.x,
        y: canvasHeight - rect.origin.y - rect.height,
        width: rect.width,
        height: rect.height
    )
}

func flipPoint(_ point: CGPoint, canvasHeight: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: canvasHeight - point.y)
}

func drawBackground(in ctx: CGContext, colorSpace: CGColorSpace, width: CGFloat, height: CGFloat) {
    let colors = [srgb(7, 13, 24).cgColor, srgb(13, 23, 39).cgColor, srgb(18, 30, 50).cgColor] as CFArray
    if let linear = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 0.52, 1]) {
        ctx.drawLinearGradient(
            linear,
            start: CGPoint(x: width * 0.5, y: height),
            end: CGPoint(x: width * 0.5, y: 0),
            options: []
        )
    }
    let blueCenter = flipPoint(CGPoint(x: width * 0.24, y: height * 0.28), canvasHeight: height)
    if let blueGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [srgb(24, 168, 255, 0.15).cgColor, srgb(24, 168, 255, 0).cgColor] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawRadialGradient(
            blueGlow,
            startCenter: blueCenter,
            startRadius: 0,
            endCenter: blueCenter,
            endRadius: width * 0.42,
            options: []
        )
    }
    let amberCenter = flipPoint(CGPoint(x: width * 0.78, y: height * 0.72), canvasHeight: height)
    if let amberGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [srgb(255, 152, 36, 0.13).cgColor, srgb(255, 152, 36, 0).cgColor] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawRadialGradient(
            amberGlow,
            startCenter: amberCenter,
            startRadius: 0,
            endCenter: amberCenter,
            endRadius: width * 0.40,
            options: []
        )
    }
}

func drawCalibrationTicks(in ctx: CGContext, width: CGFloat, height: CGFloat) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    for xPos in stride(from: CGFloat(160), to: width, by: 160) {
        let distance = abs(xPos - width * 0.5) / (width * 0.5)
        let alpha = max(0.015, 0.065 * (1.0 - distance * 0.85))
        ctx.setStrokeColor(srgb(190, 215, 245, alpha).cgColor)
        ctx.setLineWidth(2)
        ctx.move(to: flipPoint(CGPoint(x: xPos, y: 500), canvasHeight: height))
        ctx.addLine(to: flipPoint(CGPoint(x: xPos, y: 1146), canvasHeight: height))
        ctx.strokePath()
    }
}

func drawBar(_ bar: BarSpec, in ctx: CGContext, colorSpace: CGColorSpace, width: CGFloat, height: CGFloat) {
    let trackH = HeaderCanvas.trackHeight
    let fillH = HeaderCanvas.fillHeight
    let plateRect = flipRect(
        CGRect(x: -40, y: bar.centerY - trackH * 0.5 - 14, width: width + 80, height: trackH + 28),
        canvasHeight: height
    )
    ctx.saveGState()
    ctx.setFillColor(srgb(11, 18, 30, 0.72).cgColor)
    ctx.fill(plateRect)
    ctx.setStrokeColor(srgb(130, 160, 200, 0.14).cgColor)
    ctx.setLineWidth(2)
    ctx.move(to: CGPoint(x: 0, y: plateRect.maxY))
    ctx.addLine(to: CGPoint(x: width, y: plateRect.maxY))
    ctx.strokePath()
    ctx.setStrokeColor(srgb(0, 0, 0, 0.55).cgColor)
    ctx.move(to: CGPoint(x: 0, y: plateRect.minY))
    ctx.addLine(to: CGPoint(x: width, y: plateRect.minY))
    ctx.strokePath()
    ctx.restoreGState()

    let channelRect = flipRect(
        CGRect(x: -60, y: bar.centerY - trackH * 0.5, width: width + 120, height: trackH),
        canvasHeight: height
    )
    ctx.saveGState()
    ctx.setFillColor(srgb(6, 10, 18, 0.92).cgColor)
    ctx.fill(channelRect)
    ctx.restoreGState()

    let capCenter = flipPoint(CGPoint(x: bar.fillEndX - 30, y: bar.centerY), canvasHeight: height)
    if let capGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [bar.glowColor.cgColor, bar.glowColor.withAlphaComponent(0).cgColor] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawRadialGradient(
            capGlow,
            startCenter: capCenter,
            startRadius: 0,
            endCenter: capCenter,
            endRadius: 340,
            options: []
        )
    }

    let fillRect = flipRect(
        CGRect(x: -80, y: bar.centerY - fillH * 0.5, width: bar.fillEndX + 80, height: fillH),
        canvasHeight: height
    )
    let fillPath = CGPath(roundedRect: fillRect, cornerWidth: fillH * 0.5, cornerHeight: fillH * 0.5, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 48, color: bar.glowColor.cgColor)
    ctx.addPath(fillPath)
    ctx.setFillColor(bar.endColor.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(fillPath)
    ctx.clip()
    if let fillGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [bar.startColor.cgColor, bar.endColor.cgColor] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            fillGradient,
            start: CGPoint(x: 0, y: fillRect.midY),
            end: CGPoint(x: bar.fillEndX, y: fillRect.midY),
            options: []
        )
    }
    let specRect = CGRect(x: fillRect.minX, y: fillRect.midY + fillH * 0.08, width: fillRect.width, height: fillH * 0.34)
    if let specGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [srgb(255, 255, 255, 0.34).cgColor, srgb(255, 255, 255, 0).cgColor] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            specGradient,
            start: CGPoint(x: 0, y: specRect.maxY),
            end: CGPoint(x: 0, y: specRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(fillPath)
    ctx.setStrokeColor(srgb(255, 255, 255, 0.35).cgColor)
    ctx.setLineWidth(2.5)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawVignettes(in ctx: CGContext, colorSpace: CGColorSpace, width: CGFloat, height: CGFloat) {
    if let topVig = CGGradient(
        colorsSpace: colorSpace,
        colors: [srgb(5, 9, 17, 0.72).cgColor, srgb(5, 9, 17, 0).cgColor] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            topVig,
            start: CGPoint(x: width * 0.5, y: height),
            end: CGPoint(x: width * 0.5, y: height - 460),
            options: []
        )
    }
    if let botVig = CGGradient(
        colorsSpace: colorSpace,
        colors: [srgb(5, 9, 17, 0.78).cgColor, srgb(5, 9, 17, 0).cgColor] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            botVig,
            start: CGPoint(x: width * 0.5, y: 0),
            end: CGPoint(x: width * 0.5, y: 460),
            options: []
        )
    }
}

func drawSafeZoneOverlay(in ctx: CGContext, width: CGFloat, height: CGFloat) {
    let area = HeaderCanvas.safeArea
    let safe = flipRect(
        CGRect(x: area.x, y: area.y, width: area.width, height: area.height),
        canvasHeight: height
    )
    ctx.saveGState()
    let maskPath = CGMutablePath()
    maskPath.addRect(CGRect(x: 0, y: 0, width: width, height: height))
    maskPath.addRect(safe)
    ctx.addPath(maskPath)
    ctx.setFillColor(srgb(0, 0, 0, 0.38).cgColor)
    ctx.fillPath(using: .evenOdd)

    ctx.setStrokeColor(srgb(66, 226, 255, 0.95).cgColor)
    ctx.setLineWidth(6)
    ctx.setLineDash(phase: 0, lengths: [24, 16])
    ctx.stroke(safe)
    ctx.restoreGState()

    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 38, weight: .semibold),
        .foregroundColor: srgb(120, 236, 255, 0.95),
    ]
    NSAttributedString(string: "HEADER SAFE AREA \(area.width)x\(area.height)", attributes: attrs)
        .draw(at: CGPoint(x: safe.minX + 20, y: safe.maxY + 14))
}

func measureOverlayBandLuminance(in context: CGContext) throws -> OverlayLuminance {
    guard let data = context.data else {
        throw HeaderError(description: "Cannot access pixel buffer for luminance check.")
    }
    let buffer = data.bindMemory(to: UInt8.self, capacity: HeaderCanvas.width * HeaderCanvas.height * 4)
    let strideBytes = context.bytesPerRow
    let topEnd = HeaderCanvas.safeArea.y
    let bottomStart = HeaderCanvas.safeArea.y + HeaderCanvas.safeArea.height

    func meanLuminance(yStart: Int, yEnd: Int) -> Double {
        var sum = 0.0
        var count = 0
        for row in stride(from: yStart, to: yEnd, by: 4) {
            let rowOffset = row * strideBytes
            for col in stride(from: 0, to: HeaderCanvas.width, by: 8) {
                let idx = rowOffset + col * 4
                let red = Double(buffer[idx]) / 255.0
                let green = Double(buffer[idx + 1]) / 255.0
                let blue = Double(buffer[idx + 2]) / 255.0
                sum += 0.2126 * red + 0.7152 * green + 0.0722 * blue
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }

    return OverlayLuminance(
        topBandMean: (meanLuminance(yStart: 0, yEnd: topEnd) * 10_000).rounded() / 10_000,
        bottomBandMean: (meanLuminance(yStart: bottomStart, yEnd: HeaderCanvas.height) * 10_000).rounded() / 10_000
    )
}

func renderHeader(withProof: Bool) throws -> (Data, OverlayLuminance) {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: HeaderCanvas.width,
              height: HeaderCanvas.height,
              bitsPerComponent: 8,
              bytesPerRow: HeaderCanvas.width * 4,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          )
    else {
        throw HeaderError(description: "Cannot allocate opaque sRGB header canvas.")
    }

    let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high

    let width = CGFloat(HeaderCanvas.width)
    let height = CGFloat(HeaderCanvas.height)
    drawBackground(in: ctx, colorSpace: colorSpace, width: width, height: height)
    drawCalibrationTicks(in: ctx, width: width, height: height)
    for bar in HeaderCanvas.bars {
        drawBar(bar, in: ctx, colorSpace: colorSpace, width: width, height: height)
    }
    drawVignettes(in: ctx, colorSpace: colorSpace, width: width, height: height)
    graphics.flushGraphics()

    let luminance = try measureOverlayBandLuminance(in: ctx)
    if withProof {
        drawSafeZoneOverlay(in: ctx, width: width, height: height)
        graphics.flushGraphics()
    }

    let png = NSMutableData()
    guard let image = ctx.makeImage(),
          let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
    else {
        throw HeaderError(description: "Cannot encode header PNG.")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw HeaderError(description: "Cannot finalize header PNG.")
    }
    return (png as Data, luminance)
}

func run() throws {
    let options = try HeaderOptions(arguments: CommandLine.arguments)
    let (cleanPNG, luminance) = try renderHeader(withProof: false)
    try FileManager.default.createDirectory(
        at: options.output.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try cleanPNG.write(to: options.output, options: .atomic)

    var proofDigest: String?
    if let proofURL = options.proof {
        let (proofPNG, _) = try renderHeader(withProof: true)
        try FileManager.default.createDirectory(
            at: proofURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try proofPNG.write(to: proofURL, options: .atomic)
        proofDigest = sha256(proofPNG)
    }

    let toolData = try Data(contentsOf: URL(fileURLWithPath: #filePath))
    let endpoints = HeaderCanvas.bars.map {
        BarEndpoint(name: $0.name, x: Double($0.fillEndX), y: Double($0.centerY), height: Double(HeaderCanvas.fillHeight))
    }
    let report = HeaderReport(
        width: HeaderCanvas.width,
        height: HeaderCanvas.height,
        safeArea: HeaderCanvas.safeArea,
        barEndpoints: endpoints,
        overlayLuminance: luminance,
        toolSha256: sha256(toolData),
        outputSha256: sha256(cleanPNG),
        proofSha256: proofDigest,
        macos: ProcessInfo.processInfo.operatingSystemVersionString
    )
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(
        at: options.report.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try encoder.encode(report).write(to: options.report, options: .atomic)
    print(
        "Rendered Product Page Header: \(HeaderCanvas.width)x\(HeaderCanvas.height) RGB8 "
            + "(top lum \(luminance.topBandMean), bottom lum \(luminance.bottomBandMean))"
    )
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("Header render failed: \(error)\n".utf8))
    exit(1)
}
