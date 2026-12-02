import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let side: CGFloat = 1024

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius, transform: nil)
}
func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
}
func fill(_ context: CGContext, _ shape: CGPath, _ hex: UInt32) {
    context.addPath(shape); context.setFillColor(color(hex)); context.fillPath()
}
func stroke(_ context: CGContext, _ shape: CGPath, _ hex: UInt32, _ width: CGFloat) {
    context.addPath(shape); context.setStrokeColor(color(hex)); context.setLineWidth(width); context.strokePath()
}
func shade(_ context: CGContext, _ shape: CGPath, _ top: UInt32, _ bottom: UInt32) {
    let bounds = shape.boundingBox
    context.saveGState(); context.addPath(shape); context.clip()
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [color(top), color(bottom)] as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: CGPoint(x: bounds.midX, y: bounds.minY), end: CGPoint(x: bounds.midX, y: bounds.maxY), options: [])
    context.restoreGState()
}
func glyph(_ context: CGContext, _ x: CGFloat, _ y: CGFloat, _ points: [CGPoint]) {
    guard let first = points.first else { return }
    let path = CGMutablePath()
    path.move(to: CGPoint(x: x + first.x, y: y + first.y))
    for point in points.dropFirst() { path.addLine(to: CGPoint(x: x + point.x, y: y + point.y)) }
    context.setLineCap(.round); context.setLineJoin(.round)
    stroke(context, path, 0xB9362C, 5.2)
}
func triangle(_ context: CGContext, _ x: CGFloat, _ y: CGFloat, _ direction: CGFloat) {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: x - 4.5 * direction, y: y - 6.5))
    path.addLine(to: CGPoint(x: x + 5.5 * direction, y: y))
    path.addLine(to: CGPoint(x: x - 4.5 * direction, y: y + 6.5))
    path.closeSubpath(); fill(context, path, 0xB9362C)
}
func drawApp(_ c: CGContext) {
    let tile = rounded(66, 66, 892, 892, 200)
    fill(c, tile, 0x000000)
    stroke(c, rounded(70, 70, 884, 884, 196), 0x242424, 5)

    let shell = rounded(312, 172, 400, 671, 60)
    shade(c, rounded(310, 173, 404, 682, 62), 0xD1D7DB, 0x8D959D)
    shade(c, shell, 0xFFFFFF, 0xE6EAED)
    stroke(c, rounded(315, 175, 394, 665, 57), 0xFAFCFC, 4)
    fill(c, rounded(591, 166, 49, 10, 5), 0xEBEEF0)

    shade(c, rounded(354, 223, 316, 198, 24), 0xD1D8DA, 0xFFFFFF)
    fill(c, rounded(363, 232, 298, 180, 17), 0x161E20)
    shade(c, rounded(373, 242, 278, 160, 10), 0xC6D8CA, 0x8CA89C)
    let rule = rounded(396, 274, 232, 3, 1.5)
    fill(c, rule, 0x576F65)
    fill(c, rounded(398, 255, 49, 8, 2), 0x293F39)
    fill(c, rounded(596, 254, 29, 11, 2), 0x3F5C51)
    fill(c, rounded(600, 257, 21, 5, 1), 0xA8C4B1)
    fill(c, rounded(394, 289, 235, 29, 4), 0x435E54)
    fill(c, rounded(406, 300, 110, 7, 2), 0xD0E3D4)
    fill(c, rounded(406, 335, 83, 7, 2), 0x435E54)
    fill(c, rounded(406, 368, 100, 7, 2), 0x435E54)
    for y in [303.0, 338.0, 371.0] {
        let chevron = CGMutablePath(); chevron.move(to: CGPoint(x: 609, y: y - 5)); chevron.addLine(to: CGPoint(x: 614, y: y)); chevron.addLine(to: CGPoint(x: 609, y: y + 5))
        stroke(c, chevron, y == 303 ? 0xD0E3D4 : 0x435E54, 3)
    }
    for (index, x) in [389.0, 471.0, 553.0, 635.0].enumerated() {
        let y = 477.0
        shade(c, circle(x, y, 27), 0xCFD4DA, 0xFBFCFD)
        shade(c, circle(x, y, 23), 0xFDFDFD, 0xEDF0F3)
        switch index {
        case 0:
            triangle(c, x + 4, y, -1); triangle(c, x - 5, y, -1)
            glyph(c, x - 12, y, [CGPoint(x: 0, y: -6), CGPoint(x: 0, y: 6)])
        case 1:
            for offset in [-6.0, 0.0, 6.0] {
                glyph(c, x, y + offset, [CGPoint(x: -8, y: 0), CGPoint(x: 8, y: 0)])
            }
        case 2:
            triangle(c, x - 6, y, 1)
            for offset in [3.0, 11.0] {
                glyph(c, x + offset, y, [CGPoint(x: 0, y: -6), CGPoint(x: 0, y: 6)])
            }
        default:
            triangle(c, x + 5, y, 1); triangle(c, x - 4, y, 1)
            glyph(c, x + 12, y, [CGPoint(x: 0, y: -6), CGPoint(x: 0, y: 6)])
        }
    }
    shade(c, circle(512, 662, 139), 0xB0B9C2, 0xFFFFFF)
    shade(c, circle(512, 662, 132), 0xF7F9FA, 0xDBE0E5)
    stroke(c, circle(512, 662, 127), 0xEFF2F5, 2)
    shade(c, circle(512, 662, 51), 0xBAC3CB, 0xF9FBFC)
    shade(c, circle(512, 662, 46), 0xFEFFFF, 0xEDF1F4)
}
func drawMenu(_ c: CGContext) {
    // Strengthen the main shapes for an 18-point status item.
    fill(c, rounded(16, 16, 992, 992, 224), 0x000000)
    stroke(c, rounded(25, 25, 974, 974, 217), 0x5B5B5B, 20)
    shade(c, rounded(276, 111, 472, 802, 80), 0xFFFFFF, 0xE3E8EB)
    fill(c, rounded(340, 181, 344, 228, 30), 0x192521)
    fill(c, rounded(370, 211, 284, 168, 14), 0xB0C9B9)
    for x in [368.0, 464.0, 560.0, 656.0] { fill(c, circle(x, 484, 27), 0xB7382C) }
    fill(c, circle(512, 699, 149), 0xADB6BE)
    fill(c, circle(512, 699, 116), 0xF4F7F8)
    fill(c, circle(512, 699, 46), 0xCFD7DB)
}
func writePNG(_ url: URL, pixels: Int, draw: (CGContext) -> Void) throws {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
    // Artwork uses a top-left origin and a shared 1024-unit design grid.
    let scale = CGFloat(pixels) / side
    context.translateBy(x: 0, y: CGFloat(pixels)); context.scaleBy(x: scale, y: -scale)
    draw(context)
    guard let image = context.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}

let args = CommandLine.arguments
if args.count != 4 {
    FileHandle.standardError.write(Data("Usage: swift RenderIcon.swift ICONSET PREVIEW MENU\n".utf8)); exit(2)
}
let set = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try writePNG(set.appendingPathComponent("icon_\(size)x\(size).png"), pixels: size, draw: drawApp)
    try writePNG(set.appendingPathComponent("icon_\(size)x\(size)@2x.png"), pixels: 2 * size, draw: drawApp)
}
try writePNG(URL(fileURLWithPath: args[2]), pixels: 1024, draw: drawApp)
try writePNG(URL(fileURLWithPath: args[3]), pixels: 72, draw: drawMenu)
