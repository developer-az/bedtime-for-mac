import AppKit

func drawIcon(pixels: Int) -> Data {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)

    let tile = CGPath(roundedRect: CGRect(x: 92, y: 92, width: 840, height: 840),
                      cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.addPath(tile)
    context.clip()
    let colors = [NSColor(srgbRed: 0.09, green: 0.15, blue: 0.24, alpha: 1),
                  NSColor(srgbRed: 0.22, green: 0.34, blue: 0.47, alpha: 1)]
    let gradient = CGGradient(colorsSpace: context.colorSpace, colors: colors.map(\.cgColor) as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: CGPoint(x: 150, y: 110), end: CGPoint(x: 850, y: 910),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
    context.addPath(tile)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.17))
    context.setLineWidth(5)
    context.strokePath()

    let moon = CGMutablePath()
    moon.move(to: CGPoint(x: 540, y: 752))
    moon.addCurve(to: CGPoint(x: 700, y: 440), control1: CGPoint(x: 442, y: 581), control2: CGPoint(x: 538, y: 417))
    moon.addCurve(to: CGPoint(x: 748, y: 452), control1: CGPoint(x: 717, y: 442), control2: CGPoint(x: 733, y: 446))
    moon.addCurve(to: CGPoint(x: 512, y: 267), control1: CGPoint(x: 716, y: 341), control2: CGPoint(x: 630, y: 267))
    moon.addCurve(to: CGPoint(x: 267, y: 512), control1: CGPoint(x: 377, y: 267), control2: CGPoint(x: 267, y: 377))
    moon.addCurve(to: CGPoint(x: 540, y: 752), control1: CGPoint(x: 267, y: 659), control2: CGPoint(x: 395, y: 772))
    moon.closeSubpath()
    context.setFillColor(NSColor(srgbRed: 0.98, green: 0.95, blue: 0.87, alpha: 1).cgColor)
    context.addPath(moon)
    context.fillPath()

    let star = CGMutablePath()
    star.move(to: CGPoint(x: 688, y: 749))
    star.addQuadCurve(to: CGPoint(x: 771, y: 666), control: CGPoint(x: 697, y: 675))
    star.addQuadCurve(to: CGPoint(x: 688, y: 583), control: CGPoint(x: 697, y: 657))
    star.addQuadCurve(to: CGPoint(x: 605, y: 666), control: CGPoint(x: 679, y: 657))
    star.addQuadCurve(to: CGPoint(x: 688, y: 749), control: CGPoint(x: 679, y: 675))
    star.closeSubpath()
    context.setFillColor(NSColor(srgbRed: 0.65, green: 0.85, blue: 0.81, alpha: 1).cgColor)
    context.addPath(star)
    context.fillPath()

    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    return bitmap.representation(using: .png, properties: [:])!
}

let files = FileManager.default
let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let iconset = directory.appendingPathComponent("Bedtime.iconset")
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? files.removeItem(at: directory) }
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try drawIcon(pixels: size * scale).write(to: iconset.appendingPathComponent(name))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", "Resources/Bedtime.icns"]
try tool.run()
tool.waitUntilExit()
precondition(tool.terminationStatus == 0, "iconutil could not build Bedtime.icns")
