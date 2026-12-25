import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Реестр вкладок. Добавить фичу — одна строка (вкладка или карточка), убрать — удалить строку.
    let features: [any IslandFeature] = [
        FocusFeature(),
        ScreenshotsFeature(),
        CardsTab(id: "tools", title: "Инструменты", icon: "wrench.and.screwdriver", .horizontal, [
            [TypeClipFeature(), MixerFeature()],
            [FormFeature()],
        ]),
        CardsTab(id: "settings", title: "Настройки", icon: "gearshape", .vertical, [
            [LayoutFeature(), AwakeFeature()],
            [GesturesFeature()],
        ]),
    ]

    private var islands: [IslandController] = []
    private var mouseMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        features.forEach { $0.start() }
        registerLoginItem()

        buildIslands()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.buildIslands() }
        }

        // Движение мыши над другими приложениями. Разрешений не требует.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated {
                let point = NSEvent.mouseLocation
                self?.islands.forEach { $0.mouseMoved(to: point) }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        features.forEach { $0.stop() }
    }

    /// Автозапуск при входе: один раз при первом запуске из /Applications (сборка из build/ не регистрируется).
    /// Выключил в «Объектах входа» — повторно не включаем.
    private func registerLoginItem() {
        let key = "loginItemRegistered"
        guard Bundle.main.bundlePath.hasPrefix("/Applications/"), !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            NSLog("BigIsland: автозапуск не включился: \(error)")
        }
    }

    /// По острову на каждый экран (с вырезом и без).
    private func buildIslands() {
        islands.forEach { $0.close() }
        islands = NSScreen.screens.map { IslandController(screen: $0, features: features) }
        // Фичам острова не видны при start(): даём Фокусу способ программно раскрывать остров.
        guard let focus = features.compactMap({ $0 as? FocusFeature }).first else { return }
        focus.showIsland = { [weak self] featureID, autoCollapse, point, forceExpand, forceCollapse in
            MainActor.assumeIsolated { self?.showIsland(featureID: featureID, autoCollapse: autoCollapse, point: point, forceExpand: forceExpand, forceCollapse: forceCollapse) }
        }
        focus.showIslandIfCollapsed = { [weak self] featureID, autoCollapse, point in
            MainActor.assumeIsolated { self?.showIsland(featureID: featureID, autoCollapse: autoCollapse, point: point, forceExpand: false, forceCollapse: false) }
        }
    }

    /// Остров нужного экрана: по точке события, иначе по положению мыши, иначе первый.
    private func island(at point: CGPoint?) -> IslandController? {
        if let point, let island = islands.first(where: { $0.screen.frame.contains(point) }) { return island }
        let mouse = NSEvent.mouseLocation
        return islands.first(where: { $0.screen.frame.contains(mouse) }) ?? islands.first
    }

    private func showIsland(featureID: String, autoCollapse: TimeInterval?, point: CGPoint?, forceExpand: Bool, forceCollapse: Bool) {
        guard let island = island(at: point) else { return }
        if forceExpand {
            island.show(featureID: featureID, autoCollapseAfter: autoCollapse, forceCollapse: forceCollapse)
        } else {
            island.showIfCollapsed(featureID: featureID, autoCollapseAfter: autoCollapse)
        }
    }
}
