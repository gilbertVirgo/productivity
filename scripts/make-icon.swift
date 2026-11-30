// Renders the Stint app icon: the day line, three ink bars on a baseline, on signal yellow.
// Usage: swift scripts/make-icon.swift <out.png> [size] [--mac]
//   default: opaque full-bleed square (iOS masks the corners itself)
//   --mac:   macOS grid: 824/1024 rounded tile, transparent margin, drop shadow
import AppKit

let args = CommandLine.arguments
let out = args[1]
let size = args.count > 2 ? Int(args[2])! : 1024
let mac = args.contains("--mac")

let accent = CGColor(srgbRed: 0xF5 / 255, green: 0xCB / 255, blue: 0, alpha: 1)
let ink = CGColor(srgbRed: 0x1B / 255, green: 0x1A / 255, blue: 0x12 / 255, alpha: 1)
let s = CGFloat(size) / 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: mac ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.scaleBy(x: s, y: s)

// Tile: whole canvas on iOS; Apple's macOS grid (824 px tile, 185.4 px corners) on Mac.
var tile: CGFloat = 1024
if mac {
    tile = 824
    let rect = CGRect(x: 100, y: 100, width: tile, height: tile)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: CGColor(gray: 0, alpha: 0.3))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil))
    ctx.setFillColor(accent)
    ctx.fillPath()
    ctx.restoreGState()
} else {
    ctx.setFillColor(accent)
    ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
}

// Drawn on a 256-unit tile, top-left origin, so both variants match the artboard.
let k = tile / 256, inset = (1024 - tile) / 2
ctx.setFillColor(ink)
for (x, y, w, h) in [(40, 176, 176, 12), (48, 112, 44, 64), (104, 112, 28, 64), (144, 68, 18, 108)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
    ctx.fill(CGRect(x: inset + x * k, y: 1024 - inset - (y + h) * k, width: w * k, height: h * k))
}

let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest))
