// Рисует фон окна Harno.dmg: светлое поле и стрелку от значка Harno к «Программам».
// Запуск: swift scripts/dmg/background.swift scripts/dmg  → background.png и background@2x.png
// Координаты значков задаёт scripts/dmg/settings.py — меняйте их вместе.
import AppKit

let width = 600.0, height = 380.0
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func render(scale: Double) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    NSColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()

    // Стрелка между значками (центры значков — x 160 и 440, y 150 от верха).
    let slate = NSColor(red: 0x66 / 255, green: 0x77 / 255, blue: 0x9A / 255, alpha: 1)
    slate.setStroke()
    slate.setFill()
    let y = height - 150
    let shaft = NSBezierPath()
    shaft.move(to: NSPoint(x: 245, y: y))
    shaft.line(to: NSPoint(x: 345, y: y))
    shaft.lineWidth = 6
    shaft.lineCapStyle = .round
    shaft.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: 362, y: y))
    head.line(to: NSPoint(x: 340, y: y + 15))
    head.line(to: NSPoint(x: 340, y: y - 15))
    head.close()
    head.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try render(scale: 1).write(to: out.appendingPathComponent("background.png"))
try render(scale: 2).write(to: out.appendingPathComponent("background@2x.png"))
