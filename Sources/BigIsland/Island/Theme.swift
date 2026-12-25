import SwiftUI

/// Токены дизайна (DESIGN.md): чёрно-белый, без цветного акцента.
enum Theme {
    /// Фон окон вне острова (сам остров чёрный, чтобы сливаться с вырезом).
    static let bg = Color(hex: 0x0C0C0D)
    /// Карточки, панель вкладок, пузыри.
    static let surface = Color(hex: 0x161617)
    /// Границы, разделители, выбранное и приподнятое внутри карточки.
    static let line = Color(hex: 0x2A2A2C)
    /// Заполнение кнопки с удержанием: виден и на surface, и под белым текстом.
    static let press = Color(hex: 0x3A3A3D)
    static let text = Color(hex: 0xF2F2F0)
    static let muted = Color(hex: 0x98989C)
    static let faint = Color(hex: 0x66666A)
    /// Главная кнопка, выбранная вкладка, прогресс, выполненная цель.
    static let accent = text
    static let onAccent = bg

    /// Скругление ячеек и полей; у кнопок — капсула.
    static let radius: CGFloat = 8
    static let cardRadius: CGFloat = 18
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension View {
    /// Заливка surface с тонкой границей.
    func surface(_ shape: some InsettableShape) -> some View {
        background(shape.fill(Theme.surface)).overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
    }

    /// Карточка на всё доступное место, содержимое прижато вверх-влево.
    func card() -> some View {
        padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .surface(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// Основная — белая капсула с тёмным текстом, вторичная — капсула с границей.
struct PillButton: View {
    let title: String
    let icon: String
    let primary: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .tracking(-0.12)
                .foregroundStyle(primary ? Theme.onAccent : Theme.text)
                .padding(.horizontal, 16).padding(.vertical, 7)
                .background(Capsule().fill(primary ? Theme.accent : .clear))
                .overlay(Capsule().strokeBorder(primary ? .clear : Theme.press, lineWidth: 1))
        }
        .buttonStyle(PressStyle())
    }
}

/// Наведение — светлая подложка, нажатие — сжатие до 0.95.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration)
    }
}

private struct PressBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovered = false

    var body: some View {
        configuration.label
            .contentShape(Rectangle())
            // Подложка шире кнопки, но на раскладку не влияет.
            .background(Capsule().fill(.white.opacity(hovered ? 0.1 : 0)).padding(.horizontal, -1.5).padding(.vertical, -1))
            .brightness(hovered ? 0.12 : 0)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}
