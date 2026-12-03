import AppKit
import SwiftUI

/// Оформление приложения: как в системе, всегда светлое или всегда тёмное.
enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: return String(localized: "Как в системе")
        case .light: return String(localized: "Светлая")
        case .dark: return String(localized: "Тёмная")
        }
    }

    /// Оформление всех окон; nil — как в системе.
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

extension Color {
    /// Фирменный серо-синий TEHNOKRAT (#66779A) — цвет активных кнопок в светлой и тёмной теме вместо системного синего.
    static let brandSlate = Color(red: 0x66 / 255, green: 0x77 / 255, blue: 0x9A / 255)

    /// Тот же оттенок для мелких подписей: на тёмном фоне #66779A темнее серого текста и теряется, поэтому там он светлее.
    static let brandSlateText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0xA3 / 255, green: 0xB4 / 255, blue: 0xD6 / 255, alpha: 1)
            : NSColor(red: 0x5F / 255, green: 0x6F / 255, blue: 0x91 / 255, alpha: 1)
    })
}

/// Выбранная или главная кнопка фирменным серо-синим. Системный borderedProminent с этим оттенком macOS
/// затемняет почти до тёмно-синего, поэтому кнопку рисуем сами — одинаково в светлой и тёмной теме.
struct BrandProminentButtonStyle: ButtonStyle {
    /// Высота как у .controlSize(.large) — для ряда кнопок стилей.
    var large = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, large ? 12 : 10)
            .frame(height: large ? 28 : 21)
            .foregroundStyle(.white)
            .background(Color.brandSlate.opacity(configuration.isPressed ? 0.8 : 1),
                        in: RoundedRectangle(cornerRadius: large ? 7 : 6))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .fixedSize() // как системная кнопка: не сжимается, сжимается текст рядом
    }
}

/// Действие в заголовке поля: фирменным цветом, пока его можно нажать, и серым, когда нельзя.
struct PaneActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption)
            .foregroundStyle(isEnabled ? AnyShapeStyle(Color.brandSlateText) : AnyShapeStyle(.tertiary))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}
