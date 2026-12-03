// Рисует иконку приложения в набор PNG для iconutil: `icongen <папка.iconset>`.
// Запускается из scripts/make-icon.sh вместе с Sources/TextEnhancer/IconArt.swift.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

/// Квадрат со скруглением «суперэллипс», как у системных иконок macOS.
func squircle(_ rect: NSRect) -> NSBezierPath {
    let path = NSBezierPath()
    let exponent: CGFloat = 5
    let steps = 360
    for step in 0...steps {
        let angle = CGFloat(step) / CGFloat(steps) * 2 * .pi
        let cosine = cos(angle), sine = sin(angle)
        let x = pow(abs(cosine), 2 / exponent) * (cosine < 0 ? -1 : 1)
        let y = pow(abs(sine), 2 / exponent) * (sine < 0 ? -1 : 1)
        let point = NSPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
        step == 0 ? path.move(to: point) : path.line(to: point)
    }
    path.close()
    return path
}

/// Иконка по сетке Apple: на холсте 1024 тело 824×824 с отступом 100 и тенью снизу.
func drawIcon(size: CGFloat) {
    let k = size / 1024
    let body = NSRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
    let shape = squircle(body)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -10 * k)
    shadow.shadowBlurRadius = 24 * k
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.set()
    NSColor(srgbRed: 0x58 / 255, green: 0x68 / 255, blue: 0x89 / 255, alpha: 1).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Фирменный серо-синий TEHNOKRAT #66779A — в середине градиента: сверху светлее, снизу темнее.
    NSGradient(starting: NSColor(srgbRed: 0x7D / 255, green: 0x8D / 255, blue: 0xB0 / 255, alpha: 1),
               ending: NSColor(srgbRed: 0x58 / 255, green: 0x68 / 255, blue: 0x89 / 255, alpha: 1))?
        .draw(in: shape, angle: -90)

    // Знак 18×18 занимает ~62% тела; его рамка по штрихам — x 1,7…16,7, y 2,7…15,7, центр почти в 9.
    let glyph = 510 * k
    IconArt.draw(in: NSRect(x: body.midX - glyph / 2 - 0.2 * glyph / 18, y: body.midY - glyph / 2 + 0.2 * glyph / 18,
                            width: glyph, height: glyph),
                 color: .white)
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        drawIcon(size: CGFloat(pixels))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
