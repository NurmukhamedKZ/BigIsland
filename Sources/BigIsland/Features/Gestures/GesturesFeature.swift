import AppKit
import SwiftUI

/// Что делать по жесту.
enum GestureAction: Codable, Equatable {
    case middleClick
    case keys(code: UInt16, flags: UInt64, label: String)
    case shell(String)
    /// Показать/спрятать окно чата у курсора (`ChatWindow`).
    case chat
}

/// Касание (tap) несколькими пальцами по кадрам тачпада. Отдельно от MultitouchSupport, чтобы selftest гонял кадры.
struct TapDetector {
    // Подобрано руками под встроенный тачпад — крутить здесь.
    /// Дольше — уже не касание, а удержание.
    static let maxDuration = 0.25
    /// Сдвиг пальца в долях тачпада; больше — это свайп (три пальца заняты системой).
    static let maxMove: Float = 0.04

    struct Finger {
        let id: Int32
        /// Палец на стекле, а не висит над ним.
        let touching: Bool
        let x, y: Float
    }

    private var start: Double?
    private var lastTouch = 0.0
    private var origin: [Int32: (x: Float, y: Float)] = [:]
    private var moved = false

    /// Кадр тачпада. Когда все пальцы убраны — сколько их было в касании; nil — касания не было.
    mutating func feed(_ fingers: [Finger], at time: Double) -> Int? {
        for finger in fingers where finger.touching {
            if start == nil { start = time }
            lastTouch = time
            if let from = origin[finger.id] {
                if abs(finger.x - from.x) > Self.maxMove || abs(finger.y - from.y) > Self.maxMove { moved = true }
            } else {
                origin[finger.id] = (finger.x, finger.y)
            }
        }
        guard fingers.isEmpty, let start else { return nil }
        defer { self = TapDetector() }
        return !moved && lastTouch - start <= Self.maxDuration ? origin.count : nil
    }
}

/// Приватный MultitouchSupport: сырые касания тачпада (публичного API для касаний вне своего окна нет).
/// На нём же работают BetterTouchTool и MiddleClick. Разрешений не требует.
private enum Multitouch {
    typealias Callback = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    typealias Register = @convention(c) (UnsafeRawPointer, Callback) -> Void

    private static let handle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(handle, name).map { unsafeBitCast($0, to: type) }
    }

    static let createList = symbol("MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>?).self)
    static let register = symbol("MTRegisterContactFrameCallback", Register.self)
    static let unregister = symbol("MTUnregisterContactFrameCallback", Register.self)
    static let start = symbol("MTDeviceStart", (@convention(c) (UnsafeRawPointer, Int32) -> Int32).self)
    static let stop = symbol("MTDeviceStop", (@convention(c) (UnsafeRawPointer) -> Void).self)

    // Раскладка структуры касания (не документирована): 96 байт, id — 16, состояние — 20, x/y в долях — 32/36.
    static let stride = 96
    /// Состояния 3 (коснулся) и 4 (держит); остальные — палец подлетает или уже убран.
    static let touching: ClosedRange<Int32> = 3...4
}

// ponytail: один распознаватель на все тачпады — два тачпада одновременно путают счёт пальцев.
nonisolated(unsafe) private var detector = TapDetector()

/// Вызывается на потоке MultitouchSupport и только пока пальцы на тачпаде.
private let frameCallback: Multitouch.Callback = { _, data, count, time, _ in
    var fingers: [TapDetector.Finger] = []
    if let data {
        for index in 0..<Int(count) {
            let offset = index * Multitouch.stride
            fingers.append(TapDetector.Finger(
                id: data.load(fromByteOffset: offset + 16, as: Int32.self),
                touching: Multitouch.touching.contains(data.load(fromByteOffset: offset + 20, as: Int32.self)),
                x: data.load(fromByteOffset: offset + 32, as: Float.self),
                y: data.load(fromByteOffset: offset + 36, as: Float.self)))
        }
    }
    if let tapped = detector.feed(fingers, at: time) {
        DispatchQueue.main.async { MainActor.assumeIsolated { GesturesFeature.shared?.fire(tapped) } }
    }
    return 0
}

/// Жесты тачпада: касание тремя, четырьмя или пятью пальцами → средняя кнопка мыши, сочетание клавиш или команда.
/// Отправка событий требует «Универсальный доступ» (его же просит «Раскладка»).
@MainActor
final class GesturesFeature: ObservableObject, IslandFeature {
    let id = "gestures"
    let title = "Жесты"
    let icon = "hand.tap"

    static let fingerCounts = [3, 4, 5]
    private static let key = "gestures.actions"
    fileprivate static weak var shared: GesturesFeature?

    @Published private(set) var actions: [Int: GestureAction] = [3: .middleClick, 4: .chat]
    @Published private(set) var hasAccess = AXIsProcessTrusted()
    /// Для какого числа пальцев ждём сочетание клавиш.
    @Published private(set) var recording: Int?
    /// Последнее распознанное касание — видно, что тачпад слышим.
    @Published private(set) var lastTap: Int?

    private var devices: CFArray?
    private var keyMonitor: Any?
    private let source = CGEventSource(stateID: .hidSystemState)

    func start() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Int: GestureAction].self, from: data) {
            actions = saved
        }
        Self.shared = self
        startDevices()
        // После сна кадры перестают приходить — подключаемся заново.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopDevices()
                self?.startDevices()
            }
        }
    }

    func stop() {
        stopDevices()
        stopRecording()
    }

    func makeView() -> AnyView { AnyView(GesturesView(feature: self)) }

    // ponytail: список тачпадов читаем при запуске и после сна; подключённый позже Magic Trackpad — после перезапуска.
    private func startDevices() {
        guard let list = Multitouch.createList?()?.takeRetainedValue() else { return }
        devices = list
        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
            Multitouch.register?(device, frameCallback)
            _ = Multitouch.start?(device, 0)
        }
    }

    private func stopDevices() {
        guard let list = devices else { return }
        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
            Multitouch.unregister?(device, frameCallback)
            Multitouch.stop?(device)
        }
        devices = nil
    }

    // MARK: - Действия

    fileprivate func fire(_ fingers: Int) {
        guard Self.fingerCounts.contains(fingers) else { return }
        lastTap = fingers
        hasAccess = AXIsProcessTrusted()
        switch actions[fingers] {
        case .middleClick:
            guard let position = CGEvent(source: nil)?.location else { return }
            for type in [CGEventType.otherMouseDown, .otherMouseUp] {
                CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: .center)?
                    .post(tap: .cghidEventTap)
            }
        case let .keys(code, flags, _):
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                event?.flags = CGEventFlags(rawValue: flags)
                event?.post(tap: .cghidEventTap)
            }
        case let .shell(command):
            guard !command.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            do { try process.run() } catch { NSLog("BigIsland: жест не запустил команду: \(error)") }
        case .chat:
            ChatWindow.shared.toggle()
        case nil:
            break
        }
    }

    func set(_ action: GestureAction?, for fingers: Int) {
        stopRecording()
        actions[fingers] = action
        if let data = try? JSONEncoder().encode(actions) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    // MARK: - Запись сочетания

    /// Следующее нажатие клавиши станет сочетанием для этого жеста. Esc — отмена.
    func record(for fingers: Int) {
        stopRecording()
        recording = fingers
        NSApp.currentEvent?.window?.makeKey() // иначе клавиатура не дойдёт до панели
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.recorded(event) }
            return nil
        }
    }

    func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = nil
    }

    private func recorded(_ event: NSEvent) {
        guard let fingers = recording else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53, flags.isEmpty { return stopRecording() }
        // Биты модификаторов у NSEvent и CGEvent совпадают.
        set(.keys(code: event.keyCode, flags: UInt64(flags.rawValue),
                  label: Self.label(code: event.keyCode, flags: flags, characters: event.charactersIgnoringModifiers)),
            for: fingers)
    }

    static func label(code: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> String {
        let special: [UInt16: String] = [36: "↩", 48: "⇥", 49: "Пробел", 51: "⌫", 53: "⎋", 117: "⌦",
                                         123: "←", 124: "→", 125: "↓", 126: "↑"]
        let modifiers: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return modifiers.filter { flags.contains($0.0) }.map(\.1).joined()
            + (special[code] ?? characters?.uppercased() ?? "#\(code)")
    }
}

// MARK: - UI

struct GesturesView: View {
    @ObservedObject var feature: GesturesFeature

    private enum Kind: String, CaseIterable {
        case none = "Нет", middle = "Средняя кнопка", keys = "Клавиши", shell = "Команда", chat = "Чат"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(feature.hasAccess ? "Касание тачпада" : "Нужен «Универсальный доступ»")
                    .font(.system(size: 14, weight: .semibold)).tracking(-0.224)
                    .foregroundStyle(feature.hasAccess ? Theme.accent : Theme.muted)
                Spacer(minLength: 0)
                if let last = feature.lastTap {
                    Text("Последнее: \(Self.name(last))")
                        .font(.system(size: 12)).tracking(-0.12)
                        .foregroundStyle(Theme.muted)
                }
            }
            ForEach(GesturesFeature.fingerCounts, id: \.self) { row($0) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear(perform: feature.stopRecording)
    }

    private func row(_ fingers: Int) -> some View {
        let current = kind(fingers)
        return HStack(spacing: 4) {
            Text(Self.name(fingers))
                .font(.system(size: 12)).tracking(-0.12)
                .foregroundStyle(Theme.text)
                .frame(width: 70, alignment: .leading)
            ForEach(Kind.allCases, id: \.self) { kind in
                Button { select(kind, for: fingers) } label: {
                    Text(kind.rawValue)
                        .font(.system(size: 12, weight: kind == current ? .semibold : .regular)).tracking(-0.12)
                        .foregroundStyle(kind == current ? Theme.accent : Theme.muted)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(kind == current ? Theme.line : .clear))
                }
                .buttonStyle(PressStyle())
            }
            detail(fingers).padding(.leading, 6)
            Spacer(minLength: 0)
        }
        .frame(height: 22)
    }

    @ViewBuilder
    private func detail(_ fingers: Int) -> some View {
        if feature.recording == fingers {
            Text("Нажми сочетание · Esc отменит")
                .font(.system(size: 12)).tracking(-0.12)
                .foregroundStyle(Theme.faint)
        } else if case let .keys(_, _, label) = feature.actions[fingers] {
            Button { feature.record(for: fingers) } label: {
                Text(label)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.line))
            }
            .buttonStyle(PressStyle())
            .help("Записать заново")
        } else if case let .shell(command) = feature.actions[fingers] {
            TextField("open -a Safari", text: Binding(get: { command }, set: { feature.set(.shell($0), for: fingers) }))
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.line))
        }
    }

    private func kind(_ fingers: Int) -> Kind {
        if feature.recording == fingers { return .keys }
        switch feature.actions[fingers] {
        case .middleClick: return .middle
        case .keys: return .keys
        case .shell: return .shell
        case .chat: return .chat
        case nil: return .none
        }
    }

    private func select(_ kind: Kind, for fingers: Int) {
        switch kind {
        case .none: feature.set(nil, for: fingers)
        case .middle: feature.set(.middleClick, for: fingers)
        case .keys: feature.record(for: fingers)
        case .shell:
            if case .shell = feature.actions[fingers] { return }
            feature.set(.shell(""), for: fingers)
        case .chat: feature.set(.chat, for: fingers)
        }
    }

    private static func name(_ fingers: Int) -> String { fingers == 5 ? "5 пальцев" : "\(fingers) пальца" }
}

// MARK: - Проверки

func gesturesSelfTest() {
    typealias Finger = TapDetector.Finger
    func tap(_ frames: [(Double, [Finger])]) -> Int? {
        var detector = TapDetector()
        return frames.compactMap { detector.feed($0.1, at: $0.0) }.last
    }
    func three(x: Float = 0.3, touching: Bool = true) -> [Finger] {
        (0..<3).map { Finger(id: Int32($0), touching: touching, x: x + Float($0) * 0.1, y: 0.5) }
    }
    // Быстрое касание: пальцы легли не одновременно, перед отрывом ещё висят над стеклом.
    precondition(tap([(0, Array(three().prefix(2))), (0.02, three()), (0.1, three(touching: false)), (0.12, [])]) == 3)
    // Свайп тремя пальцами (смена рабочего стола) — не касание.
    precondition(tap([(0, three()), (0.1, three(x: 0.4)), (0.12, [])]) == nil)
    // Удержание — не касание.
    precondition(tap([(0, three()), (0.5, three()), (0.52, [])]) == nil)
    // Палец только пролетел над тачпадом — не считается.
    precondition(tap([(0, three(touching: false)), (0.05, [])]) == nil)
    // После отрыва распознаватель чист: следующее касание считается заново.
    var detector = TapDetector()
    _ = detector.feed(three(), at: 0)
    _ = detector.feed([], at: 0.5)
    _ = detector.feed(Array(three().prefix(1)), at: 1)
    precondition(detector.feed([], at: 1.05) == 1)
}
