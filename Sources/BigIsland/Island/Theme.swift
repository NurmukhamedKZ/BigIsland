import SwiftUI

/// Токены и детали мобильного Sakshy (DESIGN.md): чёрно-белый, без цветного акцента.
/// Кегли заданы числами: системные стили на macOS мельче, чем на iOS (`.body` — 13, а не 17).
enum Theme {
    /// Фон под пятнами. У выреза камеры остров остаётся чисто чёрным.
    static let bg = Color(hex: 0x0C0C0D)
    /// Карточки, пузыри, поля, круглые кнопки.
    static let surface = Color(hex: 0x161617)
    /// Границы, разделители, пустые деления шкалы.
    static let line = Color(hex: 0x2A2A2C)
    /// Выбранный сегмент, заполнение кнопки с удержанием, граница арки.
    static let press = Color(hex: 0x3A3A3D)
    /// Верх арки, в которой стоит Pass.
    static let doorTop = Color(hex: 0x222224)
    static let text = Color(hex: 0xF2F2F0)
    static let muted = Color(hex: 0x98989C)
    static let faint = Color(hex: 0x66666A)
    /// Главная кнопка, прогресс, выполненная цель.
    static let accent = text
    static let onAccent = bg

    /// Ячейки календаря; у карточек — `cardRadius`, у кнопок и полей — капсула.
    static let radius: CGFloat = 8
    static let cardRadius: CGFloat = 22
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Два мягких пятна на фоне, как на главном экране и в Check In телефона.
struct Haze: View {
    var body: some View {
        Theme.bg
            .overlay(alignment: .topLeading) { spot(0x2E2E31, size: 320, opacity: 0.8).offset(x: -110, y: -90) }
            .overlay(alignment: .bottomTrailing) { spot(0x262628, size: 280, opacity: 0.65).offset(x: 140, y: -60) }
    }

    private func spot(_ hex: UInt32, size: CGFloat, opacity: Double) -> some View {
        Circle().fill(Color(hex: hex)).frame(width: size, height: size).blur(radius: 70).opacity(opacity)
    }
}

// MARK: - Кнопки

/// Отклик на нажатие, как на телефоне: только прозрачность. Наведение — подсветка: у мыши нет касания.
private struct Pressable<Content: View>: View {
    let pressed: Bool
    var pressedOpacity = 0.6
    var hover = 0.15
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        content
            .brightness(hovered && isEnabled ? hover : 0)
            .opacity(isEnabled ? (pressed ? pressedOpacity : 1) : 0.35)
            .onHover { hovered = $0 }
    }
}

/// Главная кнопка: белая капсула 40 (на телефоне 54 — остров ниже). `wide: false` — для кнопки в строке.
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 40
    var wide = true

    func makeBody(configuration: Configuration) -> some View {
        // Белую подсветить нечем: при наведении она чуть темнеет.
        Pressable(pressed: configuration.isPressed, pressedOpacity: 0.8, hover: -0.06) {
            configuration.label
                .font(.system(size: height >= 36 ? 15 : 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 16)
                .frame(maxWidth: wide ? .infinity : nil, minHeight: height)
                .background(Theme.accent, in: Capsule())
                .contentShape(Capsule())
        }
    }
}

/// Вторая кнопка: только серый текст.
struct QuietButtonStyle: ButtonStyle {
    var height: CGFloat = 40
    var wide = true

    func makeBody(configuration: Configuration) -> some View {
        Pressable(pressed: configuration.isPressed) {
            configuration.label
                .font(.system(size: height >= 36 ? 15 : 13, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, wide ? 16 : 8)
                .frame(maxWidth: wide ? .infinity : nil, minHeight: height)
                .contentShape(Capsule())
        }
    }
}

/// Круглая кнопка: значок в кружке с заливкой и границей.
struct RoundButtonStyle: ButtonStyle {
    var size: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View {
        Pressable(pressed: configuration.isPressed) {
            configuration.label
                .font(.system(size: size >= 40 ? 17 : 13))
                .foregroundStyle(Theme.muted)
                .frame(width: size, height: size)
                .surface(Circle())
                .contentShape(Circle())
        }
    }
}

/// Капсула-выбор (тон, часы, вид жеста): выбранная обведена белым, как тон на телефоне.
/// `large` — для тона Gatekeeper (на телефоне 44/17); обычная — для плотных рядов.
struct ChipStyle: ButtonStyle {
    var selected = false
    var wide = false
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        Pressable(pressed: configuration.isPressed) {
            configuration.label
                .font(.system(size: large ? 15 : 12))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .frame(maxWidth: wide ? .infinity : nil, minHeight: large ? 32 : 24)
                .overlay(Capsule().strokeBorder(selected ? Theme.text : Theme.line))
                .contentShape(Capsule())
        }
    }
}

/// Всё остальное кликабельное: значки, строки, сегменты.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pressable(pressed: configuration.isPressed) {
            configuration.label.contentShape(Rectangle())
        }
    }
}

// MARK: - Цифры и поверхности

/// 30 рисок: сколько от целого заполнено, каждая пятая выше.
struct TickScale: View {
    /// 0…1.
    let value: Double

    var body: some View {
        let filled = Int((min(max(value, 0), 1) * 30).rounded())
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(0..<30, id: \.self) { tick in
                if tick > 0 { Spacer(minLength: 0) }
                Capsule()
                    .fill(tick < filled ? Theme.accent : Theme.line)
                    .frame(width: 2, height: tick % 5 == 0 ? 16 : 10)
            }
        }
        // Число рядом говорит то же самое.
        .accessibilityHidden(true)
    }
}

extension Text {
    /// Крупные тонкие цифры SF Mono.
    func bigDigits(_ size: CGFloat) -> Text {
        font(.system(size: size, weight: .light, design: .monospaced)).tracking(size >= 76 ? -4 : -2)
    }
}

extension View {
    /// Подпись: 13, muted.
    func caption() -> some View {
        font(.system(size: 13)).foregroundStyle(Theme.muted)
    }

    /// Заливка surface с тонкой границей.
    func surface(_ shape: some InsettableShape) -> some View {
        background(shape.fill(Theme.surface)).overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
    }

    /// Карточка по содержимому; `fill` — растянуть по высоте ряда.
    func card(padding: CGFloat = 16, fill: Bool = false) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
            .surface(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// Поле ввода: капсула, 36 в разговоре и 32 в настройках.
    func inputCapsule(height: CGFloat = 36) -> some View {
        padding(.horizontal, 16).frame(minHeight: height).surface(Capsule())
    }

    /// Сегмент переключателя (вкладки, строгость): выбранный приподнят.
    func segment(_ selected: Bool) -> some View {
        font(.system(size: 13, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Theme.text : Theme.muted)
            .background(Capsule().fill(selected ? Theme.press : .clear))
    }

    /// Капсула, в которой лежат сегменты.
    func segmented() -> some View {
        padding(3).surface(Capsule())
    }

    /// Реплика человека: тёмный пузырь с границей справа, правый нижний угол острее.
    func userBubble() -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20)
        return lineSpacing(3)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .surface(shape)
            .frame(maxWidth: 280, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Строка списка с линией снизу.
    func listRow() -> some View {
        overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }
}
