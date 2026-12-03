import AppKit

/// Знак приложения «строки и искра»: три строки текста, последнюю из которых сменяет четырёхлучевая искра.
/// Задан в квадрате 18×18 с осью Y вниз, как в SVG. Из него же `scripts/make-icon.sh` рисует AppIcon.icns.
enum IconArt {
    static let canvas: CGFloat = 18
    static let lineWidth: CGFloat = 1.6

    /// Значок для строки меню: шаблон, который macOS сама красит под светлую и тёмную тему.
    /// Знак чуть выходит за поля 18×18 и рисуется плотнее, чтобы по размеру и весу совпадать с системными значками.
    static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: canvas, height: canvas), flipped: false) { rect in
            draw(in: rect.insetBy(dx: -1.2, dy: -1.2), color: .black, weight: 1.1)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Harno"
        return image
    }

    /// Рисует знак, вписанный в квадрат `rect` (контекст с осью Y вверх, как обычно в AppKit).
    /// `weight` утолщает строки относительно `lineWidth`.
    static func draw(in rect: NSRect, color: NSColor, weight: CGFloat = 1) {
        let scale = min(rect.width, rect.height) / canvas
        var transform = AffineTransform(translationByX: rect.minX, byY: rect.maxY)
        transform.scale(x: scale, y: -scale)

        let lines = NSBezierPath()
        for (y, end): (CGFloat, CGFloat) in [(3.5, 15.5), (8, 12), (12.5, 8.5)] {
            lines.move(to: NSPoint(x: 2.5, y: y))
            lines.line(to: NSPoint(x: end, y: y))
        }
        lines.transform(using: transform)
        lines.lineWidth = lineWidth * weight * scale
        lines.lineCapStyle = .round

        // Искра — четыре вогнутые дуги, у которых общая контрольная точка в центре.
        let center = NSPoint(x: 13.5, y: 12.5)
        let radius: CGFloat = 3.5
        let tips = [(0, -radius), (radius, 0), (0, radius), (-radius, 0)]
            .map { NSPoint(x: center.x + $0.0, y: center.y + $0.1) }
        let spark = NSBezierPath()
        spark.move(to: tips[0])
        for tip in tips.dropFirst() + [tips[0]] { spark.curve(to: tip, controlPoint: center) }
        spark.close()
        spark.transform(using: transform)

        color.set()
        lines.stroke()
        spark.fill()
    }
}
