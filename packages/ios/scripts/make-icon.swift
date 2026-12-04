// Draws a placeholder app icon: one letter on a solid colour, 1024x1024, no
// alpha channel (App Store validation refuses an icon with one).
//
//   swift make-icon.swift <out.png> [letter] [hex colour]
//   swift make-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png D 3B5BDB
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <out.png> [letter] [hex]\n".utf8))
    exit(2)
}
let out = URL(fileURLWithPath: args[1])
let letter = args.count > 2 ? args[2] : "D"
let hex = UInt32(args.count > 3 ? args[3] : "3B5BDB", radix: 16) ?? 0x3B5BDB

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
else { fatalError("no bitmap context") }

func channel(_ shift: UInt32) -> CGFloat { CGFloat((hex >> shift) & 0xFF) / 255 }
ctx.setFillColor(CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

let font = CTFontCreateWithName("SFProRounded-Bold" as CFString, 640, nil)
let text = NSAttributedString(
    string: letter,
    attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String):
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
    ])
let line = CTLineCreateWithAttributedString(text)
let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
ctx.textPosition = CGPoint(
    x: (CGFloat(size) - bounds.width) / 2 - bounds.minX,
    y: (CGFloat(size) - bounds.height) / 2 - bounds.minY)
CTLineDraw(line, ctx)

guard let image = ctx.makeImage(),
    let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)
else { fatalError("cannot write \(out.path)") }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("cannot write \(out.path)") }
print("wrote \(out.path)")
