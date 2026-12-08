// tools/make_icon.swift — draws the 1024 px app icon (opaque PNG, as App Store Connect requires).
// Run: swift tools/make_icon.swift AudioRateCapture/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let n = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// Background: deep navy vertical gradient.
let bg = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.05, green: 0.08, blue: 0.16, alpha: 1),
                                                CGColor(red: 0.02, green: 0.03, blue: 0.07, alpha: 1)] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: CGFloat(n)), end: .zero, options: [])
// Waveform bars: a breath envelope (slow swell) with a warm-to-cool colour ramp.
let bars = 15, gap: CGFloat = 20, left: CGFloat = 170, right: CGFloat = 170
let w = (CGFloat(n) - left - right - gap * CGFloat(bars - 1)) / CGFloat(bars)
let mid = CGFloat(n) / 2
for i in 0..<bars {
    let u = Double(i) / Double(bars - 1)
    let env = 0.18 + 0.82 * pow(sin(.pi * u), 1.6)
    let jitter = [1.0, 0.72, 0.9, 0.62, 1.0, 0.8, 0.95, 1.0, 0.88, 0.7, 0.96, 0.66, 0.9, 0.75, 1.0][i]
    let h = CGFloat(640 * env * jitter)
    let x = left + CGFloat(i) * (w + gap)
    let r = CGRect(x: x, y: mid - h / 2, width: w, height: h)
    let c = CGColor(red: 0.20 + 0.75 * u, green: 0.78 - 0.45 * u, blue: 0.95 - 0.60 * u, alpha: 1)
    ctx.setFillColor(c)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: w / 2, cornerHeight: w / 2, transform: nil))
    ctx.fillPath()
}
let img = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
precondition(CGImageDestinationFinalize(dest))
print("wrote \(url.path)")
