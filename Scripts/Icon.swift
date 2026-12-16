import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let output = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let rgb = CGColorSpaceCreateDeviceRGB()
for base in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let side = base * scale
        guard let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            fatalError("Cannot allocate icon")
        }
        let unit = CGFloat(side) / 1024
        g.scaleBy(x: unit, y: unit)
        g.addPath(CGPath(roundedRect: CGRect(x: 95, y: 95, width: 834, height: 834),
                         cornerWidth: 185, cornerHeight: 185, transform: nil))
        g.clip()
        let gradient = CGGradient(colorSpace: rgb, colorComponents: [
            0.35, 0.23, 0.78, 1, 0.23, 0.36, 0.92, 1, 0.03, 0.65, 0.85, 1
        ], locations: [0, 0.52, 1], count: 3)!
        g.drawLinearGradient(gradient, start: CGPoint(x: 116, y: 910), end: CGPoint(x: 912, y: 95), options: [])
        for (index, y) in [170, 316, 462].enumerated() {
            let baseY = CGFloat(y)
            let points = [CGPoint(x: 512, y: baseY), CGPoint(x: 243, y: baseY + 147),
                          CGPoint(x: 512, y: baseY + 294), CGPoint(x: 781, y: baseY + 147)]
            g.setLineJoin(.round)
            g.setLineWidth(42)
            g.setFillColor(red: 1, green: 1, blue: 1, alpha: [0.25, 0.50, 1][index])
            g.setStrokeColor(red: 1, green: 1, blue: 1, alpha: [0.25, 0.50, 1][index])
            g.addLines(between: points)
            g.closePath()
            g.drawPath(using: .fillStroke)
        }
        let suffix = scale == 2 ? "@2x" : ""
        let url = output.appending(path: "icon_\(base)x\(base)\(suffix).png")
        guard let image = g.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("Cannot create icon") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write icon") }
    }
}
