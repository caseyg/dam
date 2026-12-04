// Draws the app icon: the "stack" agent character (two eyes over three
// stripes) on a light ground, 1024x1024, no alpha channel (App Store
// validation refuses an icon with one). The shapes are the same ones
// App/Sources/AgentAvatar.swift draws.
//
//   swift make-app-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: make-app-icon.swift <out.png>\n".utf8))
    exit(2)
}
let out = URL(fileURLWithPath: args[1])

let size: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard
    let ctx = CGContext(
        data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
else { fatalError("no bitmap context") }

func color(_ hex: UInt32) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

ctx.setFillColor(color(0xF7F4EE))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

// The character is drawn in its own 3486-unit square, y down, at about the
// size it sits in an avatar, clear of the rounded corners.
let art: CGFloat = 3486
let zoom: CGFloat = 0.92
ctx.translateBy(x: size / 2, y: size / 2)
ctx.scaleBy(x: size / art * zoom, y: -size / art * zoom)
ctx.translateBy(x: -art / 2, y: -art / 2)

ctx.setFillColor(color(0xE89DA8))
for x: CGFloat in [1391.43, 2094.25] {
    let r: CGFloat = 249.42
    ctx.fillEllipse(in: CGRect(x: x - r, y: 696.5 - r, width: r * 2, height: r * 2))
}
ctx.setFillColor(color(0x5B76D2))
for y: CGFloat in [1125, 1837.52, 2550.04] {
    ctx.fill(CGRect(x: 935, y: y, width: 1616, height: 489.42))
}

guard
    let image = ctx.makeImage(),
    let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)
else { fatalError("could not write \(out.path)") }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out.path)") }
print("Wrote \(out.path)")
