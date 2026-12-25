import AppKit
import SwiftUI

/// Фокус: таймер учёбы и отдыха и автоматическая дисциплина.
/// Фаза сессии (idle/study/rest) — единственный источник правды и для ручного
/// секундомера, и для автоначисления глубокой работы, и для блокировки отвлекающих.
/// Автостарт из idle по присутствию в любом не отвлекающем приложении не начинает учёбу сам:
/// он показывает панель «Начало обучения», учёба начинается только по кнопке «Начать».
/// Учёба идёт до кнопки «Отдых», отдых 10 минут; блокировка действует всегда, кроме отдыха.
/// В список отвлекающих добавляется сразу, убирается через час; так же строгость Gatekeeper:
/// повышается сразу, понижается через час.
/// Глубокая работа начисляется только при свежем HID-вводе (≤120 с, включая мышь)
/// в фазе study и не в отвлекающем приложении. Банка перерыва больше нет:
/// вход в отвлекающее приложение вне отдыха даёт grace 30 с, потом приложение
/// прячется / вкладка Firefox закрывается, а во вкладке ждёт вопрос, зачем оно было нужно (Gatekeeper).
/// Остров после блокировки раскрывается с этим вопросом на 3 с (если навели мышь — пока не уведут).
/// Pass открывает только это приложение или сайт на выданные минуты, Hold закрывает его на 5 минут.
/// Удержание (5 с — проход 60 с, следующий не раньше чем через 60 с после конца предыдущего)
/// есть только когда сервер не отвечает.
/// Логика вынесена в методы с явными `now`/kind и возвращаемыми событиями: тесты гоняют её фейковыми часами.
@MainActor
final class FocusFeature: ObservableObject, IslandFeature {
    let id = "focus"
    let title = "Фокус"
    let icon = "shield.fill"

    /// Цель-сайт: "site:youtube.com"; приложение — его bundle id.
    nonisolated static let sitePrefix = "site:"
    static let restTarget: TimeInterval = 10 * 60
    /// Столько остров держит разговор после блокировки, если на него не навели мышь.
    static let gateShowTime: TimeInterval = 3
    /// Столько проходит между «Убрать» (или понижением строгости) и тем, как это подействует.
    static let looseningDelay: TimeInterval = 60 * 60

    // MARK: - Типы

    enum Phase: String, Codable { case idle, study, rest }

    enum Kind: Equatable {
        /// Любое не отвлекающее приложение или вкладка.
        case work
        /// distractor("ru.keepcoder.Telegram") или distractor("site:youtube.com") — вкладка Firefox
        case distractor(String)
        /// Firefox на экране, но вкладку пока не удалось опознать (нет AX, адресная строка в фокусе).
        case unknown
    }

    enum Event: Equatable {
        case hideDesktop(String)
        case closeFirefoxTab
        case expirySound
        /// Показать панель «Начало обучения» с временным пином острова.
        case showStartPanel(autoCollapse: TimeInterval)
        /// Первая блокировка визита: раскрыть остров с разговором ненадолго, клавиатуру не забирать.
        case showGate
        /// Повтор той же блокировки: остров не раскрывать, только оставить Фокус выбранным.
        case gateWaiting
    }

    struct DayStats: Codable, Equatable {
        var deep: TimeInterval = 0
        var social: TimeInterval = 0
        var blocked = 0
        var overrides = 0
        var checkIns: [CheckIn] = []

        init(deep: TimeInterval = 0, social: TimeInterval = 0, blocked: Int = 0, overrides: Int = 0) {
            self.deep = deep
            self.social = social
            self.blocked = blocked
            self.overrides = overrides
        }

        // Synthesized Decodable не применяет дефолты при отсутствующих ключах:
        // старый файл без какого-то поля иначе уронил бы весь Store.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            deep = try c.decodeIfPresent(TimeInterval.self, forKey: .deep) ?? 0
            social = try c.decodeIfPresent(TimeInterval.self, forKey: .social) ?? 0
            blocked = try c.decodeIfPresent(Int.self, forKey: .blocked) ?? 0
            overrides = try c.decodeIfPresent(Int.self, forKey: .overrides) ?? 0
            checkIns = try c.decodeIfPresent([CheckIn].self, forKey: .checkIns) ?? []
        }

        private enum CodingKeys: String, CodingKey { case deep, social, blocked, overrides, checkIns }
    }

    struct Settings: Codable, Equatable {
        var overrideHoldSec: TimeInterval = 5
        var overridePassSec: TimeInterval = 60
        var overrideCooldownSec: TimeInterval = 60
        var deepTargetSec: TimeInterval = 300 * 60
        var soundEnabled = true
        /// Один список отвлекающих: bundle id приложений и "site:<домен>".
        var distractors = ["ru.keepcoder.Telegram", "net.whatsapp.WhatsApp", "site:youtube.com",
                           "site:linkedin.com", "site:web.whatsapp.com", "site:web.telegram.org"]
        /// Отложенные удаления: цель → когда она пропадёт из списка.
        var removals: [String: Date] = [:]
        /// Как Gatekeeper разговаривает; уходит на сервер с каждой репликой.
        var userName = ""
        var goal = ""
        var tone = "gentle"
        var strictness = 3
        /// Отложенное понижение строгости.
        var lowering: Lowering?

        struct Lowering: Codable, Equatable {
            let strictness: Int
            let at: Date
        }

        var gateProfile: Gatekeeper.Profile {
            .init(name: userName, goal: goal, personality: tone, strictness: strictness)
        }

        init() {}

        // Отсутствующий ключ в старом JSON настроек = дефолт, а не тихий сброс всех настроек в try?.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            overrideHoldSec = try c.decodeIfPresent(TimeInterval.self, forKey: .overrideHoldSec) ?? overrideHoldSec
            overridePassSec = try c.decodeIfPresent(TimeInterval.self, forKey: .overridePassSec) ?? overridePassSec
            overrideCooldownSec = try c.decodeIfPresent(TimeInterval.self, forKey: .overrideCooldownSec) ?? overrideCooldownSec
            deepTargetSec = try c.decodeIfPresent(TimeInterval.self, forKey: .deepTargetSec) ?? deepTargetSec
            soundEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundEnabled) ?? soundEnabled
            removals = try c.decodeIfPresent([String: Date].self, forKey: .removals) ?? removals
            userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? userName
            goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? goal
            tone = try c.decodeIfPresent(String.self, forKey: .tone) ?? tone
            strictness = try c.decodeIfPresent(Int.self, forKey: .strictness) ?? strictness
            lowering = try c.decodeIfPresent(Lowering.self, forKey: .lowering)
            if let list = try c.decodeIfPresent([String].self, forKey: .distractors) {
                distractors = list
            } else {
                distractors = try Self.oldLists(decoder)
            }
        }

        /// Раньше приложения и сайты лежали двумя списками, сайты — по коротким ключам.
        private static func oldLists(_ decoder: Decoder) throws -> [String] {
            let c = try decoder.container(keyedBy: OldKeys.self)
            let apps = try c.decodeIfPresent([String].self, forKey: .distractorApps)
                ?? ["ru.keepcoder.Telegram", "net.whatsapp.WhatsApp"]
            let sites = try c.decodeIfPresent([String].self, forKey: .blockedSites)
                ?? ["youtube", "linkedin", "whatsappWeb", "telegramWeb"]
            let domains = ["youtube": "youtube.com", "linkedin": "linkedin.com",
                           "whatsappWeb": "web.whatsapp.com", "telegramWeb": "web.telegram.org"]
            return apps + sites.compactMap { domains[$0].map { FocusFeature.sitePrefix + $0 } }
        }

        private enum CodingKeys: String, CodingKey {
            case overrideHoldSec, overridePassSec, overrideCooldownSec, deepTargetSec, soundEnabled, distractors, removals
            case userName, goal, tone, strictness, lowering
        }
        private enum OldKeys: String, CodingKey { case distractorApps, blockedSites }
    }

    private struct Session: Codable {
        var phase: Phase = .idle
        var phaseStart = Date()
        var passes: [String: Date] = [:]
        var holds: [String: Date] = [:]
        var cooldownUntil: Date?
        var graceEndsAt: Date?
        var restEndsAt: Date?

        init(phase: Phase = .idle, phaseStart: Date = Date(),
             passes: [String: Date] = [:], holds: [String: Date] = [:], cooldownUntil: Date? = nil,
             graceEndsAt: Date? = nil, restEndsAt: Date? = nil) {
            self.phase = phase
            self.phaseStart = phaseStart
            self.passes = passes
            self.holds = holds
            self.cooldownUntil = cooldownUntil
            self.graceEndsAt = graceEndsAt
            self.restEndsAt = restEndsAt
        }

        // Старые focus.json без фазовых ключей должны читаться: отсутствующее = значения по умолчанию выше.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            phase = try c.decodeIfPresent(Phase.self, forKey: .phase) ?? .idle
            phaseStart = try c.decodeIfPresent(Date.self, forKey: .phaseStart) ?? Date()
            passes = try c.decodeIfPresent([String: Date].self, forKey: .passes) ?? [:]
            holds = try c.decodeIfPresent([String: Date].self, forKey: .holds) ?? [:]
            cooldownUntil = try c.decodeIfPresent(Date.self, forKey: .cooldownUntil)
            graceEndsAt = try c.decodeIfPresent(Date.self, forKey: .graceEndsAt)
            restEndsAt = try c.decodeIfPresent(Date.self, forKey: .restEndsAt)
        }

        private enum CodingKeys: String, CodingKey {
            case phase, phaseStart, passes, holds, cooldownUntil, graceEndsAt, restEndsAt
        }
    }

    /// Одноразовая миграция старой отдельной фичи Pomodoro (pomodoro.json) в фокусную сессию.
    private struct LegacyStore: Codable {
        var days: [String: TimeInterval]
        var session: LegacySession
    }

    private struct LegacySession: Codable {
        var phase: String
        var phaseStart: Date
    }

    private struct Store: Codable {
        var days: [String: DayStats]
        var session: Session
    }

    /// Расширение острова ставит AppDelegate после постройки островов (у фич нет ссылки на них).
    var showIsland: ((_ featureID: String, _ autoCollapse: TimeInterval?, _ point: CGPoint?) -> Void)?
    var selectInIsland: ((_ featureID: String) -> Void)?

    // MARK: - Состояние

    @Published private(set) var settings = Settings() {
        didSet { saveSettings() }
    }
    @Published private(set) var days: [String: DayStats] = [:]
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var phaseStart = Date()
    @Published private(set) var kind: Kind = .unknown
    /// Предложенный автостартом старт учёбы ждёт кнопку «Начать»; учёба ещё не идёт.
    @Published private(set) var pendingStart = false
    @Published private(set) var graceEndsAt: Date?
    @Published private(set) var restEndsAt: Date?
    /// До какого времени открыто по Pass (или удержанию) и закрыто по Hold; ключ — цель из `Kind.distractor`.
    @Published private(set) var passes: [String: Date] = [:]
    @Published private(set) var holds: [String: Date] = [:]
    /// Последний разговор с Gatekeeper и показан ли он вместо обычного экрана Фокуса.
    @Published private(set) var chat: GateChat?
    @Published private(set) var chatShown = false
    @Published var draft = ""
    var gateServer: () -> Gatekeeper.Server? = Gatekeeper.server
    @Published private(set) var cooldownUntil: Date?
    /// Непрерывная неизвестность вкладки Firefox дольше 3 с или нет AX — бейдж-предупреждение.
    @Published private(set) var firefoxWarning = false
    @Published private(set) var tickNow = Date()
    /// Секунды без ввода на последнем тике (для статуса «Пауза · нет ввода»); не @Published: вид и так перерисовывается по tickNow.
    private(set) var hidIdle: TimeInterval = 0

    private var blockedThisVisit = false
    /// Видимое пользователю время в отвлекающем приложении до блокировки.
    static let gracePeriod: TimeInterval = 30
    /// Столько без соцсетей восстанавливает запас. Сам по себе уход отсчёт не обнуляет, только ставит на паузу.
    static let graceRefill: TimeInterval = 5 * 60
    private var graceLeft = FocusFeature.gracePeriod
    private var leftAt: Date?
    private var lastTick: Date?
    private var lastBlockAt: Date?
    private var lastCountedBlockAt: Date?
    private var suspended = false
    private var ticksSinceSave = 0
    private var frontBundle = ""
    private var firefoxTimer: Timer?
    private var tickTimer: Timer?
    private var alarm: Timer?
    private var pillWindow: NSPanel?
    private var unknownSince: Date?
    private var observers: [NSObjectProtocol] = []

    private let fileURL: URL
    private let legacyPomodoroURL: URL
    private let defaults: UserDefaults
    private var canSave = true

    nonisolated private static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BigIsland/focus.json")
    }

    private static let settingsKey = "focus.settings"
    nonisolated static let firefoxBundle = "org.mozilla.firefox"

    init(fileURL: URL = FocusFeature.defaultFileURL, legacyPomodoroURL: URL? = nil,
         defaults: UserDefaults = .standard) {
        self.fileURL = fileURL
        self.legacyPomodoroURL = legacyPomodoroURL
            ?? fileURL.deletingLastPathComponent().appendingPathComponent("pomodoro.json")
        self.defaults = defaults
        loadSettings()
    }

    /// Проход был 50 с; теперь 60 с — сохранённое старое значение 50 переносим на 60 при загрузке.
    nonisolated static func normalizedSettings(_ s: Settings) -> Settings {
        var s = s
        if s.overridePassSec == 50 { s.overridePassSec = 60 }
        return s
    }

    /// Цель есть только у отдыха: учёба идёт до кнопки «Отдых».
    var target: TimeInterval? {
        phase == .rest ? Self.restTarget : nil
    }

    /// Часы сессии: в учёбе — сколько прошло, в отдыхе — сколько осталось (как в верхней плашке).
    var phaseClock: TimeInterval {
        switch phase {
        case .idle: 0
        case .study: max(0, tickNow.timeIntervalSince(phaseStart))
        case .rest: max(0, (restEndsAt ?? phaseStart.addingTimeInterval(Self.restTarget)).timeIntervalSince(tickNow))
        }
    }

    /// Доля пройденной цели текущей фазы, 0…1.
    var phaseProgress: Double {
        guard let target else { return 0 }
        return min(1, max(0, tickNow.timeIntervalSince(phaseStart) / target))
    }

    /// Имя текущего отвлекающего приложения для плашки grace («Telegram», «YouTube», …).
    var graceTitle: String {
        guard case .distractor(let id) = kind else { return "" }
        return Self.targetName(id)
    }

    nonisolated static let siteNames = ["youtube.com": "YouTube", "linkedin.com": "LinkedIn",
                                        "web.whatsapp.com": "WhatsApp Web", "web.telegram.org": "Telegram Web"]

    nonisolated static func targetName(_ target: String) -> String {
        if target.hasPrefix(sitePrefix) {
            let domain = String(target.dropFirst(sitePrefix.count))
            return siteNames[domain] ?? domain
        }
        if target == "ru.keepcoder.Telegram" { return "Telegram" }
        if target == "net.whatsapp.WhatsApp" { return "WhatsApp" }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: target)?
            .deletingPathExtension().lastPathComponent ?? target
    }

    // MARK: - IslandFeature

    func start() {
        load()
        if phase == .rest {
            graceEndsAt = nil
            if restEndsAt == nil {
                restEndsAt = phaseStart.addingTimeInterval(Self.restTarget)
            }
        } else {
            restEndsAt = nil
        }
        scheduleAlarm()
        // Зазор, пока приложение не работало, не считаем ни глубокой, ни социальной работой:
        // первый тик задаст lastTickNow, а restored-фаза pending не предлагает.
        lastTick = Date()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appChanged() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended(true) }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended(false) }
        })
        appChanged()
    }

    func stop() {
        alarm?.invalidate()
        pillWindow?.orderOut(nil)
        tickTimer?.invalidate()
        firefoxTimer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        save()
    }

    func makeView() -> AnyView { AnyView(FocusView(feature: self)) }
    func headerView() -> AnyView? { AnyView(FocusBadge(feature: self)) }

    // MARK: - Ручные действия и старт учёбы

    /// Ручной старт из UI: клик уже подтверждение, панель «Начало обучения» не показываем.
    func startStudy() { beginStudy(now: Date()) }

    func finishStudy() { enterRest(now: Date()) }

    /// Подтверждение pending-панели из UI.
    func confirmPendingStart() { confirmPendingStart(now: Date()) }

    func confirmPendingStart(now: Date) {
        guard pendingStart, !isDistractor(kind), !suspended else { return }
        beginStudy(now: now)
    }

    func beginStudy(now: Date) {
        if phase == .study, !pendingStart { return }
        phase = .study
        phaseStart = now
        pendingStart = false
        restEndsAt = nil
        scheduleAlarm()
        save()
    }

    func enterRest(now: Date) {
        guard phase == .study else { return }
        phase = .rest
        phaseStart = now
        restEndsAt = now.addingTimeInterval(Self.restTarget)
        pendingStart = false
        graceEndsAt = nil
        blockedThisVisit = false
        closeChat()
        scheduleAlarm()
        save()
    }

    /// Закончить сессию без отдыха. Уже набранное время учёбы сохраняется.
    func endSession() {
        phase = .idle
        phaseStart = Date()
        pendingStart = false
        restEndsAt = nil
        alarm?.invalidate()
        alarm = nil
        save()
    }

    /// Сигнал фазы: 50 мин учёбы или конец отдыха. Счёт учёбы идёт дальше, фаза сама не меняется.
    nonisolated static func alarm(for phase: Phase) -> (after: TimeInterval, sound: String)? {
        switch phase {
        case .study: (50 * 60, "Blow")
        case .rest: (restTarget, "Hero")
        case .idle: nil
        }
    }

    private func scheduleAlarm() {
        alarm?.invalidate()
        alarm = nil
        guard let signal = Self.alarm(for: phase) else { return }
        let fire = phaseStart.addingTimeInterval(signal.after)
        if fire > Date() {
            let timer = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.settings.soundEnabled == true { NSSound(named: signal.sound)?.play() }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            alarm = timer
        }
    }

    // MARK: - Чистые хелперы

    nonisolated static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    nonisolated static func dayKey(_ date: Date) -> String {
        dayKey(date, calendar: .current)
    }

    /// Режет интервал по полуночам: учёба 23:30–00:30 даст по 30 минут двум дням.
    nonisolated static func split(from: Date, to: Date, calendar: Calendar) -> [(key: String, seconds: TimeInterval)] {
        var result: [(key: String, seconds: TimeInterval)] = []
        var start = from
        while start < to {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))!
            let end = min(to, nextDay)
            result.append((dayKey(start, calendar: calendar), end.timeIntervalSince(start)))
            start = end
        }
        return result
    }

    /// Адрес в любом виде («https://www.reddit.com/r/x») → домен; nil — это не адрес.
    nonisolated static func siteDomain(_ input: String) -> String? {
        var host = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = host.range(of: "://") { host = String(host[r.upperBound...]) }
        host = String(host.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" })
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if host == "youtu.be" { return "youtube.com" }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, !labels.contains(""), !host.contains(" ") else { return nil }
        return host
    }

    /// Какой домен из списка открыт по этому адресу (сам или поддомен), nil — не из списка.
    nonisolated static func blockedSite(forURL url: String, domains: [String]) -> String? {
        guard let host = siteDomain(url) else { return nil }
        return domains.first { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Классификация приложения (Firefox решает отдельный опрос вкладки).
    func classify(bundleID: String) -> Kind {
        if settings.distractors.contains(bundleID) { return .distractor(bundleID) }
        // Firefox уточняет опрос вкладки; экран блокировки — не работа.
        if bundleID == Self.firefoxBundle || bundleID == "com.apple.loginwindow" { return .unknown }
        return .work
    }

    /// Что сейчас в Firefox; url == nil — вкладку не опознать. Сайт из списка важнее самого Firefox в списке.
    func firefoxKind(url: String?) -> Kind {
        let other: Kind = settings.distractors.contains(Self.firefoxBundle)
            ? .distractor(Self.firefoxBundle) : (url == nil ? .unknown : .work)
        guard let url else { return other }
        let domains = settings.distractors.filter { $0.hasPrefix(Self.sitePrefix) }
            .map { String($0.dropFirst(Self.sitePrefix.count)) }
        return Self.blockedSite(forURL: url, domains: domains)
            .map { .distractor(Self.sitePrefix + $0) } ?? other
    }

    /// Серия дней с глубокой работой ≥ цели. Сегодня ещё не ломает серию до полуночи.
    nonisolated static func streak(deepByDay: [String: TimeInterval], target: TimeInterval,
                                   now: Date, calendar: Calendar = .current) -> Int {
        var day = calendar.startOfDay(for: now)
        if (deepByDay[dayKey(day, calendar: calendar)] ?? 0) < target {
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        var count = 0
        while (deepByDay[dayKey(day, calendar: calendar)] ?? 0) >= target {
            count += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return count
    }

    // MARK: - Чистая логика (тестируется фейковыми часами)

    /// Смена рода переднего приложения: старт grace, отмена pending, сброс визита.
    func setKind(_ newKind: Kind, now: Date) -> [Event] {
        let wasDistractor = isDistractor(kind)
        let isNowDistractor = isDistractor(newKind)
        // Другое отвлекающее — новый визит: блокировка соседа на него не переносится.
        if wasDistractor, isNowDistractor, newKind != kind { blockedThisVisit = false }
        kind = newKind

        // Неопознанная вкладка предложение не снимает: иначе остров раскрывался бы заново после каждого ⌘L.
        if pendingStart, isNowDistractor { pendingStart = false }

        if isNowDistractor {
            if !wasDistractor, let leftAt, now.timeIntervalSince(leftAt) >= Self.graceRefill {
                graceLeft = Self.gracePeriod
            }
            // В отдыхе соцсети свободны: grace не запускаем, он стартует свежим
            // в первом тике после перехода rest → idle, если пользователь всё ещё там.
            if case .distractor(let target) = newKind, isOpen(target, now: now) || isHeld(target, now: now) {
                pauseGrace(now: now)
            } else if graceEndsAt == nil, !blockedThisVisit, phase != .rest {
                graceEndsAt = now.addingTimeInterval(graceLeft)
            }
        } else if wasDistractor {
            pauseGrace(now: now)
            leftAt = now
            blockedThisVisit = false
        }
        return []
    }

    /// Тик 1 с: переходы фаз по времени, pending-гейт, начисление/блокировка по интервалу с прошлого тика.
    func tickLogic(now: Date, idleSeconds: TimeInterval, suspended: Bool) -> [Event] {
        tickNow = now
        hidIdle = idleSeconds
        var events: [Event] = []
        var changed = applyDue(now: now)

        // Отдых по истечении цели уходит в idle, никогда напрямую в учёбу.
        // Проверка до dt-guard: отдых, истекший во сне, на первом тике после пробуждения станет idle.
        if phase == .rest {
            if graceEndsAt != nil { graceEndsAt = nil; changed = true }
            graceLeft = Self.gracePeriod
            if blockedThisVisit { blockedThisVisit = false; changed = true }
            if chat != nil { closeChat() }
            if restEndsAt == nil { restEndsAt = phaseStart.addingTimeInterval(Self.restTarget); changed = true }
            if let ends = restEndsAt, now >= ends {
                phase = .idle
                phaseStart = now
                restEndsAt = nil
                changed = true
            }
        } else if restEndsAt != nil {
            restEndsAt = nil
            changed = true
        }

        // Единый гейт автостарта: idle + не отвлекающее приложение + недавний ввод -> pending до кнопки «Начать».
        if pendingStart {
            if suspended || isDistractor(kind) || idleSeconds > 120 {
                pendingStart = false
                changed = true
            }
        } else if phase == .idle, kind == .work, idleSeconds <= 120, !suspended {
            pendingStart = true
            changed = true
            events.append(.showStartPanel(autoCollapse: 1))
        }

        guard let last = lastTick else {
            lastTick = now
            if changed { save() }
            return events
        }
        let dt = now.timeIntervalSince(last)
        lastTick = now
        // Провал (сон/гибернация приложения): зазор не считаем ни во что.
        guard !suspended, dt >= 0, dt <= 5 else {
            if changed { save() }
            return events
        }

        // Вышедшие сроки убираются, разговор о них закончен. Пока человек в приложении,
        // Pass убирает ветка ниже: ей нужен сигнал и свежие 30 с.
        if let chat, (chat.state == .passed && !isOpen(chat.target, now: now))
            || (chat.state == .held && !isHeld(chat.target, now: now)) {
            closeChat()
        }
        for (target, until) in passes where now >= until && kind != .distractor(target) {
            passes[target] = nil
            changed = true
        }
        for (target, until) in holds where now >= until {
            holds[target] = nil
            changed = true
        }

        // Глубокая работа начисляется только в учёбе при недавнем вводе, для любого приложения,
        // кроме отвлекающего. В отдыхе и pending всё на паузе.
        let accruing = phase == .study && !isDistractor(kind) && idleSeconds <= 120
        if accruing {
            for part in Self.split(from: last, to: now, calendar: .current) {
                days[part.key, default: DayStats()].deep += part.seconds
            }
        } else if case .distractor(let target) = kind, phase != .rest {
            for part in Self.split(from: last, to: now, calendar: .current) {
                days[part.key, default: DayStats()].social += part.seconds
            }
            if isOpen(target, now: now) {
                pauseGrace(now: now)
            } else if passes[target] != nil {
                passes[target] = nil
                graceEndsAt = now.addingTimeInterval(Self.gracePeriod)
                changed = true
                events.append(.expirySound)
            } else if isHeld(target, now: now) {
                graceEndsAt = nil
                events += blockEvents(now: now, count: !blockedThisVisit)
                blockedThisVisit = true
            } else if let grace = graceEndsAt {
                if now >= grace {
                    events += blockEvents(now: now, count: !blockedThisVisit)
                    blockedThisVisit = true
                    graceEndsAt = nil
                    graceLeft = 0
                    changed = true
                }
            } else if blockedThisVisit {
                // Блокировка уже была, приложение всё ещё на экране: повторяем без пересчёта.
                events += blockEvents(now: now, count: false)
            } else {
                graceEndsAt = now.addingTimeInterval(graceLeft)
                changed = true
            }
        }

        ticksSinceSave += 1
        if !events.isEmpty || changed || ticksSinceSave >= 30 {
            ticksSinceSave = 0
            save()
        }
        return events
    }

    /// Проход удержанием, когда сервер не ответил: только то, о чём спрашивали.
    /// Кулдаун идёт от конца прохода, чтобы цепочка проходов не была непрерывной.
    func grantFallbackPass(now: Date) -> Bool {
        guard let chat, chat.state == .failed, canOverride(now: now) else { return false }
        let until = now.addingTimeInterval(settings.overridePassSec)
        cooldownUntil = until.addingTimeInterval(settings.overrideCooldownSec)
        days[Self.dayKey(now), default: DayStats()].overrides += 1
        passes[chat.target] = until
        self.chat?.state = .passed
        save()
        return true
    }

    func canOverride(now: Date) -> Bool {
        (cooldownUntil ?? .distantPast) <= now
    }

    func isOpen(_ target: String, now: Date) -> Bool {
        passes[target].map { now < $0 } ?? false
    }

    func isHeld(_ target: String, now: Date) -> Bool {
        holds[target].map { now < $0 } ?? false
    }

    // MARK: - Gatekeeper

    /// Разговор после блокировки: про то же приложение продолжается, про другое начинается заново.
    /// Молчавший сервер при новом визите спрашивается снова: удержание только пока он не отвечает.
    private func openChat(_ target: String, newVisit: Bool, now: Date) {
        if chat?.target != target || (newVisit && chat?.state == .failed) {
            var fresh = GateChat(target: target, name: Self.targetName(target))
            if isHeld(target, now: now) { fresh.state = .held }
            chat = fresh
            draft = ""
        }
        chatShown = true
    }

    /// Разговор по своей инициативе, без блокировки. В отдыхе всё и так открыто.
    func ask(about target: String, now: Date) {
        guard phase != .rest else { return }
        openChat(target, newVisit: true, now: now)
        if isOpen(target, now: now) { chat?.state = .passed }
        if isHeld(target, now: now) { chat?.state = .held }
    }

    /// Крестик в разговоре: он продолжится при следующей блокировке.
    func dismissChat() { chatShown = false }

    private func closeChat() {
        chat = nil
        chatShown = false
        draft = ""
    }

    /// Реплика человека → запрос к серверу; nil — отправлять нечего или некуда.
    func submit(_ text: String, now: Date) -> URLRequest? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chat?.state == .talking, !text.isEmpty else { return nil }
        chat?.messages.append(.init(role: "user", content: text))
        draft = ""
        return request(now: now)
    }

    /// Повторить после молчания сервера.
    func retry(now: Date) -> URLRequest? {
        guard chat?.state == .failed else { return nil }
        return request(now: now)
    }

    private func request(now: Date) -> URLRequest? {
        guard let chat else { return nil }
        guard let server = gateServer() else {
            self.chat?.state = .failed
            return nil
        }
        self.chat?.state = .sending
        return Gatekeeper.request(server, chat, profile: settings.gateProfile,
                                  today: days[Self.dayKey(now)]?.checkIns ?? [], now: now)
    }

    /// Ответ сервера про `sent.target`. Выданное действует, даже если спрашивают уже про другое
    /// (иначе переключение снимало бы Hold); в отдыхе соцсети и так свободны.
    func receive(_ data: Data?, status: Int?, for sent: GateChat, now: Date) {
        guard phase != .rest else { return }
        // По id, а не по приложению: ответ на прошлый разговор не должен лечь в новый про то же самое.
        let shown = chat?.id == sent.id
        let verdict = Gatekeeper.verdict(data, status: status)
        let until = now.addingTimeInterval(TimeInterval((verdict?.minutes ?? 0) * 60))
        var state = GateChat.State.talking
        switch verdict?.decision {
        case "pass": passes[sent.target] = until; state = .passed
        case "hold": holds[sent.target] = until; state = .held
        case nil: state = .failed
        default: break
        }
        if let verdict, verdict.decision != "none" {
            days[Self.dayKey(now), default: DayStats()].checkIns.append(
                CheckIn(at: now, decision: verdict.decision, minutes: verdict.minutes))
            save()
        }
        guard shown else { return }
        if let verdict { chat?.messages.append(.init(role: "assistant", content: verdict.reply)) }
        chat?.state = state
    }

    /// Отправить набранное из поля.
    func send() {
        if let request = submit(draft, now: Date()) { perform(request) }
    }

    func retrySend() {
        if let request = retry(now: Date()) { perform(request) }
    }

    private func perform(_ request: URLRequest) {
        guard let sent = chat else { return }
        Task {
            let result = try? await URLSession.shared.data(for: request)
            let status = (result?.1 as? HTTPURLResponse)?.statusCode
            receive(result?.0, status: status, for: sent, now: Date())
        }
    }

    // MARK: - Внутренняя логика

    private func isDistractor(_ kind: Kind) -> Bool {
        if case .distractor = kind { return true }
        return false
    }

    /// Запас останавливается там, где был: переход в открытое приложение его не восстанавливает.
    private func pauseGrace(now: Date) {
        guard let ends = graceEndsAt else { return }
        graceLeft = max(0, ends.timeIntervalSince(now))
        graceEndsAt = nil
    }

    /// События блокировки текущего отвлекающего приложения. `count` — засчитывать ли попытку в статистику.
    private func blockEvents(now: Date, count: Bool) -> [Event] {
        guard case .distractor(let id) = kind else { return [] }
        if let lastBlockAt, now.timeIntervalSince(lastBlockAt) < 1 { return [] }
        lastBlockAt = now
        if count, lastCountedBlockAt.map({ now.timeIntervalSince($0) >= 2 }) ?? true {
            lastCountedBlockAt = now
            days[Self.dayKey(now), default: DayStats()].blocked += 1
        }
        openChat(id, newVisit: count, now: now)
        return [id.hasPrefix(Self.sitePrefix) ? .closeFirefoxTab : .hideDesktop(id), count ? .showGate : .gateWaiting]
    }

    private func setSuspended(_ value: Bool) {
        suspended = value
        if value {
            if pendingStart {
                pendingStart = false
                save()
            }
        } else {
            lastTick = Date()
            appChanged()
        }
    }

    // MARK: - Живые триггеры (таймеры, события системы)

    private func tick() {
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        let list = settings.distractors
        let events = tickLogic(now: Date(), idleSeconds: idle, suspended: suspended)
        apply(events)
        if settings.distractors != list { appChanged() }
        updatePillWindow()
    }

    /// Верхняя плашка: отдых с обратным отсчётом в фазе rest, либо grace
    /// «имя · время» при открытом отвлекающем приложении вне отдыха. Клик-сквозная.
    private func updatePillWindow() {
        let now = Date()
        let restActive = phase == .rest && restEndsAt.map({ $0 > now }) ?? false
        let graceActive = phase != .rest && graceEndsAt.map({ $0 > now }) ?? false
        guard restActive || graceActive else {
            pillWindow?.orderOut(nil)
            return
        }
        if pillWindow == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 220, height: 40),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            panel.ignoresMouseEvents = true // клики сквозь таймер — он только показывает время
            panel.contentView = NSHostingView(rootView: TopPillView(feature: self))
            pillWindow = panel
        }
        guard let panel = pillWindow, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 10, y: frame.maxY - size.height - 6))
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func appChanged() {
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        frontBundle = bundle
        if bundle == Self.firefoxBundle {
            startFirefoxPolling() // род задаёт опрос вкладки
        } else {
            firefoxTimer?.invalidate()
            firefoxTimer = nil
            unknownSince = nil
            firefoxWarning = false
            apply(setKind(classify(bundleID: bundle), now: Date()))
        }
    }

    private func startFirefoxPolling() {
        firefoxTimer?.invalidate()
        pollFirefox()
        firefoxTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollFirefox() }
        }
    }

    private func pollFirefox() {
        guard frontBundle == Self.firefoxBundle else { return }
        let url = Self.firefoxTabURL()
        if url == nil {
            // Вкладку опознать не удалось (нет доступа, адресная строка в фокусе, дерево ещё не построено).
            if unknownSince == nil { unknownSince = Date() }
            firefoxWarning = !AXIsProcessTrusted()
                || (unknownSince.map { Date().timeIntervalSince($0) > 3 } ?? false)
        } else {
            unknownSince = nil
            firefoxWarning = false
        }
        let seen = firefoxKind(url: url)
        if kind != seen { apply(setKind(seen, now: Date())) }
    }

    // MARK: - Применение событий

    private func apply(_ events: [Event]) {
        for event in events {
            switch event {
            case .hideDesktop(let bundle):
                NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.hide()
            case .closeFirefoxTab:
                Self.postCloseTab()
            case .expirySound:
                if settings.soundEnabled { NSSound(named: "Hero")?.play() }
            case .showStartPanel(let autoCollapse):
                showIsland?(id, autoCollapse, Self.mousePoint())
            case .showGate:
                selectInIsland?(id) // на остальных экранах наведение тоже откроет разговор
                showIsland?(id, Self.gateShowTime, Self.mousePoint())
            case .gateWaiting:
                selectInIsland?(id)
            }
        }
    }

    private nonisolated static func mousePoint() -> CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: p.y)
    }

    /// ⌘W текущему окну Firefox. Наша синтетика не сбрасывает HID-таймер простоя.
    nonisolated static func postCloseTab() {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 13, keyDown: down) else { continue } // 13 = W
            event.flags = [.maskCommand]
            event.post(tap: .cgSessionEventTap)
        }
    }

    /// Удержание в настройках: единственный выход из приложения (кнопка питания убрана из шапки).
    func quitApp() {
        save()
        NSApp.terminate(nil)
    }

    // MARK: - Firefox: мелкий опрос адресной строки (без обхода дерева страницы)

    /// URL выбранной вкладки Firefox из AXComboBox адресной строки (nil — не удалось/адрес редактируется).
    nonisolated static func firefoxTabURL() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: firefoxBundle).first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let focused: AXUIElement? = attribute(root, kAXFocusedWindowAttribute)
        let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
        guard let window = focused ?? windows.first else { return nil }
        // Быстрый путь: ранее найденный комбобокс того же окна — только чтение значения.
        if let cachedWindow, let cachedCombo, CFEqual(cachedWindow, window) {
            let isFocused: Bool = attribute(cachedCombo, kAXFocusedAttribute) ?? false
            if isFocused { return nil }
            if let value: String = attribute(cachedCombo, kAXValueAttribute) {
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                return trimmed.contains(".") && !trimmed.isEmpty ? trimmed : nil
            }
            // Элемент умер (окно перестроено) — переищем ниже.
        }
        guard let combo = addressBarCombo(in: window) else { return nil }
        cachedCombo = combo
        cachedWindow = window
        let isFocused: Bool = attribute(combo, kAXFocusedAttribute) ?? false
        if isFocused { return nil }
        let value: String = attribute(combo, kAXValueAttribute) ?? ""
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("."), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Неглубокий поиск AXComboBox адресной строки: тулбары окна (глубина ≤3), внутри — комбобоксы (глубина ≤3).
    /// Кандидат — первый комбобокс со значением, похожим на URL (есть точка, нет пробелов).
    nonisolated static func addressBarCombo(in window: AXUIElement) -> AXUIElement? {
        func collect(_ element: AXUIElement, role: String, depth: Int, into: inout [AXUIElement]) {
            if depth < 0 { return }
            let roleOf: String = attribute(element, kAXRoleAttribute) ?? ""
            if roleOf == role { into.append(element) }
            let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
            for child in children { collect(child, role: role, depth: depth - 1, into: &into) }
        }
        var toolbars: [AXUIElement] = []
        collect(window, role: "AXToolbar", depth: 3, into: &toolbars)
        for toolbar in toolbars {
            var combos: [AXUIElement] = []
            collect(toolbar, role: "AXComboBox", depth: 3, into: &combos)
            for combo in combos {
                let value: String = attribute(combo, kAXValueAttribute) ?? ""
                if value.contains("."), !value.contains(" ") { return combo }
            }
        }
        return nil
    }

    /// Кэш найденного комбобокса: опросы только читают значение; перепоиск — при смене окна или мёртвом элементе.
    nonisolated(unsafe) private static var cachedCombo: AXUIElement?
    nonisolated(unsafe) private static var cachedWindow: AXUIElement?

    nonisolated static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    // MARK: - Настройки в UI

    /// Добавление действует сразу и отменяет отложенное удаление.
    func addDistractor(_ target: String) {
        settings.removals[target] = nil
        if !settings.distractors.contains(target) { settings.distractors.append(target) }
        if tickTimer != nil { appChanged() }
    }

    /// false — это не адрес сайта.
    func addSite(_ input: String) -> Bool {
        guard let domain = Self.siteDomain(input) else { return false }
        addDistractor(Self.sitePrefix + domain)
        return true
    }

    /// Убрать можно только с задержкой: до срока цель блокируется как раньше.
    func removeDistractor(_ target: String, now: Date) {
        guard settings.distractors.contains(target), settings.removals[target] == nil else { return }
        settings.removals[target] = now.addingTimeInterval(Self.looseningDelay)
    }

    /// Отложенные изменения, чей час прошёл.
    private func applyDue(now: Date) -> Bool {
        let due = Set(settings.removals.filter { $0.value <= now }.keys)
        let lower = settings.lowering.flatMap { $0.at <= now ? $0 : nil }
        guard !due.isEmpty || lower != nil else { return false }
        var new = settings
        new.distractors.removeAll { due.contains($0) }
        due.forEach { new.removals[$0] = nil }
        if let lower {
            new.strictness = lower.strictness
            new.lowering = nil
        }
        settings = new
        if case .distractor(let target) = kind, due.contains(target) { _ = setKind(.work, now: now) }
        if let chat, due.contains(chat.target) { closeChat() }
        return true
    }

    func setUserName(_ value: String) { settings.userName = value }
    func setGoal(_ value: String) { settings.goal = value }
    func setTone(_ value: String) { settings.tone = value }

    /// Строже — сразу (и отменяет отложенное понижение), мягче — через час.
    func setStrictness(_ value: Int, now: Date) {
        if value >= settings.strictness {
            settings.strictness = value
            settings.lowering = nil
        } else if settings.lowering?.strictness != value {
            settings.lowering = .init(strictness: value, at: now.addingTimeInterval(Self.looseningDelay))
        }
    }

    func setSoundEnabled(_ value: Bool) { settings.soundEnabled = value }
    func setDeepTarget(minutes: TimeInterval) {
        settings.deepTargetSec = max(1, minutes) * 60
    }

    var todayKey: String { Self.dayKey(tickNow) }
    var today: DayStats { days[todayKey] ?? DayStats() }
    var streakDays: Int {
        Self.streak(deepByDay: days.mapValues(\.deep), target: settings.deepTargetSec, now: tickNow)
    }

    // MARK: - Персистентность

    private func loadSettings() {
        if let data = defaults.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = Self.normalizedSettings(s)
        }
    }

    func load() {
        loadSettings()
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let store = try JSONDecoder().decode(Store.self, from: Data(contentsOf: fileURL))
                days = store.days
                phase = store.session.phase
                phaseStart = store.session.phaseStart
                passes = store.session.passes
                holds = store.session.holds
                cooldownUntil = store.session.cooldownUntil
                // graceEndsAt с диска не восстанавливаем: если спереди всё ещё distractor,
                // setKind в start() запустит честный свежий grace, иначе старый пустой grace
                // показывал бы плашку без имени и мог мгновенно заблокировать при следующем входе.
                restEndsAt = store.session.restEndsAt
            } catch {
                canSave = false
                let backup = fileURL.deletingPathExtension()
                    .appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.copyItem(at: fileURL, to: backup)
                NSLog("BigIsland: не прочитал \(fileURL.path): \(error). Копия: \(backup.path)")
            }
        }
        migrateLegacyPomodoroIfNeeded()
    }

    /// Одноразовая миграция из pomodoro.json: дни — max по каждому дню (только если дни ещё не мигрировали
    /// старой логикой, чтобы не откатывать ручные правки), сессия — фаза и старт.
    func migrateLegacyPomodoroIfNeeded() {
        let daysKey = "focus.migratedPomodoro"
        let sessionKey = "focus.migratedPomodoroSession"
        let daysDone = UserDefaults.standard.bool(forKey: daysKey)
        let sessionDone = UserDefaults.standard.bool(forKey: sessionKey)
        guard !daysDone || !sessionDone else { return }
        guard let data = try? Data(contentsOf: legacyPomodoroURL),
              let legacy = try? JSONDecoder().decode(LegacyStore.self, from: data) else {
            // Старого файла нет или он битый: миграцию больше не пытаемся, focus.json уже источник правды.
            UserDefaults.standard.set(true, forKey: daysKey)
            UserDefaults.standard.set(true, forKey: sessionKey)
            return
        }
        if !daysDone {
            for (day, seconds) in legacy.days {
                let existing = days[day]?.deep ?? 0
                days[day, default: DayStats()].deep = max(existing, seconds)
            }
        }
        if !sessionDone {
            phase = Phase(rawValue: legacy.session.phase) ?? .idle
            phaseStart = legacy.session.phaseStart
        }
        // Флаги — только после записи смерженного на диск: иначе крэш до первого сейва
        // навсегда теряет миграцию. При canSave=false (битый focus.json) флаги не ставим —
        // следующий запуск повторит миграцию в память, а не пропустит её молча.
        guard canSave else { return }
        save()
        if !daysDone { UserDefaults.standard.set(true, forKey: daysKey) }
        if !sessionDone { UserDefaults.standard.set(true, forKey: sessionKey) }
    }

    /// Ручная правка глубокой работы за день из календаря (двойной клик по ячейке).
    func setDeep(_ seconds: TimeInterval, on key: String) {
        days[key, default: DayStats()].deep = min(max(seconds, 0), 24 * 3600)
        save()
    }

    private func save() {
        guard canSave else { return }
        let session = Session(
            phase: phase, phaseStart: phaseStart,
            passes: passes, holds: holds, cooldownUntil: cooldownUntil,
            graceEndsAt: graceEndsAt, restEndsAt: restEndsAt)
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Store(days: days, session: session))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("BigIsland: не сохранил фокус: \(error)")
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.settingsKey)
        }
    }
}

// MARK: - Само-тесты чистой логики

@MainActor
func focusSelfTest() {
    // Хост-матчинг заблокированных сайтов
    let all = ["youtube.com", "linkedin.com", "web.whatsapp.com", "web.telegram.org"]
    func site(_ url: String) -> String? { FocusFeature.blockedSite(forURL: url, domains: all) }
    precondition(site("youtube.com/watch?v=x") == "youtube.com")
    precondition(site("www.youtube.com/watch?v=x") == "youtube.com")
    precondition(site("m.youtube.com/watch") == "youtube.com")
    precondition(site("music.youtube.com/watch") == "youtube.com")
    precondition(site("youtu.be/abc") == "youtube.com")
    precondition(site("https://www.linkedin.com/feed/") == "linkedin.com")
    precondition(site("web.whatsapp.com/") == "web.whatsapp.com")
    precondition(site("web.telegram.org/k/") == "web.telegram.org")
    precondition(site("www.google.com/search?q=youtube.com") == nil)
    precondition(site("notyoutube.com/watch") == nil)
    precondition(site("youtube.com.evil.com/watch") == nil)
    precondition(site("artificialanalysis.ai/models") == nil)
    precondition(FocusFeature.blockedSite(forURL: "youtube.com/watch", domains: ["linkedin.com"]) == nil)
    precondition(FocusFeature.Settings().overridePassSec == 60)

    // Серия дней
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Almaty")!
    let now = cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 12))!
    let deep: [String: TimeInterval] = ["2026-09-15": 300 * 60, "2026-09-16": 320 * 60, "2026-09-17": 100 * 60]
    precondition(FocusFeature.streak(deepByDay: deep, target: 300 * 60, now: now, calendar: cal) == 2)
    precondition(FocusFeature.streak(deepByDay: [:], target: 300 * 60, now: now, calendar: cal) == 0)
    var deep2 = deep; deep2["2026-09-17"] = 300 * 60
    precondition(FocusFeature.streak(deepByDay: deep2, target: 300 * 60, now: now, calendar: cal) == 3)

    // Движок на фейковых часах: шаг тика 1 с, как в жизни.
    func make(prestartStudy: Bool = true) -> (FocusFeature, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-focus-selftest-\(Int.random(in: 0..<1_000_000)).json")
        let pomTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-pomodoro-selftest-\(Int.random(in: 0..<1_000_000)).json")
        let f = FocusFeature(fileURL: tmp, legacyPomodoroURL: pomTmp, defaults: selftestDefaults())
        if prestartStudy {
            f.startStudy()
        }
        return (f, tmp)
    }
    func advance(_ f: FocusFeature, _ now: inout Date, _ seconds: Int, idle: TimeInterval = 0) -> [FocusFeature.Event] {
        var events: [FocusFeature.Event] = []
        for _ in 0..<seconds {
            now = now.addingTimeInterval(1)
            events += f.tickLogic(now: now, idleSeconds: idle, suspended: false)
        }
        return events
    }
    let t0 = cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 10))!

    // A: начисление только при свежем вводе, grace 30 с без банка, блок по истечении, возврат в учёбу без панели
    do {
        let (f, tmp) = make()
        var t = t0
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        _ = advance(f, &t, 60)
        precondition(f.today.deep == 60, "\(f.today)")
        _ = advance(f, &t, 60, idle: 200)
        precondition(f.today.deep == 60, "\(f.today)")

        _ = f.setKind(.distractor("ru.keepcoder.Telegram"), now: t)
        let during = advance(f, &t, 29)
        precondition(!during.contains(.hideDesktop("ru.keepcoder.Telegram")), "\(during)")
        precondition(f.graceEndsAt != nil)
        let expiry = advance(f, &t, 1)
        precondition(expiry.contains(.hideDesktop("ru.keepcoder.Telegram")), "\(expiry)")
        precondition(f.today.deep == 60 && f.today.social == 30 && f.today.blocked >= 1, "\(f.today)")

        _ = f.setKind(.work, now: t)
        precondition(!f.pendingStart && f.phase == .study)
        _ = advance(f, &t, 10)
        precondition(f.today.deep == 70, "\(f.today)")
        try? FileManager.default.removeItem(at: tmp)
    }

    // B: запас grace один — уход ставит на паузу, возврат продолжает, восстановление после 5 минут без соцсетей
    do {
        let (f, tmp) = make()
        var t = t0
        let telegram = "ru.keepcoder.Telegram"
        let hidden = FocusFeature.Event.hideDesktop(telegram)
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        _ = f.setKind(.distractor(telegram), now: t)
        _ = advance(f, &t, 25)
        _ = f.setKind(.work, now: t)
        precondition(f.graceEndsAt == nil)
        _ = advance(f, &t, 60)
        _ = f.setKind(.distractor(telegram), now: t)
        let early = advance(f, &t, 4)
        precondition(!early.contains(hidden), "осталось 5 с: \(early)")
        let rest = advance(f, &t, 1)
        precondition(rest.contains(hidden), "уход не обнуляет отсчёт: \(rest)")

        _ = f.setKind(.work, now: t)
        _ = advance(f, &t, 10)
        _ = f.setKind(.distractor(telegram), now: t)
        let again = advance(f, &t, 1)
        precondition(again.contains(hidden), "запас истрачен, блок сразу: \(again)")

        _ = f.setKind(.work, now: t)
        _ = advance(f, &t, 300)
        _ = f.setKind(.distractor(telegram), now: t)
        let fresh = advance(f, &t, 29)
        precondition(!fresh.contains(hidden), "через 5 минут снова 30 с: \(fresh)")
        precondition(advance(f, &t, 1).contains(hidden))
        try? FileManager.default.removeItem(at: tmp)
    }

    // D: pending-панель — автостарт только предлагает, «ОК» запускает, отмена уходом/простоем/сном; ручной старт без панели
    do {
        let (f, tmp) = make(prestartStudy: false)
        var t = t0
        _ = f.setKind(.work, now: t)
        let created = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        precondition(f.pendingStart && f.phase == .idle, "pending=\(f.pendingStart) phase=\(f.phase)")
        precondition(created.contains(.showStartPanel(autoCollapse: 1)), "\(created)")
        _ = advance(f, &t, 30)
        precondition(f.today.deep == 0 && f.phase == .idle && f.pendingStart, "\(f.today)")

        t = t.addingTimeInterval(1)
        _ = f.tickLogic(now: t, idleSeconds: 999, suspended: false)
        precondition(!f.pendingStart, "простой отменил pending")

        t = t.addingTimeInterval(1)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        precondition(f.pendingStart)
        _ = f.setKind(.unknown, now: t)
        precondition(f.pendingStart, "неопознанная вкладка предложение не снимает")
        _ = f.setKind(.distractor("ru.keepcoder.Telegram"), now: t)
        precondition(!f.pendingStart, "уход в отвлекающее отменил pending")
        precondition(f.classify(bundleID: "com.apple.dt.Xcode") == .work, "любое не отвлекающее — работа")

        _ = f.setKind(.work, now: t)
        t = t.addingTimeInterval(1)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        precondition(f.pendingStart)
        t = t.addingTimeInterval(1)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: true)
        precondition(!f.pendingStart, "сон отменил pending")

        t = t.addingTimeInterval(1)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        precondition(f.pendingStart)
        f.confirmPendingStart(now: t)
        precondition(f.phase == .study && !f.pendingStart, "phase=\(f.phase)")
        _ = advance(f, &t, 60)
        precondition(f.today.deep == 60, "\(f.today)")
        try? FileManager.default.removeItem(at: tmp)
    }
    do {
        let (f, tmp) = make(prestartStudy: false)
        f.startStudy()
        precondition(f.phase == .study && !f.pendingStart)
        try? FileManager.default.removeItem(at: tmp)
    }

    // E: полночь — глубокая работа поделена между днями
    do {
        let (f, tmp) = make()
        var t = cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 23, minute: 59, second: 50))!
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        _ = advance(f, &t, 20)
        precondition(f.days["2026-09-17"]?.deep == 10, "\(f.days)")
        precondition(f.days["2026-09-18"]?.deep == 10, "\(f.days)")
        try? FileManager.default.removeItem(at: tmp)
    }

    // F: ручная учёба с неопознанной вкладкой начисляет только при свежем вводе; поверх отвлекающего — нет
    do {
        let (f, tmp) = make(prestartStudy: false)
        var t = t0
        f.startStudy()
        _ = f.setKind(.unknown, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 999, suspended: false)
        _ = advance(f, &t, 60, idle: 999)
        precondition(f.today.deep == 0, "\(f.today)")
        _ = advance(f, &t, 60, idle: 0)
        precondition(f.today.deep == 60, "\(f.today)")
        _ = f.setKind(.distractor("ru.keepcoder.Telegram"), now: t)
        _ = advance(f, &t, 5)
        precondition(f.today.deep == 60 && f.today.social == 5, "\(f.today)")
        try? FileManager.default.removeItem(at: tmp)
    }

    // M: кругов и длинного отдыха нет — учёба идёт до «Отдых», отдых всегда 10 минут
    do {
        let (f, tmp) = make(prestartStudy: false)
        var t = t0
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        for _ in 0..<5 {
            f.beginStudy(now: t)
            _ = advance(f, &t, 3 * 3600)
            precondition(f.phase == .study && f.target == nil && f.phaseClock == 3 * 3600, "\(f.phase) \(f.phaseClock)")
            f.enterRest(now: t)
            precondition(f.restEndsAt == t.addingTimeInterval(600))
            _ = advance(f, &t, 600)
            precondition(f.phase == .idle)
        }
        try? FileManager.default.removeItem(at: tmp)
    }

    // G: миграция старой помодоро — дни max один раз, сессия переносится один раз
    do {
        let pomTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-pomodoro-migrate-\(Int.random(in: 0..<1_000_000)).json")
        let legacy = #"{"days":{"2026-09-16":3600,"2026-09-17":1800},"session":{"phase":"rest","phaseStart":800000000,"completed":2,"lastFlush":800000000}}"#
        try! legacy.write(to: pomTmp, atomically: true, encoding: .utf8)
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-focus-migrate-\(Int.random(in: 0..<1_000_000)).json")
        let f = FocusFeature(fileURL: tmp, legacyPomodoroURL: pomTmp, defaults: selftestDefaults())
        let wasDays = UserDefaults.standard.bool(forKey: "focus.migratedPomodoro")
        let wasSession = UserDefaults.standard.bool(forKey: "focus.migratedPomodoroSession")
        UserDefaults.standard.removeObject(forKey: "focus.migratedPomodoro")
        UserDefaults.standard.removeObject(forKey: "focus.migratedPomodoroSession")
        f.setDeep(100, on: "2026-09-17")
        f.migrateLegacyPomodoroIfNeeded()
        precondition(f.days["2026-09-16"]?.deep == 3600, "\(f.days)")
        precondition(f.days["2026-09-17"]?.deep == 1800, "\(f.days)")
        precondition(f.phase == .rest, "phase=\(f.phase)")
        // Смерженное реально записано на диск до флагов: свежий экземпляр читает его из focus.json.
        let reloaded = FocusFeature(fileURL: tmp, legacyPomodoroURL: pomTmp, defaults: selftestDefaults())
        reloaded.load()
        precondition(reloaded.days["2026-09-16"]?.deep == 3600 && reloaded.phase == .rest,
                     "reload: \(reloaded.days) phase=\(reloaded.phase)")
        f.setDeep(10, on: "2026-09-16")
        f.migrateLegacyPomodoroIfNeeded()
        precondition(f.days["2026-09-16"]?.deep == 10, "\(f.days)")
        // Комбинация daysDone=true/sessionDone=false: дни не мёржатся повторно, сессия переносится.
        let tmp3 = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-focus-migrate3-\(Int.random(in: 0..<1_000_000)).json")
        let f3 = FocusFeature(fileURL: tmp3, legacyPomodoroURL: pomTmp, defaults: selftestDefaults())
        UserDefaults.standard.set(true, forKey: "focus.migratedPomodoro")
        UserDefaults.standard.removeObject(forKey: "focus.migratedPomodoroSession")
        f3.setDeep(10, on: "2026-09-16")
        f3.migrateLegacyPomodoroIfNeeded()
        precondition(f3.days["2026-09-16"]?.deep == 10 && (f3.days["2026-09-17"]?.deep ?? 0) == 0,
                     "дни не должны перемерживаться: \(f3.days)")
        precondition(f3.phase == .rest, "phase=\(f3.phase)")
        try? FileManager.default.removeItem(at: tmp3)
        if wasDays { UserDefaults.standard.set(true, forKey: "focus.migratedPomodoro") } else { UserDefaults.standard.removeObject(forKey: "focus.migratedPomodoro") }
        if wasSession { UserDefaults.standard.set(true, forKey: "focus.migratedPomodoroSession") } else { UserDefaults.standard.removeObject(forKey: "focus.migratedPomodoroSession") }
        try? FileManager.default.removeItem(at: pomTmp)
        try? FileManager.default.removeItem(at: tmp)
    }

    // H: отдых — по истечении в idle, не в учёбу; во время отдыха presence панель не предлагает, соцсети свободны
    do {
        let (f, tmp) = make()
        var t = t0
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        _ = advance(f, &t, 60)
        f.enterRest(now: t)
        precondition(f.phase == .rest && f.restEndsAt == t.addingTimeInterval(600), "\(String(describing: f.restEndsAt))")
        _ = f.setKind(.distractor("ru.keepcoder.Telegram"), now: t)
        precondition(f.graceEndsAt == nil, "в отдыхе grace не стартует")
        _ = advance(f, &t, 10)
        precondition(f.today.deep == 60 && f.today.social == 0, "\(f.today)")
        precondition(f.phaseClock == 590 && abs(f.phaseProgress - 10.0 / 600) < 1e-9, "clock=\(f.phaseClock) p=\(f.phaseProgress)")
        _ = f.setKind(.work, now: t)
        _ = advance(f, &t, 589)
        precondition(f.phase == .rest && !f.pendingStart, "phase=\(f.phase) pending=\(f.pendingStart)")
        let endEvents = advance(f, &t, 1)
        precondition(f.phase == .idle && f.restEndsAt == nil, "phase=\(f.phase)")
        precondition(f.pendingStart, "presence после отдыха предлагает pending")
        precondition(endEvents.contains(.showStartPanel(autoCollapse: 1)), "\(endEvents)")
        f.confirmPendingStart(now: t)
        precondition(f.phase == .study && !f.pendingStart)
        try? FileManager.default.removeItem(at: tmp)
    }

    // I: конец отдыха в отвлекающем приложении — свежий grace, а не мгновенный блок
    do {
        let (f, tmp) = make()
        var t = t0
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        _ = advance(f, &t, 10)
        f.enterRest(now: t)
        _ = f.setKind(.distractor("ru.keepcoder.Telegram"), now: t)
        _ = advance(f, &t, 600)
        precondition(f.phase == .idle, "phase=\(f.phase)")
        precondition(f.graceEndsAt == t.addingTimeInterval(30), "\(String(describing: f.graceEndsAt)) t=\(t)")
        let during = advance(f, &t, 29)
        precondition(!during.contains(.hideDesktop("ru.keepcoder.Telegram")), "\(during)")
        let expiry = advance(f, &t, 1)
        precondition(expiry.contains(.hideDesktop("ru.keepcoder.Telegram")), "\(expiry)")
        try? FileManager.default.removeItem(at: tmp)
    }

    // I2: блокировка была до отдыха (blockedThisVisit) — после отдыха в том же приложении всё равно свежий grace
    do {
        let (f, tmp) = make()
        var t = t0
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        _ = advance(f, &t, 10)
        _ = f.setKind(.distractor("ru.keepcoder.Telegram"), now: t)
        _ = advance(f, &t, 31) // grace истёк, блокировка была
        precondition(f.today.blocked >= 1, "\(f.today)")
        f.enterRest(now: t)
        _ = advance(f, &t, 600) // kind всё ещё distractor, весь отдых внутри
        precondition(f.phase == .idle, "phase=\(f.phase)")
        precondition(f.graceEndsAt == t.addingTimeInterval(30), "\(String(describing: f.graceEndsAt)) t=\(t)")
        let during = advance(f, &t, 29)
        precondition(!during.contains(.hideDesktop("ru.keepcoder.Telegram")), "\(during)")
        let expiry = advance(f, &t, 1)
        precondition(expiry.contains(.hideDesktop("ru.keepcoder.Telegram")), "\(expiry)")
        try? FileManager.default.removeItem(at: tmp)
    }

    // J: сон/длинный разрыв посреди учёбы не начисляет за разрыв, фазу не завершает; истекший во сне отдых -> idle
    do {
        let (f, tmp) = make()
        var t = t0
        _ = f.setKind(.work, now: t)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        _ = advance(f, &t, 10)
        precondition(f.today.deep == 10)
        let jumped = t.addingTimeInterval(3600)
        _ = f.tickLogic(now: jumped, idleSeconds: 0, suspended: false)
        precondition(f.phase == .study && f.today.deep == 10, "phase=\(f.phase) \(f.today)")
        t = jumped
        _ = advance(f, &t, 10)
        precondition(f.today.deep == 20, "\(f.today)")
        f.enterRest(now: t)
        _ = f.tickLogic(now: t.addingTimeInterval(3600), idleSeconds: 0, suspended: false)
        precondition(f.phase == .idle, "phase=\(f.phase)")
        try? FileManager.default.removeItem(at: tmp)
    }

    // L: старый focus.json без новых ключей читается с дефолтами; сохранённый overridePassSec 50 нормализуется в 60
    do {
        let d = selftestDefaults()
        let legacySettings = #"{"overrideHoldSec":5,"overridePassSec":50,"overrideCooldownSec":60,"deepTargetSec":18000,"soundEnabled":true,"workApps":["com.cmuxterm.app"],"distractorApps":[],"blockedSites":[]}"#
        d.set(Data(legacySettings.utf8), forKey: "focus.settings")
        let tmpS = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-focus-legacy-settings-\(Int.random(in: 0..<1_000_000)).json")
        let fs = FocusFeature(fileURL: tmpS, legacyPomodoroURL: tmpS.appendingPathExtension("missing.json"), defaults: d)
        precondition(fs.settings.overridePassSec == 60, "pass=\(fs.settings.overridePassSec)")
        precondition(fs.settings.distractors.isEmpty && fs.settings.deepTargetSec == 18000,
                     "settings=\(fs.settings)")

        let wasDays = UserDefaults.standard.bool(forKey: "focus.migratedPomodoro")
        let wasSession = UserDefaults.standard.bool(forKey: "focus.migratedPomodoroSession")
        let tmpOld = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-focus-legacy-store-\(Int.random(in: 0..<1_000_000)).json")
        let oldJson = #"{"days":{"2026-09-17":{"deep":3600}},"session":{"overrideUntil":null,"completed":3}}"#
        try! oldJson.write(to: tmpOld, atomically: true, encoding: .utf8)
        let missingLegacy = FileManager.default.temporaryDirectory
            .appendingPathComponent("BigIsland-focus-legacy-missing-\(Int.random(in: 0..<1_000_000)).json")
        let fo = FocusFeature(fileURL: tmpOld, legacyPomodoroURL: missingLegacy, defaults: selftestDefaults())
        fo.load()
        precondition(fo.days["2026-09-17"]?.deep == 3600 && fo.days["2026-09-17"]?.social == 0,
                     "days=\(fo.days)")
        precondition(fo.phase == .idle, "phase=\(fo.phase)")
        if wasDays { UserDefaults.standard.set(true, forKey: "focus.migratedPomodoro") } else { UserDefaults.standard.removeObject(forKey: "focus.migratedPomodoro") }
        if wasSession { UserDefaults.standard.set(true, forKey: "focus.migratedPomodoroSession") } else { UserDefaults.standard.removeObject(forKey: "focus.migratedPomodoroSession") }
        try? FileManager.default.removeItem(at: tmpOld)
    }

    // K: интервал режется по полуночам
    do {
        let start = cal.date(from: DateComponents(year: 2026, month: 9, day: 16, hour: 23, minute: 30))!
        let end = cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 0, minute: 45))!
        let parts = FocusFeature.split(from: start, to: end, calendar: cal)
        precondition(parts.map(\.key) == ["2026-09-16", "2026-09-17"], "\(parts)")
        precondition(parts.map(\.seconds) == [30 * 60, 45 * 60], "\(parts)")
        precondition(FocusFeature.split(from: end, to: end, calendar: cal).isEmpty)
    }
}

// MARK: - Само-тесты списка отвлекающих и настроек

/// Отдельный домен настроек: тесты не трогают настройки приложения. Каждый вызов — чистый лист.
func selftestDefaults() -> UserDefaults {
    let suite = "BigIsland-selftest"
    UserDefaults.standard.removePersistentDomain(forName: suite)
    return UserDefaults(suiteName: suite)!
}

@MainActor
func focusListSelfTest() {
    func temp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BigIsland-list-selftest-\(UUID().uuidString).json")
    }
    func make(_ defaults: UserDefaults) -> FocusFeature {
        FocusFeature(fileURL: temp(), legacyPomodoroURL: temp(), defaults: defaults)
    }
    let t0 = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 10))!
    let tg = "ru.keepcoder.Telegram"

    // Старые два списка переезжают в один без потерь и добавок, остальные настройки на месте.
    do {
        let d = selftestDefaults()
        d.set(Data(#"{"deepTargetSec":14400,"workApps":["md.obsidian"],"distractorApps":["ru.keepcoder.Telegram"],"blockedSites":["youtube","linkedin","whatsappWeb","telegramWeb"]}"#.utf8), forKey: "focus.settings")
        let f = make(d)
        precondition(f.settings.distractors == [tg, "site:youtube.com", "site:linkedin.com", "site:web.whatsapp.com", "site:web.telegram.org"],
                     "\(f.settings.distractors)")
        precondition(f.settings.deepTargetSec == 14400)
        // Пустые списки остаются пустыми, а не становятся списком по умолчанию.
        let e = selftestDefaults()
        e.set(Data(#"{"distractorApps":[],"blockedSites":[]}"#.utf8), forKey: "focus.settings")
        precondition(make(e).settings.distractors.isEmpty)
    }

    // Адрес сайта в любом виде — это домен; мусор не принимается.
    do {
        func domain(_ s: String) -> String? { FocusFeature.siteDomain(s) }
        precondition(domain(" https://www.Reddit.com/r/swift?x=1 ") == "reddit.com")
        precondition(domain("news.ycombinator.com") == "news.ycombinator.com")
        precondition(domain("youtu.be/abc") == "youtube.com")
        for bad in ["", "reddit", "два слова.com", "https://", ".com", "a..b"] { precondition(domain(bad) == nil, bad) }
        precondition(FocusFeature.blockedSite(forURL: "old.reddit.com/r/x", domains: ["reddit.com"]) == "reddit.com")
        precondition(FocusFeature.blockedSite(forURL: "youtu.be/abc", domains: ["youtube.com"]) == "youtube.com")
        precondition(FocusFeature.blockedSite(forURL: "notreddit.com", domains: ["reddit.com"]) == nil)
    }

    // Своё приложение и свой сайт: добавляются сразу и блокируются; убрать — только через час.
    do {
        let d = selftestDefaults()
        let f = make(d)
        var t = t0
        precondition(f.addSite("https://reddit.com/r/all") && !f.addSite("reddit"))
        f.addDistractor("com.example.game")
        precondition(f.settings.distractors.contains("site:reddit.com") && f.settings.distractors.contains("com.example.game"))
        precondition(f.classify(bundleID: "com.example.game") == .distractor("com.example.game"))

        f.removeDistractor("com.example.game", now: t)
        precondition(f.settings.removals == ["com.example.game": t.addingTimeInterval(3600)])
        // Повторное нажатие не отодвигает и не приближает срок.
        f.removeDistractor("com.example.game", now: t.addingTimeInterval(1800))
        precondition(f.settings.removals["com.example.game"] == t.addingTimeInterval(3600))

        f.beginStudy(now: t)
        _ = f.setKind(.distractor("com.example.game"), now: t)
        _ = f.tickLogic(now: t.addingTimeInterval(3599), idleSeconds: 0, suspended: false)
        precondition(f.classify(bundleID: "com.example.game") == .distractor("com.example.game"), "раньше часа ещё блокируется")
        // Перезапуск не сбрасывает и не ускоряет удаление.
        precondition(make(d).settings.removals == f.settings.removals)
        t = t.addingTimeInterval(3600)
        _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
        precondition(!f.settings.distractors.contains("com.example.game") && f.settings.removals.isEmpty)
        precondition(f.kind == .work && f.graceEndsAt == nil, "убранное перестаёт быть отвлекающим сразу: \(f.kind)")

        // Добавить снова = отменить удаление.
        f.removeDistractor("site:reddit.com", now: t)
        f.addDistractor("site:reddit.com")
        precondition(f.settings.removals.isEmpty && f.settings.distractors.filter { $0 == "site:reddit.com" }.count == 1)
    }

    // Firefox целиком в списке не отменяет сайты: Pass на Firefox не открывает заблокированный сайт.
    do {
        let f = make(selftestDefaults())
        precondition(f.firefoxKind(url: "youtube.com/watch") == .distractor("site:youtube.com"))
        precondition(f.firefoxKind(url: "example.com") == .work && f.firefoxKind(url: nil) == .unknown)
        f.addDistractor(FocusFeature.firefoxBundle)
        precondition(f.firefoxKind(url: "youtube.com/watch") == .distractor("site:youtube.com"))
        precondition(f.firefoxKind(url: "example.com") == .distractor(FocusFeature.firefoxBundle))
        precondition(f.firefoxKind(url: nil) == .distractor(FocusFeature.firefoxBundle))
        // Экран блокировки — не работа: старт учёбы он не предлагает.
        precondition(f.classify(bundleID: "com.apple.loginwindow") == .unknown)
    }

    // Настройки Gatekeeper уходят со следующей репликой; строже — сразу, мягче — через час.
    do {
        let d = selftestDefaults()
        let f = make(d)
        f.gateServer = { Gatekeeper.Server(url: URL(string: "https://example.invalid/api/check-in")!, secret: "s") }
        var t = t0
        func ask() -> [String: Any] {
            f.beginStudy(now: t)
            _ = f.setKind(.distractor(tg), now: t)
            for _ in 0..<31 { t = t.addingTimeInterval(1); _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false) }
            let request = f.chat?.state == .failed ? f.retry(now: t) : f.submit("по делу", now: t)
            f.receive(nil, status: nil, for: f.chat!, now: t)
            return try! JSONSerialization.jsonObject(with: request!.httpBody!) as! [String: Any]
        }
        var body = ask()
        precondition(body["name"] as? String == "" && body["goal"] as? String == "" && body["personality"] as? String == "gentle"
                     && body["strictness"] as? Int == 3, "\(body)")
        f.setUserName("  Аян  ")
        f.setGoal(String(repeating: "👍", count: 200))
        f.setTone("witty")
        f.setStrictness(5, now: t)
        body = ask()
        precondition(body["name"] as? String == "Аян" && (body["goal"] as? String)?.utf16.count == 200
                     && body["personality"] as? String == "witty" && body["strictness"] as? Int == 5, "\(body)")

        f.setStrictness(2, now: t)
        precondition(f.settings.strictness == 5 && f.settings.lowering == .init(strictness: 2, at: t.addingTimeInterval(3600)))
        // Тот же уровень ещё раз не отодвигает срок; выбрать текущий или выше — отмена.
        f.setStrictness(2, now: t.addingTimeInterval(60))
        precondition(f.settings.lowering?.at == t.addingTimeInterval(3600))
        precondition(make(d).settings == f.settings, "настройки переживают перезапуск")
        f.setStrictness(5, now: t)
        precondition(f.settings.lowering == nil && f.settings.strictness == 5)
        f.setStrictness(1, now: t)
        _ = f.tickLogic(now: t.addingTimeInterval(3599), idleSeconds: 0, suspended: false)
        precondition(f.settings.strictness == 5)
        _ = f.tickLogic(now: t.addingTimeInterval(3600), idleSeconds: 0, suspended: false)
        precondition(f.settings.strictness == 1 && f.settings.lowering == nil)
        // Повышение поверх ожидающего понижения действует сразу и отменяет его.
        f.setStrictness(4, now: t)
        precondition(f.settings.strictness == 4)
    }
}

func selfTest() {
    let env = "# ключи\nOTHER=1\nexport OPENROUTER_API_KEY=\"sk-test\"\n"
    precondition(OpenRouter.envValue("OPENROUTER_API_KEY", in: env) == "sk-test")
    precondition(OpenRouter.envValue("OPENROUTER_API_KEY", in: "OPENROUTER_API_KEY=\n") == nil)
    MainActor.assumeIsolated { layoutSelfTest() }
    gesturesSelfTest()
    MainActor.assumeIsolated { focusSelfTest() }
    MainActor.assumeIsolated { focusListSelfTest() }
    gatekeeperSelfTest()
    MainActor.assumeIsolated { gateFlowSelfTest() }
    chatSelfTest()
    mathSelfTest()
    precondition(FocusFeature.alarm(for: .study)! == (50 * 60, "Blow"))
    precondition(FocusFeature.alarm(for: .rest)! == (10 * 60, "Hero"))
    precondition(FocusFeature.alarm(for: .idle) == nil)
    print("selftest ok")
}
