import AppKit

let width = 1024
let height = 1024
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else { exit(1) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let bounds = NSRect(x: 0, y: 0, width: 1024, height: 1024)
let background = NSBezierPath(roundedRect: bounds, xRadius: 220, yRadius: 220)
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.06, green: 0.23, blue: 0.52, alpha: 1),
    NSColor(calibratedRed: 0.10, green: 0.46, blue: 0.86, alpha: 1),
])!
gradient.draw(in: background, angle: -90)

let book = NSBezierPath(roundedRect: NSRect(x: 230, y: 250, width: 564, height: 380), xRadius: 30, yRadius: 30)
NSColor.white.setFill()
book.fill()

let spine = NSBezierPath(rect: NSRect(x: 480, y: 250, width: 24, height: 380))
NSColor(calibratedRed: 0.10, green: 0.46, blue: 0.86, alpha: 0.22).setFill()
spine.fill()

NSColor(calibratedWhite: 0.78, alpha: 1).setStroke()
for index in 0..<4 {
    let line = NSBezierPath()
    let y = 340 + CGFloat(index) * 58
    line.move(to: NSPoint(x: 540, y: y))
    line.line(to: NSPoint(x: 750, y: y))
    line.lineWidth = 12
    line.stroke()
}

let shaft = NSBezierPath()
shaft.move(to: NSPoint(x: 512, y: 930))
shaft.line(to: NSPoint(x: 512, y: 800))
shaft.lineWidth = 44
NSColor.white.setStroke()
shaft.stroke()

let head = NSBezierPath()
head.move(to: NSPoint(x: 424, y: 810))
head.line(to: NSPoint(x: 512, y: 710))
head.line(to: NSPoint(x: 600, y: 810))
head.close()
NSColor.white.setFill()
head.fill()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: "icon_1024.png"))
print("wrote icon_1024.png")