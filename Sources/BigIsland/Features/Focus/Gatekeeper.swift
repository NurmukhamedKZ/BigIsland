import Foundation

/// Разговор с Gatekeeper про одно приложение или сайт. Живёт только в памяти.
struct GateChat: Equatable {
    struct Message: Encodable, Equatable {
        let role: String
        let content: String
    }

    enum State: Equatable {
        case talking, sending
        /// Сервер не ответил: только тут доступно удержание.
        case failed
        /// Срок лежит в `FocusFeature.passes` / `holds`.
        case passed, held
    }

    let id = UUID()
    /// Bundle id приложения или "site:youtube.com".
    let target: String
    let name: String
    var messages: [Message]
    var state = State.talking

    init(target: String, name: String) {
        self.target = target
        self.name = name
        messages = [Message(role: "assistant", content: "Зачем тебе \(name)?")]
    }
}

/// Pass или Hold, выданный сервером: хранится по дням в focus.json, сегодняшние уходят в `today`.
struct CheckIn: Codable, Equatable {
    let at: Date
    let decision: String
    let minutes: Int
}

/// Контракт `POST /api/check-in` сервера Sakshy.
enum Gatekeeper {
    struct Server {
        let url: URL
        let secret: String
    }

    /// Настройки из панели «Фокуса».
    struct Profile {
        var name = "", goal = "", personality = "gentle"
        var strictness = 3
    }

    /// Тоны, которые знает сервер, и их названия на экране.
    static let tones: [(id: String, name: String)] = [
        ("gentle", "Мягкий"), ("direct", "Прямой"), ("witty", "Шутливый"),
        ("encouraging", "Ободряющий"), ("reflective", "Вдумчивый"), ("skeptical", "Скептичный"),
    ]

    struct Verdict: Decodable, Equatable {
        let reply: String
        let decision: String
        let minutes: Int
    }

    // Приложение держит пределы само, не полагаясь на ответ.
    static let maxPassMinutes = 30
    static let holdMinutes = 5

    /// `SAKSHY_URL` и `SAKSHY_APP_SECRET` из `.env`; nil — не настроено.
    static func server() -> Server? {
        guard let url = OpenRouter.env("SAKSHY_URL").flatMap(URL.init(string:)),
              let secret = OpenRouter.env("SAKSHY_APP_SECRET") else { return nil }
        return Server(url: url, secret: secret)
    }

    static func request(_ server: Server, _ chat: GateChat, profile: Profile = .init(), today: [CheckIn], now: Date,
                        calendar: Calendar = .current) -> URLRequest {
        struct Past: Encodable {
            let time, decision: String
            let minutes: Int
        }
        struct Body: Encodable {
            let name, goal, personality: String
            let strictness: Int
            let app, localTime: String
            let messages: [GateChat.Message]
            let today: [Past]
        }
        func clock(_ date: Date) -> String {
            let t = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", t.hour!, t.minute!)
        }
        // Длины и число реплик — пределы `invalid()` на сервере, он считает в UTF-16.
        func clip(_ text: String, _ limit: Int) -> String {
            var clipped = text.trimmingCharacters(in: .whitespacesAndNewlines)
            while clipped.utf16.count > limit { clipped.removeLast() }
            return clipped
        }
        let body = Body(
            name: clip(profile.name, 40), goal: clip(profile.goal, 200),
            personality: profile.personality, strictness: profile.strictness,
            app: clip(chat.name, 60), localTime: clock(now),
            messages: chat.messages.suffix(12).map { .init(role: $0.role, content: clip($0.content, 500)) },
            today: today.suffix(20).map { Past(time: clock($0.at), decision: $0.decision, minutes: $0.minutes) })
        var request = URLRequest(url: server.url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue(server.secret, forHTTPHeaderField: "x-app-secret")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        return request
    }

    /// nil — сервер не ответил как положено.
    static func verdict(_ data: Data?, status: Int?) -> Verdict? {
        guard status == 200, let data, let v = try? JSONDecoder().decode(Verdict.self, from: data),
              !v.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if v.decision == "pass", v.minutes >= 1 {
            return Verdict(reply: v.reply, decision: "pass", minutes: min(v.minutes, maxPassMinutes))
        }
        if v.decision == "hold" { return Verdict(reply: v.reply, decision: "hold", minutes: holdMinutes) }
        return Verdict(reply: v.reply, decision: "none", minutes: 0)
    }
}

// MARK: - Само-тесты

func gatekeeperSelfTest() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Almaty")!
    let at = { (h: Int, m: Int) in cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: h, minute: m))! }
    let server = Gatekeeper.Server(url: URL(string: "https://example.invalid/api/check-in")!, secret: "s3cret")

    var chat = GateChat(target: "ru.keepcoder.Telegram", name: "Telegram")
    chat.messages.append(.init(role: "user", content: "ответить маме"))
    let request = Gatekeeper.request(server, chat, today: [CheckIn(at: at(8, 30), decision: "hold", minutes: 5)],
                                     now: at(9, 5), calendar: cal)
    precondition(request.httpMethod == "POST" && request.url == server.url)
    precondition(request.value(forHTTPHeaderField: "x-app-secret") == "s3cret")
    precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    precondition(body["personality"] as? String == "gentle" && body["strictness"] as? Int == 3, "\(body)")
    precondition(body["name"] as? String == "" && body["goal"] as? String == "", "\(body)")
    precondition(body["app"] as? String == "Telegram" && body["localTime"] as? String == "09:05", "\(body)")
    let sent = body["messages"] as! [[String: String]]
    precondition(sent.map { $0["role"] } == ["assistant", "user"] && sent[0]["content"] == "Зачем тебе Telegram?", "\(sent)")
    let today = body["today"] as! [[String: Any]]
    precondition(today.count == 1 && today[0]["time"] as? String == "08:30"
                 && today[0]["decision"] as? String == "hold" && today[0]["minutes"] as? Int == 5, "\(today)")

    // Пределы сервера: не больше 12 реплик, каждая не длиннее 500 в UTF-16.
    chat.messages += (0..<14).map { _ in .init(role: "user", content: String(repeating: "👍", count: 400)) }
    let long = Gatekeeper.request(server, chat, today: [], now: at(9, 5), calendar: cal)
    let clipped = (try! JSONSerialization.jsonObject(with: long.httpBody!) as! [String: Any])["messages"] as! [[String: String]]
    precondition(clipped.count == 12 && clipped.allSatisfy { $0["content"]!.utf16.count == 500 }, "\(clipped.count)")

    // Ответ: пределы держит приложение, а не модель.
    func verdict(_ json: String, _ status: Int = 200) -> Gatekeeper.Verdict? {
        Gatekeeper.verdict(Data(json.utf8), status: status)
    }
    precondition(verdict(#"{"reply":"ok","decision":"pass","minutes":90}"#) == .init(reply: "ok", decision: "pass", minutes: 30))
    precondition(verdict(#"{"reply":"ok","decision":"pass","minutes":0}"#) == .init(reply: "ok", decision: "none", minutes: 0))
    precondition(verdict(#"{"reply":"no","decision":"hold","minutes":99}"#) == .init(reply: "no", decision: "hold", minutes: 5))
    precondition(verdict(#"{"reply":"why?","decision":"none","minutes":7}"#) == .init(reply: "why?", decision: "none", minutes: 0))
    precondition(verdict(#"{"reply":"ok","decision":"pass","minutes":10}"#, 502) == nil)
    precondition(verdict(#"{"reply":"  ","decision":"pass","minutes":10}"#) == nil)
    precondition(verdict("<html>") == nil)
}

/// Разговор внутри машины состояний Фокуса: блокировка → вопрос → Pass / Hold / удержание.
@MainActor
func gateFlowSelfTest() {
    let tg = "ru.keepcoder.Telegram", wa = "net.whatsapp.WhatsApp"
    let t0 = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 10))!
    func temp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BigIsland-gate-selftest-\(UUID().uuidString).json")
    }
    func make(_ url: URL? = nil) -> FocusFeature {
        let f = FocusFeature(fileURL: url ?? temp(), legacyPomodoroURL: temp(), defaults: selftestDefaults())
        f.gateServer = { Gatekeeper.Server(url: URL(string: "https://example.invalid/api/check-in")!, secret: "s") }
        return f
    }
    func advance(_ f: FocusFeature, _ now: inout Date, _ seconds: Int) -> [FocusFeature.Event] {
        var events: [FocusFeature.Event] = []
        for _ in 0..<seconds {
            now = now.addingTimeInterval(1)
            events += f.tickLogic(now: now, idleSeconds: 0, suspended: false)
        }
        return events
    }
    /// Учёба, заход в `target` и 30 с в нём.
    func blocked(_ f: FocusFeature, _ now: inout Date, _ target: String) -> [FocusFeature.Event] {
        f.beginStudy(now: now)
        _ = f.tickLogic(now: now, idleSeconds: 0, suspended: false)
        _ = f.setKind(.distractor(target), now: now)
        return advance(f, &now, 30)
    }
    func answer(_ f: FocusFeature, _ decision: String, _ minutes: Int, _ now: Date) {
        precondition(f.submit("ответить маме", now: now) != nil, "нечего отправлять: \(String(describing: f.chat))")
        precondition(f.chat?.state == .sending && f.submit("ещё", now: now) == nil)
        let json = #"{"reply":"Ладно","decision":"\#(decision)","minutes":\#(minutes)}"#
        f.receive(Data(json.utf8), status: 200, for: f.chat!, now: now)
    }

    // Блокировка спрашивает; Pass открывает только то, о чём спрашивали.
    do {
        let f = make()
        var t = t0
        let events = blocked(f, &t, tg)
        // Спрятать и один раз показать разговор; повторы той же блокировки остров не держат.
        precondition(events == [.hideDesktop(tg), .showGate], "\(events)")
        let repeated = advance(f, &t, 3)
        precondition(repeated.contains(.hideDesktop(tg)) && !repeated.contains(.showGate), "\(repeated)")
        precondition(f.chatShown && f.chat?.target == tg && f.chat?.name == "Telegram" && f.chat?.state == .talking)
        _ = f.setKind(.work, now: t)
        answer(f, "pass", 10, t)
        precondition(f.chat?.state == .passed && f.chat?.messages.count == 3 && f.passes == [tg: t.addingTimeInterval(600)])
        precondition(f.today.checkIns == [CheckIn(at: t, decision: "pass", minutes: 10)])

        _ = f.setKind(.distractor(tg), now: t)
        let open = advance(f, &t, 120)
        precondition(open.isEmpty && f.graceEndsAt == nil, "\(open)")

        _ = f.setKind(.distractor(wa), now: t)
        let other = advance(f, &t, 30)
        precondition(other.contains(.hideDesktop(wa)) && f.chat?.target == wa && f.chat?.state == .talking, "\(other)")

        // Срок вышел, пока человек в приложении: сигнал, свежие 30 с и новый разговор.
        _ = f.setKind(.distractor(tg), now: t)
        let expiry = advance(f, &t, 600 - 150)
        precondition(expiry == [.expirySound] && f.passes.isEmpty, "\(expiry) \(f.passes)")
        let again = advance(f, &t, 30)
        precondition(again.contains(.hideDesktop(tg)) && f.chat?.state == .talking && f.chat?.messages.count == 1, "\(again)")
    }

    // Pass на одно не отменяет разговор про другое: прямо из открытого WhatsApp в Telegram
    // (и когда общие 30 с ещё целы, и когда уже истрачены).
    for spent in [false, true] {
        let f = make()
        var t = t0
        if spent {
            _ = blocked(f, &t, wa)
        } else {
            f.beginStudy(now: t)
            _ = f.tickLogic(now: t, idleSeconds: 0, suspended: false)
            f.ask(about: wa, now: t)
        }
        _ = f.setKind(.work, now: t)
        answer(f, "pass", 10, t)
        _ = f.setKind(.distractor(wa), now: t)
        _ = advance(f, &t, 5)
        _ = f.setKind(.distractor(tg), now: t)
        let events = advance(f, &t, 30)
        precondition(events.contains(.hideDesktop(tg)) && events.contains(.showGate), "\(events)")
        precondition(f.chatShown && f.chat?.target == tg && f.chat?.state == .talking && f.chat?.messages.count == 1,
                     "разговор про Telegram: \(String(describing: f.chat))")
    }

    // Спросить самому, без блокировки: тот же разговор с Pass и Hold.
    do {
        let f = make()
        let t = t0
        f.ask(about: tg, now: t)
        precondition(f.chatShown && f.chat?.target == tg && f.chat?.state == .talking && f.today.blocked == 0)
        answer(f, "pass", 10, t)
        precondition(f.passes == [tg: t.addingTimeInterval(600)])
        // Уже открытое показывает остаток, а не спрашивает заново; закрытое — Hold.
        f.dismissChat()
        f.ask(about: wa, now: t)
        answer(f, "hold", 5, t)
        f.ask(about: tg, now: t)
        precondition(f.chat?.target == tg && f.chat?.state == .passed)
        f.ask(about: wa, now: t)
        precondition(f.chat?.target == wa && f.chat?.state == .held)
        // В отдыхе всё и так открыто: спрашивать не о чем.
        f.beginStudy(now: t)
        f.enterRest(now: t)
        f.ask(about: tg, now: t)
        precondition(f.chat == nil && !f.chatShown)
    }

    // Переключение на открытое приложение не восстанавливает 30 с у закрытого.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, tg)
        _ = f.setKind(.work, now: t)
        answer(f, "pass", 30, t)
        _ = advance(f, &t, 300)
        _ = f.setKind(.distractor(wa), now: t)
        _ = advance(f, &t, 20)
        _ = f.setKind(.distractor(tg), now: t)
        _ = advance(f, &t, 5)
        _ = f.setKind(.distractor(wa), now: t)
        precondition(advance(f, &t, 10).contains(.hideDesktop(wa)), "оставалось 10 с")
    }

    // Pass не восстанавливает остальным потраченные 30 с.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, tg)
        _ = f.setKind(.work, now: t)
        answer(f, "pass", 10, t)
        _ = f.setKind(.distractor(wa), now: t)
        let other = advance(f, &t, 1)
        precondition(other.contains(.hideDesktop(wa)), "\(other)")
    }

    // Прямой переход с закрытого на другое отвлекающее — новый визит, он засчитывается.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, "site:youtube.com")
        answer(f, "hold", 5, t)
        _ = f.setKind(.work, now: t)
        _ = f.setKind(.distractor("site:youtube.com"), now: t)
        _ = advance(f, &t, 3)
        let before = f.today.blocked
        _ = f.setKind(.distractor("site:linkedin.com"), now: t)
        _ = advance(f, &t, 3)
        precondition(f.today.blocked == before + 1, "\(before) \(f.today.blocked)")
    }

    // Ответ приходит, когда спрашивают уже про другое: выданное всё равно действует.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, tg)
        _ = f.submit("по делу", now: t)
        let sent = f.chat!
        _ = f.setKind(.work, now: t)
        _ = f.setKind(.distractor(wa), now: t)
        _ = advance(f, &t, 1)
        f.receive(Data(#"{"reply":"Нет","decision":"hold","minutes":5}"#.utf8), status: 200, for: sent, now: t)
        precondition(f.holds == [tg: t.addingTimeInterval(300)], "\(f.holds)")
        precondition(f.chat?.target == wa && f.chat?.state == .talking && f.chat?.messages.count == 1)
        precondition(f.today.checkIns.map(\.decision) == ["hold"])
    }

    // A → B → A, пока ответ про A в пути: он действует, но в новый разговор об A не ложится.
    do {
        let f = make()
        let t = t0
        f.ask(about: tg, now: t)
        _ = f.submit("по делу", now: t)
        let sent = f.chat!
        f.ask(about: wa, now: t)
        f.ask(about: tg, now: t)
        f.receive(Data(#"{"reply":"Нет","decision":"hold","minutes":5}"#.utf8), status: 200, for: sent, now: t)
        precondition(f.isHeld(tg, now: t) && f.chat?.messages.count == 1 && f.chat?.state == .talking)
    }

    // Сервер молчал: при следующем заходе вопрос задаётся заново, удержания без попытки нет.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, tg)
        _ = f.submit("по делу", now: t)
        f.receive(nil, status: nil, for: f.chat!, now: t)
        _ = f.setKind(.work, now: t)
        _ = f.setKind(.distractor(tg), now: t)
        _ = advance(f, &t, 1)
        precondition(f.chat?.state == .talking && f.chat?.messages.count == 1, "\(String(describing: f.chat))")
    }

    // Hold: 5 минут закрыто сразу, без вопросов и без 30 с.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, tg)
        _ = f.setKind(.work, now: t)
        answer(f, "hold", 99, t)
        precondition(f.chat?.state == .held && f.holds == [tg: t.addingTimeInterval(300)] && f.passes.isEmpty)
        precondition(f.submit("ну пожалуйста", now: t) == nil)
        _ = f.setKind(.distractor(tg), now: t)
        precondition(f.graceEndsAt == nil)
        let entry = advance(f, &t, 1)
        precondition(entry.contains(.hideDesktop(tg)) && f.chat?.state == .held, "\(entry)")

        // Разговор про другое приложение не снимает Hold с первого.
        _ = f.setKind(.work, now: t)
        _ = f.setKind(.distractor(wa), now: t)
        _ = advance(f, &t, 30)
        precondition(f.chat?.target == wa && f.chat?.state == .talking)
        _ = f.setKind(.work, now: t)
        _ = f.setKind(.distractor(tg), now: t)
        _ = advance(f, &t, 1)
        precondition(f.chat?.target == tg && f.chat?.state == .held && f.submit("ну", now: t) == nil)

        _ = f.setKind(.work, now: t)
        _ = advance(f, &t, 300)
        precondition(f.chat == nil && !f.chatShown && f.holds.isEmpty)
    }

    // Сервер не ответил: удержание открывает только спрошенное, с паузой между проходами.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, tg)
        precondition(!f.grantFallbackPass(now: t), "пока сервер отвечает, удержания нет")
        _ = f.submit("по делу", now: t)
        f.receive(nil, status: nil, for: f.chat!, now: t)
        precondition(f.chat?.state == .failed && f.chat?.messages.count == 2 && f.today.checkIns.isEmpty)
        precondition(f.retry(now: t) != nil && f.chat?.state == .sending && f.chat?.messages.count == 2)
        f.receive(Data("oops".utf8), status: 500, for: f.chat!, now: t)
        precondition(f.chat?.state == .failed)
        precondition(f.grantFallbackPass(now: t))
        precondition(f.passes == [tg: t.addingTimeInterval(60)] && f.today.overrides == 1 && f.chat?.state == .passed)
        precondition(!f.canOverride(now: t.addingTimeInterval(119)) && f.canOverride(now: t.addingTimeInterval(120)))

        // Нет адреса в .env — то же, что недоступный сервер.
        let g = make()
        g.gateServer = { nil }
        var u = t0
        _ = blocked(g, &u, tg)
        g.draft = "по делу"
        g.send()
        precondition(g.chat?.state == .failed && g.draft.isEmpty && g.chat?.messages.count == 2, "\(g.draft)")
    }

    // Отдых: соцсети свободны, разговор закрыт, запоздавший ответ ничего не выдаёт.
    do {
        let f = make()
        var t = t0
        _ = blocked(f, &t, tg)
        _ = f.submit("по делу", now: t)
        let sent = f.chat!
        _ = f.setKind(.work, now: t)
        f.enterRest(now: t)
        precondition(f.chat == nil && !f.chatShown)
        f.receive(Data(#"{"reply":"ok","decision":"pass","minutes":5}"#.utf8), status: 200, for: sent, now: t)
        precondition(f.chat == nil && f.passes.isEmpty)
        _ = f.setKind(.distractor(tg), now: t)
        let rest = advance(f, &t, 120)
        precondition(!rest.contains(.showGate) && !rest.contains(.gateWaiting) && !rest.contains(.hideDesktop(tg)) && f.chat == nil, "\(rest)")
    }

    // Сайты: вкладка закрывается, Pass на YouTube не открывает LinkedIn.
    do {
        let f = make()
        var t = t0
        let events = blocked(f, &t, "site:youtube.com")
        precondition(events.contains(.closeFirefoxTab) && f.chat?.name == "YouTube", "\(events)")
        answer(f, "pass", 5, t)
        _ = f.setKind(.distractor("site:linkedin.com"), now: t)
        let other = advance(f, &t, 30)
        precondition(other.contains(.closeFirefoxTab) && f.chat?.name == "LinkedIn", "\(other)")
    }

    // Pass, Hold и история разговоров переживают перезапуск.
    do {
        let url = temp()
        let f = make(url)
        var t = t0
        _ = blocked(f, &t, tg)
        answer(f, "hold", 5, t)
        _ = f.setKind(.distractor(wa), now: t)
        _ = advance(f, &t, 1)
        answer(f, "pass", 30, t)
        let g = make(url)
        g.load()
        precondition(g.holds == f.holds && g.passes == f.passes && g.days == f.days
                     && g.days[FocusFeature.dayKey(t0)]?.checkIns.map(\.decision) == ["hold", "pass"], "\(g.holds) \(g.passes) \(g.days)")
    }
}
