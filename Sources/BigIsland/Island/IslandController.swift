import AppKit
import SwiftUI

@MainActor
final class IslandModel: ObservableObject {
    @Published var isExpanded = false
    @Published var selectedFeatureID: String?
    /// Открыт список фич вместо содержимого вкладки.
    @Published var menuOpen = false
    /// Растёт, когда фича хочет вспышку бейджа в шапке (уже раскрыта другая вкладка).
    @Published var flashToken = 0

    let features: [any IslandFeature]
    let notch: CGSize
    let hasNotch: Bool

    static let expandedWidth: CGFloat = 700

    /// Размер открытого острова зависит от выбранной вкладки.
    var expandedSize: CGSize {
        CGSize(width: Self.expandedWidth, height: notch.height + (selectedFeature?.contentHeight ?? 150))
    }

    /// Под самую высокую вкладку — таким создаётся окно.
    var maxExpandedSize: CGSize {
        CGSize(width: Self.expandedWidth, height: notch.height + (features.map(\.contentHeight).max() ?? 150))
    }

    /// В свёрнутом виде чуть меньше выреза, чтобы края не выглядывали.
    var size: CGSize {
        isExpanded ? expandedSize : CGSize(width: notch.width - 8, height: notch.height - 2)
    }

    var selectedFeature: (any IslandFeature)? {
        features.first { $0.id == selectedFeatureID } ?? features.first
    }

    init(features: [any IslandFeature], notch: CGSize, hasNotch: Bool) {
        self.features = features
        self.notch = notch
        self.hasNotch = hasNotch
    }
}

/// Окно острова на одном экране: панель и наведение.
@MainActor
final class IslandController {
    let screen: NSScreen
    private let model: IslandModel
    private let panel: NSPanel
    private var trackTimer: Timer?
    private var pinTimer: Timer?
    /// Пока остров «приколот» программным показом, обычный авто-коллапс по мыши не срабатывает.
    private var pinDeadline: Date?
    /// true для мимолётных вспышек: по истечении сворачиваем даже под курсором.
    private var pinForced = false

    private static let shadowPadding: CGFloat = 30

    init(screen: NSScreen, features: [any IslandFeature]) {
        self.screen = screen
        let notch = Self.notchSize(of: screen)
        model = IslandModel(features: features, notch: notch ?? Self.fakeNotch(of: screen), hasNotch: notch != nil)

        // Окно сразу максимального размера: анимируется только форма внутри, не окно.
        let size = model.maxExpandedSize
        let frame = screen.frame
        let rect = NSRect(
            x: frame.midX - size.width / 2 - Self.shadowPadding,
            y: frame.maxY - size.height - Self.shadowPadding,
            width: size.width + Self.shadowPadding * 2,
            height: size.height + Self.shadowPadding
        )

        panel = KeyPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.contentView = FirstMouseHostingView(rootView: IslandView(model: model))
        panel.setFrame(rect, display: false)
        panel.orderFrontRegardless()
    }

    func close() {
        trackTimer?.invalidate()
        pinTimer?.invalidate()
        panel.close()
    }

    // MARK: - Программный показ (фича просит раскрыть остров на себя)

    /// Раскрыть остров на фиче; с `autoCollapseAfter` — держать открытым это время (пин),
    /// по истечении — вернуть обычное поведение (если курсор над островом, он остаётся).
    /// `forceCollapse` — сворачивать по истечении даже под курсором (мимолётные вспышки).
    func show(featureID: String, autoCollapseAfter: TimeInterval? = nil, forceCollapse: Bool = false) {
        guard model.features.contains(where: { $0.id == featureID }) else { return }
        withAnimation(IslandView.spring) {
            model.selectedFeatureID = featureID
            model.menuOpen = false
        }
        if !model.isExpanded { expand() }
        schedulePin(autoCollapseAfter, forceCollapse: forceCollapse)
    }

    /// Как `show`, но только если остров сейчас свёрнут; иначе — вспышка бейджа этой фичи в шапке.
    func showIfCollapsed(featureID: String, autoCollapseAfter: TimeInterval? = nil) {
        if model.isExpanded {
            if model.selectedFeatureID != featureID { model.flashToken += 1 }
        } else {
            show(featureID: featureID, autoCollapseAfter: autoCollapseAfter)
        }
    }

    private func schedulePin(_ seconds: TimeInterval?, forceCollapse: Bool = false) {
        pinTimer?.invalidate()
        pinTimer = nil
        pinForced = forceCollapse
        guard let seconds else { pinDeadline = nil; return }
        pinDeadline = Date().addingTimeInterval(seconds)
        let timer = Timer(fire: pinDeadline!, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { [weak self] in self?.pinExpired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pinTimer = timer
    }

    private func pinExpired() {
        pinDeadline = nil
        pinTimer = nil
        let forced = pinForced
        pinForced = false
        guard model.isExpanded, NSEvent.pressedMouseButtons == 0 else { return }
        if forced || !expandedRect.contains(NSEvent.mouseLocation) {
            collapse()
        }
        // Иначе курсор над островом: пин снят, дальше работает обычное наведение.
    }

    // MARK: - Наведение

    /// Зона, наведение на которую открывает остров (вырез + пара пикселей сверху).
    private var hotRect: NSRect {
        let f = screen.frame
        return NSRect(x: f.midX - model.notch.width / 2, y: f.maxY - model.notch.height,
                      width: model.notch.width, height: model.notch.height + 2)
    }

    private var expandedRect: NSRect {
        let f = screen.frame, s = model.expandedSize
        return NSRect(x: f.midX - s.width / 2, y: f.maxY - s.height, width: s.width, height: s.height + 2)
    }

    func mouseMoved(to point: NSPoint) {
        if !model.isExpanded, hotRect.contains(point) { expand() }
    }

    private func expand() {
        model.isExpanded = true
        panel.ignoresMouseEvents = false
        // Пока остров открыт, курсор над нашим окном — глобальный монитор его не видит, опрашиваем сами.
        trackTimer?.invalidate()
        trackTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkMouseLeft() }
        }
    }

    private func checkMouseLeft() {
        // Приколот программным показом — не сворачиваем, пока не истёк дедлайн пина.
        if let deadline = pinDeadline {
            if Date() < deadline { return }
            pinDeadline = nil
            pinForced = false
            pinTimer?.invalidate()
            pinTimer = nil
        }
        // Зажатая кнопка = идёт drag скриншота, не закрываем.
        guard NSEvent.pressedMouseButtons == 0, !expandedRect.contains(NSEvent.mouseLocation) else { return }
        collapse()
    }

    private func collapse() {
        trackTimer?.invalidate()
        trackTimer = nil
        pinTimer?.invalidate()
        pinTimer = nil
        pinDeadline = nil
        pinForced = false
        panel.ignoresMouseEvents = true
        model.isExpanded = false
        model.menuOpen = false
        // Клавиатура возвращается приложению, в котором работали до клика по острову.
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    // MARK: - Геометрия экрана

    private static func notchSize(of screen: NSScreen) -> CGSize? {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        return CGSize(width: screen.frame.width - left.width - right.width, height: screen.safeAreaInsets.top)
    }

    /// На экране без выреза — невидимая зона по центру строки меню.
    private static func fakeNotch(of screen: NSScreen) -> CGSize {
        CGSize(width: 200, height: max(screen.frame.maxY - screen.visibleFrame.maxY, 24))
    }
}

/// Без этого borderless-окно не принимает ввод с клавиатуры. Приложение при этом не активируется (nonactivatingPanel).
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    /// ⌘V раньше текстового поля: true — вставку забрали (картинка в чат).
    var onPaste: (() -> Bool)?

    /// У приложения нет меню «Правка», поэтому ⌘V/⌘C/⌘X/⌘A/⌘Z сами не доходят до текстового поля.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Коды клавиш, а не символы: на русской раскладке ⌘V даёт «м».
        if flags == .command, event.keyCode == 9, onPaste?() == true { return true }
        let action: Selector? = switch (flags, event.keyCode) {
        case (.command, 9): #selector(NSText.paste(_:))
        case (.command, 8): #selector(NSText.copy(_:))
        case (.command, 7): #selector(NSText.cut(_:))
        case (.command, 0): #selector(NSText.selectAll(_:))
        case (.command, 6): Selector(("undo:"))
        case ([.command, .shift], 6): Selector(("redo:"))
        default: nil
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Клики срабатывают сразу, даже если приложение неактивно.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
