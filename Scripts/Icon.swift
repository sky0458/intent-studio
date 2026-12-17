import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Static layered product icon. Native macOS delivers the Dock/window treatment;
// this transparent raster envelope also works unchanged on macOS 14–15.
let output = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
for base in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let side = base * scale
        guard let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            fatalError("Cannot allocate icon")
        }
        let unit = CGFloat(side) / 1024
        g.scaleBy(x: unit, y: unit)
        let silhouette = CGPath(roundedRect: CGRect(x: 95, y: 95, width: 834, height: 834),
                                cornerWidth: 192, cornerHeight: 192, transform: nil)
        g.addPath(silhouette)
        g.clip()
        let gradient = CGGradient(colorSpace: rgb, colorComponents: [
            0.34, 0.38, 0.82, 1, 0.18, 0.22, 0.55, 1, 0.12, 0.16, 0.40, 1
        ], locations: [0, 0.53, 1], count: 3)!
        g.drawLinearGradient(gradient, start: CGPoint(x: 175, y: 940), end: CGPoint(x: 870, y: 125), options: [])
        func plate(_ box: CGRect, radius: CGFloat, fill: CGFloat, border: CGFloat) {
            let shape = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
            g.setFillColor(red: 1, green: 1, blue: 1, alpha: fill)
            g.setStrokeColor(red: 0.92, green: 0.96, blue: 1, alpha: border)
            g.setLineWidth(13)
            g.addPath(shape)
            g.drawPath(using: .fillStroke)
        }
        // Offset material sheet behind a divided editor face.
        plate(CGRect(x: 270, y: 275, width: 505, height: 475), radius: 80, fill: 0.23, border: 0.34)
        plate(CGRect(x: 220, y: 242, width: 545, height: 440), radius: 75, fill: 0.37, border: 0.82)
        g.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.96)
        g.setLineCap(.round)
        g.setLineWidth(25)
        g.move(to: CGPoint(x: 466, y: 310)); g.addLine(to: CGPoint(x: 466, y: 614)); g.strokePath()
        func rule(_ a: CGFloat, _ b: CGFloat, _ height: CGFloat, opacity: CGFloat) {
            g.setStrokeColor(red: 1, green: 1, blue: 1, alpha: opacity)
            g.setLineWidth(31)
            g.move(to: CGPoint(x: a, y: height)); g.addLine(to: CGPoint(x: b, y: height)); g.strokePath()
        }
        rule(291, 401, 545, opacity: 0.98)
        rule(291, 379, 455, opacity: 0.67)
        rule(532, 691, 545, opacity: 0.97)
        rule(532, 652, 455, opacity: 0.67)
        rule(532, 622, 366, opacity: 0.58)
        let suffix = scale == 2 ? "@2x" : ""
        let url = output.appending(path: "icon_\(base)x\(base)\(suffix).png")
        guard let image = g.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("Cannot create icon") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write icon") }
    }
}
