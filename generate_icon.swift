import AppKit
import CoreGraphics
import Foundation

let size = 1024
let rect = CGRect(x: 0, y: 0, width: size, height: size)
let colorSpace = CGColorSpaceCreateDeviceRGB()

guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

// macOS icon squircle safe margin
let inset: CGFloat = 92
let iconRect = rect.insetBy(dx: inset, dy: inset)
let cornerRadius: CGFloat = 190
let squircle = CGPath(roundedRect: iconRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

// Outer subtle drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: NSColor.black.withAlphaComponent(0.45).cgColor)
ctx.setFillColor(NSColor(red: 0.04, green: 0.07, blue: 0.14, alpha: 1.0).cgColor)
ctx.addPath(squircle)
ctx.fillPath()
ctx.restoreGState()

// Clip to squircle
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()

// Deep midnight -> ocean indigo background gradient
let bgColors = [
    NSColor(red: 0.03, green: 0.06, blue: 0.14, alpha: 1.0).cgColor,
    NSColor(red: 0.07, green: 0.14, blue: 0.28, alpha: 1.0).cgColor,
    NSColor(red: 0.04, green: 0.09, blue: 0.20, alpha: 1.0).cgColor,
] as CFArray
if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: iconRect.minX, y: iconRect.maxY),
        end: CGPoint(x: iconRect.maxX, y: iconRect.minY),
        options: []
    )
}

// Subtle radial glow behind the gauge
let glowColors = [
    NSColor(red: 0.06, green: 0.72, blue: 0.85, alpha: 0.26).cgColor,
    NSColor(red: 0.06, green: 0.72, blue: 0.85, alpha: 0.0).cgColor,
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 512, y: 520),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 520),
        endRadius: 360,
        options: [.drawsBeforeStartLocation]
    )
}

// Gauge track arc
let center = CGPoint(x: 512, y: 495)
let radius: CGFloat = 250
let startAngle = CGFloat(215.0 * .pi / 180.0)
let endAngle = CGFloat(-35.0 * .pi / 180.0)

ctx.saveGState()
ctx.setLineWidth(44)
ctx.setLineCap(.round)
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.11).cgColor)
ctx.beginPath()
ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
ctx.strokePath()
ctx.restoreGState()

// Active gradient gauge arc (emerald -> cyan -> electric blue)
ctx.saveGState()
let activeEndAngle = CGFloat(28.0 * .pi / 180.0)
let arcPath = CGMutablePath()
let firstPoint = CGPoint(
    x: center.x + radius * cos(startAngle),
    y: center.y + radius * sin(startAngle)
)
arcPath.move(to: firstPoint)
arcPath.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: activeEndAngle, clockwise: true)
let strokedArc = arcPath.copy(strokingWithWidth: 44, lineCap: .round, lineJoin: .round, miterLimit: 1)
ctx.beginPath()
ctx.addPath(strokedArc)
ctx.clip()

let arcColors = [
    NSColor(red: 0.13, green: 0.90, blue: 0.56, alpha: 1.0).cgColor, // emerald
    NSColor(red: 0.10, green: 0.78, blue: 0.95, alpha: 1.0).cgColor, // cyan
    NSColor(red: 0.28, green: 0.52, blue: 1.00, alpha: 1.0).cgColor, // electric blue
] as CFArray
if let arcGradient = CGGradient(colorsSpace: colorSpace, colors: arcColors, locations: [0.0, 0.55, 1.0]) {
    ctx.drawLinearGradient(
        arcGradient,
        start: CGPoint(x: center.x - radius - 20, y: center.y - 60),
        end: CGPoint(x: center.x + radius + 20, y: center.y + 120),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}
ctx.restoreGState()

// Helper to draw crisp rounded arrows
func drawArrow(x: CGFloat, yBottom: CGFloat, yTop: CGFloat, pointsUp: Bool, color: NSColor) {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 22, color: color.withAlphaComponent(0.55).cgColor)
    ctx.setStrokeColor(color.cgColor)
    ctx.setLineWidth(40)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Shaft
    ctx.move(to: CGPoint(x: x, y: yBottom))
    ctx.addLine(to: CGPoint(x: x, y: yTop))
    ctx.strokePath()

    // Chevron head
    let tipY = pointsUp ? yTop : yBottom
    let dir: CGFloat = pointsUp ? -1 : 1
    ctx.move(to: CGPoint(x: x - 62, y: tipY + dir * 64))
    ctx.addLine(to: CGPoint(x: x, y: tipY))
    ctx.addLine(to: CGPoint(x: x + 62, y: tipY + dir * 64))
    ctx.strokePath()
    ctx.restoreGState()
}

// Download arrow (left, emerald green)
drawArrow(
    x: 428,
    yBottom: 375,
    yTop: 595,
    pointsUp: false,
    color: NSColor(red: 0.16, green: 0.92, blue: 0.58, alpha: 1.0)
)

// Upload arrow (right, electric sky blue)
drawArrow(
    x: 596,
    yBottom: 375,
    yTop: 595,
    pointsUp: true,
    color: NSColor(red: 0.30, green: 0.68, blue: 1.00, alpha: 1.0)
)

// Minimal speed bar ticks along the bottom
let tickColors = [
    NSColor(red: 0.16, green: 0.92, blue: 0.58, alpha: 0.95),
    NSColor(red: 0.14, green: 0.84, blue: 0.82, alpha: 0.90),
    NSColor(red: 0.22, green: 0.72, blue: 0.98, alpha: 0.85),
    NSColor(red: 0.34, green: 0.56, blue: 1.00, alpha: 0.80),
]
let barWidths: [CGFloat] = [56, 56, 56, 56]
let barHeights: [CGFloat] = [26, 40, 54, 68]
let totalW = barWidths.reduce(0, +) + 18 * 3
var curX = 512 - totalW / 2
for i in 0..<4 {
    let barRect = CGRect(x: curX, y: 205, width: barWidths[i], height: barHeights[i])
    let barPath = CGPath(roundedRect: barRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
    ctx.setFillColor(tickColors[i].cgColor)
    ctx.addPath(barPath)
    ctx.fillPath()
    curX += barWidths[i] + 18
}

// Subtle glossy top border inside squircle
ctx.beginPath()
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
ctx.setLineWidth(6)
ctx.addPath(squircle)
ctx.strokePath()

ctx.restoreGState()

guard let cgImage = ctx.makeImage() else {
    fatalError("Failed to make CGImage")
}

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let rep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode PNG")
}
try pngData.write(to: URL(fileURLWithPath: outputPath))
print("Generated \(outputPath)")
