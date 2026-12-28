import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Run with the selected Xcode toolchain. This command never builds or launches the app.
struct Asset: Codable {
    let id: String
    let device: String
    let width: Int
    let height: Int
    let scene: String
    let appearance: String
    let entitlementFixture: String
    let caption: String
    let subtitle: String
    let detail: String?
    let rawPath: String
    let outputPath: String
}

struct CaptionManifest: Decodable {
    let schemaVersion: Int
    let release: String
    let assets: [Asset]
}

struct Device: Codable {
    let name: String
    let simulatorUdid: String
    let runtime: String
}

struct Capture: Codable {
    let sourceCommit: String
    let rawSha256: String
    let scene: String
    let appearance: String
    let entitlementFixture: String
    let capturedAt: String
}

struct Provenance: Decodable {
    let sourceCommit: String
    let build: String
    let xcode: String
    let devices: [String: Device]
    let captures: [String: Capture]
}

struct Rectangle: Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        x = rect.origin.x
        y = rect.origin.y
        width = rect.width
        height = rect.height
    }

    func appKitRect(canvasHeight: Int) -> CGRect {
        CGRect(x: x, y: Double(canvasHeight) - y - height, width: width, height: height)
    }
}

struct Geometry: Codable {
    let sourceRect: Rectangle
    let screenshotRect: Rectangle
    let captionRect: Rectangle
    let subtitleRect: Rectangle
    let detailRect: Rectangle?
    let scale: Double
    let cropped: Bool
}

struct ComposedAsset: Encodable {
    let asset: Asset
    let capture: Capture
    let device: Device
    let rawSha256: String
    let outputSha256: String
    let geometry: Geometry
    let pngColorType: String
    let inspectionStatus: String
}

struct CompositionReport: Encodable {
    let schemaVersion = 1
    let renderer = "AppKit / CoreGraphics / sRGB / RGB8"
    let sourceCommit: String
    let build: String
    let xcode: String
    let macos: String
    let compositionToolSha256: String
    let captionManifestSha256: String
    let captureProvenanceSha256: String
    let assets: [ComposedAsset]
}

struct CompositionError: Error, CustomStringConvertible {
    let description: String
}

struct Options {
    let manifest: URL
    let root: URL
    let provenance: URL
    let report: URL

    init(arguments: [String]) throws {
        var values: [String: String] = [:]
        let allowed = ["--manifest", "--root", "--provenance", "--report"]
        var index = 1
        while index < arguments.count {
            let key = arguments[index]
            guard allowed.contains(key), values[key] == nil, index + 1 < arguments.count else {
                throw CompositionError(description: "Usage: compose.swift --manifest PATH --root PATH --provenance PATH --report PATH")
            }
            values[key] = arguments[index + 1]
            index += 2
        }
        guard let manifestPath = values["--manifest"], let rootPath = values["--root"],
              let provenancePath = values["--provenance"], let reportPath = values["--report"] else {
            throw CompositionError(description: "All four path arguments are required.")
        }
        manifest = URL(fileURLWithPath: manifestPath)
        root = URL(fileURLWithPath: rootPath).standardizedFileURL.resolvingSymlinksInPath()
        provenance = URL(fileURLWithPath: provenancePath)
        report = URL(fileURLWithPath: reportPath)
    }
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw CompositionError(description: message) }
}

func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func containedURL(_ path: String, root: URL) throws -> URL {
    try require(!path.hasPrefix("/"), "Asset paths must be relative to the artifact root.")
    let url = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
    try require(url.path.hasPrefix(root.path + "/"), "Asset path escapes artifact root: \(path)")
    return url
}

func validate(_ asset: Asset, release: String, capture: Capture, provenance: Provenance) throws {
    let sizes = ["iphone": [1320, 2868], "ipad": [2064, 2752], "watch": [422, 514]]
    try require(sizes[asset.device] == [asset.width, asset.height], "Unexpected native dimensions: \(asset.id)")
    try require(asset.rawPath == "release-assets/\(release)/raw/\(asset.id).png", "Unexpected raw path: \(asset.id)")
    try require(asset.outputPath == "release-assets/\(release)/screenshots/\(asset.id).png", "Unexpected output path: \(asset.id)")
    let free = asset.scene == "free-overview"
    let fixture = asset.device == "watch" ? "synthetic-pro-watch-layout" : (free ? "synthetic-free" : "synthetic-pro")
    try require(asset.caption == (free ? "Free plan" : "CodexBar Pro"), "Missing plan disclosure: \(asset.id)")
    try require(asset.entitlementFixture == fixture, "Wrong entitlement fixture: \(asset.id)")
    try require(capture.sourceCommit == provenance.sourceCommit, "Capture source differs: \(asset.id)")
    try require(capture.scene == asset.scene && capture.appearance == asset.appearance, "Capture scene differs: \(asset.id)")
    try require(capture.entitlementFixture == asset.entitlementFixture, "Capture entitlement differs: \(asset.id)")
    try require(!capture.capturedAt.isEmpty, "Capture timestamp is missing: \(asset.id)")
}

struct Layout {
    let inset: CGFloat
    let captionTop: CGFloat
    let captionHeight: CGFloat
    let captionSize: CGFloat
    let subtitleTop: CGFloat
    let subtitleHeight: CGFloat
    let subtitleSize: CGFloat
    let detailTop: CGFloat
    let detailHeight: CGFloat
    let detailSize: CGFloat
    let screenshotTop: CGFloat
    let bottom: CGFloat
    let matPadding: CGFloat
    let matRadius: CGFloat
    let shadowBlur: CGFloat
    let shadowOffsetY: CGFloat

    init(device: String, hasDetail: Bool) {
        switch device {
        case "watch":
            inset = 18
            captionTop = 14
            captionHeight = 26
            captionSize = 17
            subtitleTop = 46
            subtitleHeight = 36
            subtitleSize = 25
            detailTop = 0
            detailHeight = 0
            detailSize = 0
            screenshotTop = 94
            bottom = 18
            matPadding = 4
            matRadius = 10
            shadowBlur = 10
            shadowOffsetY = -4
        case "ipad":
            inset = 110
            captionTop = 58
            captionHeight = 64
            captionSize = 36
            subtitleTop = 142
            subtitleHeight = hasDetail ? 124 : 164
            subtitleSize = hasDetail ? 92 : 104
            detailTop = 274
            detailHeight = hasDetail ? 74 : 0
            detailSize = 46
            screenshotTop = hasDetail ? 386 : 424
            bottom = 66
            matPadding = 12
            matRadius = 26
            shadowBlur = 42
            shadowOffsetY = -18
        default:
            inset = 80
            captionTop = 66
            captionHeight = 62
            captionSize = 34
            subtitleTop = 152
            subtitleHeight = hasDetail ? 140 : 184
            subtitleSize = hasDetail ? 82 : 82
            detailTop = 300
            detailHeight = hasDetail ? 98 : 0
            detailSize = 42
            screenshotTop = hasDetail ? 434 : 440
            bottom = 64
            matPadding = 12
            matRadius = 28
            shadowBlur = 42
            shadowOffsetY = -18
        }
    }
}

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
}

func textAttributes(size: CGFloat, weight: NSFont.Weight, foreground: NSColor) -> [NSAttributedString.Key: Any] {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byWordWrapping
    return [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: foreground,
        .paragraphStyle: paragraph,
    ]
}

func drawText(_ text: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight, foreground: NSColor) throws {
    let attributes = textAttributes(size: size, weight: weight, foreground: foreground)
    let bounds = (text as NSString).boundingRect(
        with: NSSize(width: rect.width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes,
    )
    try require(bounds.height <= rect.height, "Caption does not fit: \(text)")
    (text as NSString).draw(
        with: CGRect(x: rect.minX, y: rect.midY - bounds.height / 2, width: rect.width, height: bounds.height),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes,
    )
}

func drawBackground(in context: CGContext, width: CGFloat, height: CGFloat, dark: Bool, colorSpace: CGColorSpace) {
    let topColor = dark ? color(11, 18, 32).cgColor : color(251, 248, 243).cgColor
    let bottomColor = dark ? color(22, 37, 58).cgColor : color(238, 229, 217).cgColor
    if let linear = CGGradient(colorsSpace: colorSpace, colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
        context.drawLinearGradient(
            linear,
            start: CGPoint(x: width / 2, y: height),
            end: CGPoint(x: width / 2, y: 0),
            options: [],
        )
    }
    let glowCenter = CGPoint(x: width * 0.5, y: height * 0.84)
    let glowRadius = max(width, height) * 0.58
    let glowStart = dark ? color(255, 166, 98, alpha: 0.14).cgColor : color(214, 118, 56, alpha: 0.10).cgColor
    let glowEnd = dark ? color(255, 166, 98, alpha: 0).cgColor : color(214, 118, 56, alpha: 0).cgColor
    if let radial = CGGradient(colorsSpace: colorSpace, colors: [glowStart, glowEnd] as CFArray, locations: [0, 1]) {
        context.drawRadialGradient(
            radial,
            startCenter: glowCenter, startRadius: 0,
            endCenter: glowCenter, endRadius: glowRadius,
            options: [],
        )
    }
}

func render(_ asset: Asset, rawData: Data) throws -> (Data, Geometry) {
    guard let source = NSBitmapImageRep(data: rawData), let sourceImage = source.cgImage else {
        throw CompositionError(description: "Cannot decode PNG: \(asset.rawPath)")
    }
    try require(source.pixelsWide == asset.width && source.pixelsHigh == asset.height, "Raw image size differs: \(asset.id)")
    try require(!source.hasAlpha, "Raw PNG must be opaque RGB: \(asset.id)")
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
        data: nil, width: asset.width, height: asset.height, bitsPerComponent: 8,
        bytesPerRow: asset.width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
    ) else {
        throw CompositionError(description: "Cannot allocate RGB canvas: \(asset.id)")
    }
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high

    let width = CGFloat(asset.width)
    let height = CGFloat(asset.height)
    let dark = asset.appearance == "dark"
    let free = asset.scene == "free-overview"
    let hasDetail = asset.detail.map { !$0.isEmpty } ?? false

    drawBackground(in: context, width: width, height: height, dark: dark, colorSpace: colorSpace)

    let foreground = dark ? color(248, 246, 242) : color(24, 28, 36)
    let detailColor = dark ? color(212, 220, 232, alpha: 0.84) : color(78, 84, 96, alpha: 0.88)
    let accent = free
        ? (dark ? color(132, 224, 192) : color(20, 114, 86))
        : (dark ? color(255, 186, 132) : color(166, 68, 22))
    let pillFill = free
        ? (dark ? color(24, 58, 50) : color(223, 244, 236))
        : (dark ? color(56, 40, 34) : color(248, 229, 212))
    let pillStroke = free
        ? (dark ? color(74, 148, 126, alpha: 0.55) : color(148, 206, 185, alpha: 0.85))
        : (dark ? color(255, 186, 132, alpha: 0.35) : color(226, 174, 136, alpha: 0.75))

    let layout = Layout(device: asset.device, hasDetail: hasDetail)
    let captionWidth = (asset.caption as NSString).size(
        withAttributes: textAttributes(size: layout.captionSize, weight: .semibold, foreground: accent),
    ).width + layout.captionHeight * 0.9
    let caption = Rectangle(CGRect(
        x: (width - captionWidth) / 2, y: layout.captionTop, width: captionWidth, height: layout.captionHeight,
    ))
    let captionRect = caption.appKitRect(canvasHeight: asset.height)
    let pillPath = NSBezierPath(roundedRect: captionRect, xRadius: captionRect.height / 2, yRadius: captionRect.height / 2)
    pillFill.setFill()
    pillPath.fill()
    pillStroke.setStroke()
    pillPath.lineWidth = asset.device == "watch" ? 1 : 2
    pillPath.stroke()
    try drawText(asset.caption, in: captionRect, size: layout.captionSize, weight: .semibold, foreground: accent)

    let subtitle = Rectangle(CGRect(
        x: layout.inset, y: layout.subtitleTop, width: width - layout.inset * 2, height: layout.subtitleHeight,
    ))
    try drawText(asset.subtitle, in: subtitle.appKitRect(canvasHeight: asset.height), size: layout.subtitleSize,
                 weight: .bold, foreground: foreground)

    var detailRect: Rectangle?
    if let detail = asset.detail, !detail.isEmpty, layout.detailHeight > 0 {
        let rect = Rectangle(CGRect(
            x: layout.inset, y: layout.detailTop, width: width - layout.inset * 2, height: layout.detailHeight,
        ))
        try drawText(detail, in: rect.appKitRect(canvasHeight: asset.height), size: layout.detailSize,
                     weight: .medium, foreground: detailColor)
        detailRect = rect
    }

    let scale = min((width - layout.inset * 2) / width, (height - layout.screenshotTop - layout.bottom) / height)
    let screenshot = Rectangle(CGRect(
        x: (width - width * scale) / 2, y: layout.screenshotTop, width: width * scale, height: height * scale,
    ))
    let screenshotRect = screenshot.appKitRect(canvasHeight: asset.height)

    // Elevated rounded backing mat sits behind the complete uncropped screenshot.
    let matRect = screenshotRect.insetBy(dx: -layout.matPadding, dy: -layout.matPadding)
    let matPath = NSBezierPath(roundedRect: matRect, xRadius: layout.matRadius, yRadius: layout.matRadius)
    context.saveGState()
    let shadowColor = dark ? color(0, 0, 0, alpha: 0.55).cgColor : color(32, 26, 20, alpha: 0.16).cgColor
    context.setShadow(offset: CGSize(width: 0, height: layout.shadowOffsetY), blur: layout.shadowBlur, color: shadowColor)
    (dark ? color(26, 34, 48) : color(255, 255, 255)).setFill()
    matPath.fill()
    context.restoreGState()

    (dark ? color(92, 108, 132, alpha: 0.55) : color(208, 198, 186, alpha: 0.9)).setStroke()
    matPath.lineWidth = asset.device == "watch" ? 1 : 2
    matPath.stroke()

    let borderRect = screenshotRect.insetBy(dx: -1.5, dy: -1.5)
    (dark ? color(68, 78, 94) : color(214, 210, 204)).setFill()
    NSBezierPath(rect: borderRect).fill()
    graphics.cgContext.interpolationQuality = .high
    graphics.cgContext.draw(sourceImage, in: screenshotRect)
    graphics.flushGraphics()

    let png = NSMutableData()
    guard let composed = context.makeImage(), let destination = CGImageDestinationCreateWithData(
        png, UTType.png.identifier as CFString, 1, nil,
    ) else {
        throw CompositionError(description: "Cannot encode sRGB PNG: \(asset.id)")
    }
    CGImageDestinationAddImage(destination, composed, nil)
    try require(CGImageDestinationFinalize(destination), "Cannot finalize PNG: \(asset.id)")
    let geometry = Geometry(
        sourceRect: Rectangle(CGRect(x: 0, y: 0, width: asset.width, height: asset.height)),
        screenshotRect: screenshot, captionRect: caption, subtitleRect: subtitle,
        detailRect: detailRect, scale: scale, cropped: false,
    )
    return (png as Data, geometry)
}

func compose() throws {
    let options = try Options(arguments: CommandLine.arguments)
    let manifestData = try Data(contentsOf: options.manifest)
    let provenanceData = try Data(contentsOf: options.provenance)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let manifest = try decoder.decode(CaptionManifest.self, from: manifestData)
    let provenance = try decoder.decode(Provenance.self, from: provenanceData)
    let supported = (manifest.schemaVersion == 1 && manifest.release == "2.0.0")
        || (manifest.schemaVersion == 2 && manifest.release == "2.2.1")
    try require(supported, "Unsupported caption manifest.")
    try require(!manifest.assets.isEmpty && Set(manifest.assets.map(\.id)).count == manifest.assets.count, "Empty or duplicate asset IDs.")
    try require(provenance.sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil, "Expected full source commit SHA.")
    try require((Int(provenance.build) ?? 0) >= 5, "Expected build 5 or newer.")
    try require(!provenance.xcode.isEmpty, "Xcode version is missing.")

    var reports: [ComposedAsset] = []
    for asset in manifest.assets {
        guard let capture = provenance.captures[asset.id], let device = provenance.devices[asset.device] else {
            throw CompositionError(description: "Capture or device provenance is missing: \(asset.id)")
        }
        try validate(asset, release: manifest.release, capture: capture, provenance: provenance)
        let rawURL = try containedURL(asset.rawPath, root: options.root)
        let outputURL = try containedURL(asset.outputPath, root: options.root)
        let raw = try Data(contentsOf: rawURL)
        try require(sha256(raw) == capture.rawSha256, "Raw capture hash differs: \(asset.id)")
        let (png, geometry) = try render(asset, rawData: raw)
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: outputURL, options: .atomic)
        reports.append(ComposedAsset(asset: asset, capture: capture, device: device, rawSha256: sha256(raw),
                                     outputSha256: sha256(png), geometry: geometry, pngColorType: "RGB8",
                                     inspectionStatus: "pending visual inspection"))
        print("Composed \(asset.id): \(asset.width)x\(asset.height), source scale \(geometry.scale)")
    }
    let toolURL = URL(fileURLWithPath: #filePath)
    let report = CompositionReport(
        sourceCommit: provenance.sourceCommit, build: provenance.build, xcode: provenance.xcode,
        macos: ProcessInfo.processInfo.operatingSystemVersionString,
        compositionToolSha256: sha256(try Data(contentsOf: toolURL)),
        captionManifestSha256: sha256(manifestData), captureProvenanceSha256: sha256(provenanceData), assets: reports,
    )
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(at: options.report.deletingLastPathComponent(), withIntermediateDirectories: true)
    try encoder.encode(report).write(to: options.report, options: .atomic)
    print("Composition report: \(options.report.path)")
}

do {
    try compose()
} catch {
    FileHandle.standardError.write(Data("Composition failed: \(error)\n".utf8))
    exit(1)
}
