import AppKit

let width = 700
let height = 410
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255, alpha: 1)
}

func label(_ string: String, top: CGFloat, size: CGFloat, weight: NSFont.Weight, color fill: UInt32) {
    let text = NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(fill)
    ])
    text.draw(at: CGPoint(x: (CGFloat(width) - text.size().width) / 2,
                          y: CGFloat(height) - top - text.size().height))
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

let gradient = CGGradient(colorsSpace: space, colors: [color(0xE5F6ED).cgColor, color(0xFAFCFB).cgColor] as CFArray,
                          locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 75, y: height),
                           end: CGPoint(x: 620, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

label("Install Turnspan", top: 33, size: 29, weight: .bold, color: 0x142C25)
label("Drag Turnspan into Applications.", top: 75, size: 15, weight: .medium, color: 0x35574B)

let arrow = NSBezierPath()
arrow.lineWidth = 2.5
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
let arrowY = CGFloat(height - 202)
arrow.move(to: CGPoint(x: 300, y: arrowY))
arrow.line(to: CGPoint(x: 400, y: arrowY))
arrow.move(to: CGPoint(x: 389, y: arrowY + 10))
arrow.line(to: CGPoint(x: 400, y: arrowY))
arrow.line(to: CGPoint(x: 389, y: arrowY - 10))
color(0x23775B).setStroke()
arrow.stroke()

let footer = NSBezierPath(roundedRect: CGRect(x: 46, y: 58, width: 608, height: 58), xRadius: 13, yRadius: 13)
color(0xDDF3E9).setFill()
footer.fill()
label("Install for your account only", top: 301, size: 13, weight: .semibold, color: 0x173D30)
label("In Finder, open or create ~/Applications and drag Turnspan into it.",
      top: 325, size: 12, weight: .regular, color: 0x35574B)

NSGraphicsContext.restoreGraphicsState()

let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
try bitmap.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
