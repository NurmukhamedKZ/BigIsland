import SwiftUI

struct FocusView: View {
    @ObservedObject var feature: FocusFeature
    @State private var showSettings = false
    /// Выбор, про что спросить Gatekeeper.
    @State private var asking = false
    /// Разговор открыт кнопкой: поле ввода готово сразу, без второго клика.
    @State private var typeNow = false

    var body: some View {
        VStack(spacing: 8) {
            // Ожидание старта — баннер над обычным экраном: статистика и настройки остаются доступны.
            if feature.pendingStart {
                StartBanner(feature: feature)
            }
            Group {
                if feature.chatShown, feature.chat != nil {
                    GateView(feature: feature, typeNow: typeNow)
                        .card()
                } else if asking {
                    AskPicker(feature: feature, onPick: ask) { asking = false }
                        .card()
                } else if showSettings {
                    SettingsScreen(feature: feature) { showSettings = false }
                        .card()
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        TodayPanel(feature: feature, onAsk: startAsk) { showSettings = true }
                            .card()
                            .frame(width: 276)
                        FocusCalendar(feature: feature)
                            .card()
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: feature.chatShown) { _, shown in
            if shown { asking = false } else { typeNow = false }
        }
    }

    /// Если выбирать не из чего, разговор открывается сразу.
    private func startAsk() {
        let targets = feature.settings.distractors
        if targets.count == 1 { ask(targets[0]) } else { asking = true }
    }

    private func ask(_ target: String) {
        asking = false
        feature.ask(about: target, now: Date())
        guard feature.chat?.state == .talking else { return }
        NSApp.currentEvent?.window?.makeKey() // клик по кнопке уже был: клавиатуру можно забрать
        typeNow = true
    }
}

/// Значок и имя приложения или сайта из списка отвлекающих.
private struct TargetLabel: View {
    let target: String

    var body: some View {
        let app = target.hasPrefix(FocusFeature.sitePrefix) ? nil
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: target)
        TargetIcon(image: app.map { NSWorkspace.shared.icon(forFile: $0.path) })
        Text(FocusFeature.targetName(target)).lineLimit(1)
    }
}

/// Нет значка приложения — это сайт.
private struct TargetIcon: View {
    let image: NSImage?

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().frame(width: 16, height: 16)
        } else {
            Image(systemName: "globe").font(.system(size: 12)).frame(width: 16)
        }
    }
}

/// Строка списка: капсула с содержимым.
private func item(@ViewBuilder _ content: () -> some View) -> some View {
    HStack(spacing: 6, content: content)
        .font(.system(size: 12)).tracking(-0.12)
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(Theme.line))
}

// MARK: - Спросить Gatekeeper самому

private struct AskPicker: View {
    @ObservedObject var feature: FocusFeature
    let onPick: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Закрыть")
                Text("Что нужно открыть?")
                    .font(.system(size: 17, weight: .semibold)).tracking(-0.374)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 0)
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 5) {
                    ForEach(feature.settings.distractors, id: \.self) { target in
                        Button { onPick(target) } label: {
                            item { TargetLabel(target: target); Spacer(minLength: 0) }
                        }
                        .buttonStyle(PressStyle())
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

/// Полоска прогресса. Свой Capsule: системный ProgressView в неактивном окне (панель не key) рисуется серым.
private struct ProgressBar: View {
    let value: Double
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(Theme.accent).frame(width: geo.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: height)
    }
}

// MARK: - Начало обучения (pending-гейт автостарта)

private struct StartBanner: View {
    @ObservedObject var feature: FocusFeature

    var body: some View {
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "приложение"
        HStack(spacing: 10) {
            Image(systemName: "play.circle.fill").font(.system(size: 17))
                .foregroundStyle(Theme.accent)
            Text("Начать обучение?")
                .font(.system(size: 14, weight: .semibold)).tracking(-0.224)
                .foregroundStyle(Theme.text)
            Text("\(app) · пока не нажмёшь, время не идёт")
                .font(.system(size: 12)).tracking(-0.12)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
            Spacer(minLength: 8)
            PillButton(title: "Начать", icon: "play.fill", primary: true, action: feature.confirmPendingStart)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 3)
        .surface(Capsule())
    }
}

// MARK: - Сегодня

private struct TodayPanel: View {
    @ObservedObject var feature: FocusFeature
    var onAsk: () -> Void
    var onSettings: () -> Void

    var body: some View {
        let now = feature.tickNow
        let today = feature.today
        let target = feature.settings.deepTargetSec
        let st = status(now: now)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(st.text)
                    .font(.system(size: 12, weight: .semibold)).tracking(-0.12)
                    .foregroundStyle(st.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onSettings) {
                    Image(systemName: "gearshape").font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help("Настройки Фокуса")
                .accessibilityLabel("Настройки Фокуса")
            }

            // Число, его цель и подпись — одним блоком.
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(clock(today.deep))
                    .font(.system(size: 42, weight: .light, design: .monospaced)).tracking(-3)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(Theme.text)
                Text("из \(hours(target))")
                    .font(.system(size: 12)).tracking(-0.12)
                    .foregroundStyle(Theme.muted)
            }
            ProgressBar(value: today.deep / max(target, 1))
            HStack(spacing: 6) {
                Text("Глубокая работа")
                    .font(.system(size: 12)).tracking(-0.12)
                    .foregroundStyle(Theme.muted)
                if feature.streakDays > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "flame.fill").font(.system(size: 10))
                        Text("\(feature.streakDays) дн.")
                            .font(.system(size: 12, weight: .semibold)).tracking(-0.12)
                    }
                    .foregroundStyle(Theme.accent)
                    .help("Серия дней с выполненной целью")
                }
                Spacer(minLength: 0)
                Text("соцсети \(duration(today.social))")
                    .font(.system(size: 12)).tracking(-0.12)
                    .foregroundStyle(Theme.faint)
            }

            // Ручной помодоро-секундомер: идущая учёба тоже копит глубокую работу.
            PomodoroStrip(feature: feature)

            if feature.firefoxWarning {
                Text("Не могу опознать вкладку Firefox")
                    .font(.system(size: 11)).tracking(-0.12)
                    .foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if !feature.pendingStart {
                    Text("блоков \(today.blocked) · пауз \(today.overrides)")
                        .font(.system(size: 11)).tracking(-0.12)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                // В отдыхе всё открыто, а с пустым списком спрашивать не о чем.
                if feature.phase != .rest, !feature.settings.distractors.isEmpty {
                    Button(action: onAsk) {
                        Label("Спросить", systemImage: "bubble.left.fill")
                            .font(.system(size: 11, weight: .semibold)).tracking(-0.12)
                            .foregroundStyle(Theme.text)
                            .fixedSize()
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .overlay(Capsule().strokeBorder(Theme.press, lineWidth: 1))
                    }
                    .buttonStyle(PressStyle())
                    .help("Спросить Gatekeeper, не дожидаясь блокировки")
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }

    /// Почему часы идут или стоят: одна строка, без догадок.
    private func status(now: Date) -> (text: String, color: Color) {
        if let pass = feature.passes.filter({ $0.value > now }).max(by: { $0.value < $1.value }) {
            return ("Открыт \(FocusFeature.targetName(pass.key)) · \(countdown(pass.value.timeIntervalSince(now)))", Theme.muted)
        }
        if feature.pendingStart { return ("Ждёт старта", Theme.accent) }
        if feature.phase == .rest { return ("Отдых · глубокая не считается", Theme.muted) }
        switch feature.kind {
        case .distractor: return (feature.graceEndsAt != nil ? "Отвлечение · скоро блок" : "Заблокировано", Theme.muted)
        case .unknown: return ("Firefox · вкладка не видна", Theme.muted)
        case .work:
            switch feature.phase {
            case .idle: return ("Не начато", Theme.muted)
            case .rest: return ("Отдых", Theme.muted)
            case .study:
                if feature.hidIdle > 120 { return ("Пауза · нет ввода", Theme.muted) }
                return ("Идёт глубокая работа", Theme.accent)
            }
        }
    }
}

// MARK: - Ручной секундомер (бывший Pomodoro)

private struct PomodoroStrip: View {
    @ObservedObject var feature: FocusFeature

    var body: some View {
        let phase = feature.phase
        let studying = phase == .study

        VStack(alignment: .leading, spacing: 5) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(phase == .idle ? "Сессия" : (studying ? "Учёба" : "Отдых"))
                        .font(.system(size: 11, weight: .semibold)).tracking(-0.12)
                        .foregroundStyle(studying ? Theme.accent : Theme.muted)
                    HStack(alignment: .lastTextBaseline, spacing: 5) {
                        Text(clock(feature.phaseClock))
                            .font(.system(size: 22, weight: .light, design: .monospaced)).tracking(-1)
                                .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(phase == .idle ? Theme.faint : Theme.text)
                        if phase == .rest {
                            Text("осталось")
                                .font(.system(size: 11)).tracking(-0.12)
                                .foregroundStyle(Theme.faint)
                                .fixedSize()
                        }
                    }
                }
                Spacer(minLength: 0)
                if studying {
                    PillButton(title: "Отдых", icon: "cup.and.saucer.fill", primary: false, action: feature.finishStudy)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    PillButton(title: "Учиться", icon: "play.fill", primary: true, action: feature.startStudy)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if phase != .idle {
                    Button(action: feature.endSession) {
                        Image(systemName: "stop.fill").font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .help("Закончить сессию")
                    .accessibilityLabel("Закончить сессию")
                }
            }
            if phase == .rest {
                ProgressBar(value: feature.phaseProgress, height: 3)
            }
        }
    }
}

// MARK: - Статус в шапке острова

struct FocusBadge: View {
    @ObservedObject var feature: FocusFeature

    var body: some View {
        HStack(spacing: 6) {
            if feature.phase != .idle {
                let studying = feature.phase == .study
                HStack(spacing: 4) {
                    Image(systemName: studying ? "book.fill" : "cup.and.saucer.fill").font(.system(size: 10))
                    Text(studying ? "Учёба" : "Отдых")
                    Text(clock(feature.phaseClock)).monospacedDigit()
                }
                .foregroundStyle(studying ? Theme.accent : Theme.muted)
            }
            HStack(spacing: 4) {
                if feature.firefoxWarning {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                        .foregroundStyle(Theme.accent)
                }
                Image(systemName: "shield.fill").font(.system(size: 10))
                Text(duration(feature.today.deep)).monospacedDigit()
            }
            .foregroundStyle(Theme.accent)
        }
        .font(.system(size: 12, weight: .semibold))
        .tracking(-0.12)
        .fixedSize()
    }
}

// MARK: - Плашка в правом верхнем углу экрана

/// Одна плашка на два режима: обратный отсчёт отдыха в фазе rest и grace
/// «имя приложения · время» перед блокировкой. Окно само прячется в updatePillWindow.
/// Последние 10 с grace плашка заливается белым: срочность без цвета.
struct TopPillView: View {
    @ObservedObject var feature: FocusFeature

    var body: some View {
        let graceLeft = feature.graceEndsAt.map { max(0, $0.timeIntervalSince(feature.tickNow)) } ?? 0
        let restLeft = feature.restEndsAt.map { max(0, $0.timeIntervalSince(feature.tickNow)) } ?? 0
        let showGrace = feature.phase != .rest && graceLeft > 0
        let urgent = showGrace && graceLeft <= 10
        HStack(spacing: 6) {
            if showGrace {
                Image(systemName: "shield.fill").font(.system(size: 13))
                Text(feature.graceTitle).font(.system(size: 14, weight: .semibold)).tracking(-0.224)
                Text(countdown(graceLeft)).font(.system(size: 14, weight: .semibold)).tracking(-0.224).monospacedDigit()
            } else {
                Image(systemName: "cup.and.saucer.fill").font(.system(size: 13))
                Text("Отдых").font(.system(size: 14, weight: .semibold)).tracking(-0.224)
                Text(countdown(restLeft)).font(.system(size: 14, weight: .semibold)).tracking(-0.224).monospacedDigit()
            }
        }
        .foregroundStyle(urgent ? Theme.onAccent : Theme.text)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Capsule().fill(urgent ? Theme.accent : Color.black.opacity(0.92)))
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
        .frame(width: 220, height: 40)
    }
}

// MARK: - Календарь месяца

private struct FocusCalendar: View {
    @ObservedObject var feature: FocusFeature
    @State private var month = Date()
    @State private var editing: Date?
    @State private var hours = ""
    @State private var minutes = ""
    @FocusState private var hoursFocused: Bool

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = .current
        return c
    }()
    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "LLLL"
        return f
    }()

    var body: some View {
        let cal = Self.calendar
        let first = cal.date(from: cal.dateComponents([.year, .month], from: month))!
        let gridStart = cal.date(from: cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: first))!
        let dates = (0..<42).map { cal.date(byAdding: .day, value: $0, to: gridStart)! }
        let monthWin = dates.filter { cal.isDate($0, equalTo: first, toGranularity: .month) }
            .filter { (feature.days[FocusFeature.dayKey($0, calendar: cal)]?.deep ?? 0) >= feature.settings.deepTargetSec }.count

        // Строка целиком из соседнего месяца не нужна: место уходит под двухстрочные ячейки.
        let rowCount = (0..<6).filter { r in
            (0..<7).contains { cal.isDate(dates[r * 7 + $0], equalTo: first, toGranularity: .month) }
        }.count

        VStack(spacing: 4) {
            if let editing {
                editor(editing)
            } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(Self.monthFormatter.string(from: first).capitalized) \(String(cal.component(.year, from: first)))")
                    .font(.system(size: 17, weight: .semibold)).tracking(-0.374)
                Text("дней в цели: \(monthWin)")
                    .font(.system(size: 12)).tracking(-0.12).foregroundStyle(Theme.faint)
                Spacer()
                navButton("chevron.left") { shift(-1) }
                Button { month = Date() } label: {
                    Text("Сегодня").font(.system(size: 12)).tracking(-0.12)
                        .foregroundStyle(Theme.accent)
                }.buttonStyle(PressStyle())
                navButton("chevron.right") { shift(1) }
            }
            }

            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                GridRow {
                    ForEach(["нед", "Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"], id: \.self) { name in
                        Text(name).font(.system(size: 10)).foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity)
                    }
                }
                Rectangle().fill(Theme.line).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                ForEach(0..<rowCount, id: \.self) { row in
                    GridRow {
                        let week = dates[row * 7]
                        Text(String(cal.component(.weekOfYear, from: week)))
                            .font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.faint)
                        ForEach(0..<7, id: \.self) { col in
                            dayCell(dates[row * 7 + col], month: first)
                        }
                    }
                }
            }
        }
        .foregroundStyle(Theme.text)
    }

    /// Ячейка: номер дня мелко сверху, время под ним. Три уровня: пусто / есть время / ≥ половины цели / цель.
    private func dayCell(_ date: Date, month: Date) -> some View {
        let cal = Self.calendar
        let seconds = feature.days[FocusFeature.dayKey(date, calendar: cal)]?.deep ?? 0
        let has = seconds >= 60
        let target = feature.settings.deepTargetSec
        let win = seconds >= target
        let half = seconds >= target / 2
        let isToday = cal.isDateInToday(date)
        let shape = RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
        let dayColor: Color = win ? Theme.onAccent.opacity(0.7) : (has ? Theme.muted : Theme.faint)
        let timeColor: Color = win ? Theme.onAccent : (half ? Theme.accent : Theme.muted)
        return VStack(spacing: 0) {
            Text(String(cal.component(.day, from: date)))
                .font(.system(size: has ? 10 : 11)).monospacedDigit()
                .foregroundStyle(dayColor)
            if has {
                Text(compact(seconds))
                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(timeColor)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 26)
        .background(shape.fill(win ? Theme.accent : (half ? Theme.line : .clear)))
        .overlay(shape.strokeBorder(isToday ? (win ? Theme.muted : Theme.accent) : .clear, lineWidth: 2))
        .overlay(shape.strokeBorder(editing.map { cal.isDate($0, inSameDayAs: date) } == true ? Theme.text : .clear, lineWidth: 1))
        .opacity(cal.isDate(date, equalTo: month, toGranularity: .month) ? 1 : 0.35)
        .contentShape(shape)
        .onTapGesture(count: 2) { beginEdit(date) }
        .help("Двойной клик — изменить время дня")
    }

    private func beginEdit(_ date: Date) {
        let m = Int(feature.days[FocusFeature.dayKey(date, calendar: Self.calendar)]?.deep ?? 0) / 60
        hours = String(m / 60)
        minutes = String(m % 60)
        editing = date
        NSApp.currentEvent?.window?.makeKey() // иначе клавиатура не дойдёт до панели
        hoursFocused = true
    }

    private func commit(_ date: Date) {
        let h = Int(hours.trimmingCharacters(in: .whitespaces)) ?? 0
        let m = Int(minutes.trimmingCharacters(in: .whitespaces)) ?? 0
        let seconds = TimeInterval(min(max(h * 60 + m, 0), 24 * 60) * 60)
        feature.setDeep(seconds, on: FocusFeature.dayKey(date, calendar: Self.calendar))
        editing = nil
    }

    private func editor(_ date: Date) -> some View {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "ru_RU")
        fmt.dateFormat = "d MMMM"
        return HStack(spacing: 6) {
            Text(fmt.string(from: date))
                .font(.system(size: 17, weight: .semibold)).tracking(-0.374)
            Spacer()
            field($hours, unit: "ч").focused($hoursFocused)
            field($minutes, unit: "м")
            navButton("checkmark") { commit(date) }
            navButton("xmark") { editing = nil }
        }
        .onExitCommand { editing = nil }
    }

    private func field(_ text: Binding<String>, unit: String) -> some View {
        HStack(spacing: 2) {
            TextField("0", text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                .multilineTextAlignment(.trailing).frame(width: 24)
                .onSubmit { if let editing { commit(editing) } }
            Text(unit).font(.system(size: 12)).tracking(-0.12).foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.line))
    }

    private func shift(_ months: Int) { month = Self.calendar.date(byAdding: .month, value: months, to: month)! }
    private func navButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent).frame(width: 22, height: 22)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(icon == "checkmark" ? "Сохранить" : (icon == "xmark" ? "Отмена" : (icon == "chevron.left" ? "Назад" : "Вперёд")))
    }
}

// MARK: - Настройки

private struct SettingsScreen: View {
    private enum Page: String, CaseIterable { case blocking = "Блокировка", gate = "Gatekeeper", general = "Общее" }
    private enum Field: Hashable { case site, name, goal, deepTarget }

    @ObservedObject var feature: FocusFeature
    var onBack: () -> Void
    @State private var page = Page.blocking
    /// Вместо списка показаны запущенные приложения.
    @State private var picking = false
    @State private var site = ""
    @State private var badSite = false
    @State private var targetText = ""
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Назад")
                Text("Настройки Фокуса")
                    .font(.system(size: 17, weight: .semibold)).tracking(-0.374)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                ForEach(Page.allCases, id: \.self) { p in
                    chip(p.rawValue, on: page == p) { page = p }
                }
            }
            switch page {
            case .blocking: blocking
            case .gate: gate
            case .general: general
            }
        }
        .onAppear { targetText = String(Int(feature.settings.deepTargetSec / 60)) }
        // Значение не должно теряться, если закрыть остров, не нажав Enter.
        .onChange(of: focus) { old, _ in if old == .deepTarget { commitTarget() } }
        .onDisappear(perform: commitTarget)
    }

    // MARK: Блокировка

    @ViewBuilder
    private var blocking: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: picking ? 4 : 2), spacing: 5) {
                if picking {
                    ForEach(runningApps, id: \.id) { app in
                        Button {
                            feature.addDistractor(app.id)
                            picking = false
                        } label: {
                            item { TargetIcon(image: app.icon); Text(app.name).lineLimit(1); Spacer(minLength: 0) }
                        }
                        .buttonStyle(PressStyle())
                    }
                } else {
                    ForEach(feature.settings.distractors, id: \.self) { row($0) }
                }
            }
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)

        HStack(spacing: 6) {
            chip(picking ? "Отмена" : "Приложение", icon: picking ? "xmark" : "plus", on: picking) { picking.toggle() }
            input("Адрес сайта, например reddit.com", text: $site, field: .site)
                .onSubmit(addSite)
                .onChange(of: site) { badSite = false }
            chip("Добавить сайт", icon: "plus", on: false, action: addSite)
        }
        note(badSite ? "Это не адрес сайта. Пример: reddit.com" : picking
             ? "Выбери из запущенных приложений"
             : "Добавляется сразу. Убрать можно только через час, до этого блокируется. Сайты блокируются в Firefox.")
    }

    private var runningApps: [(id: String, name: String, icon: NSImage?)] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleIdentifier.map { (id: $0, name: app.localizedName ?? $0, icon: app.icon) } }
            .filter { !feature.settings.distractors.contains($0.id) && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    private func row(_ target: String) -> some View {
        item {
            TargetLabel(target: target)
            Spacer(minLength: 0)
            if let removal = feature.settings.removals[target] {
                Text("уберётся через \(countdown(removal.timeIntervalSince(feature.tickNow)))")
                    .monospacedDigit().foregroundStyle(Theme.muted).fixedSize()
                textButton("Оставить") { feature.addDistractor(target) }
            } else {
                textButton("Убрать") { feature.removeDistractor(target, now: Date()) }
                    .help("Пропадёт из списка через час")
            }
        }
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).tracking(-0.12)
                .foregroundStyle(Theme.accent).fixedSize()
                .padding(.horizontal, 4)
        }
        .buttonStyle(PressStyle())
    }

    private func addSite() {
        if feature.addSite(site) { site = "" } else { badSite = !site.isEmpty }
    }

    // MARK: Gatekeeper

    @ViewBuilder
    private var gate: some View {
        let settings = feature.settings
        HStack(spacing: 6) {
            label("Твоё имя")
            input("Как к тебе обращаться", text: Binding(get: { feature.settings.userName }, set: { feature.setUserName($0) }),
                  field: .name)
        }
        HStack(spacing: 6) {
            label("Цель")
            input("Ради чего ты это блокируешь", text: Binding(get: { feature.settings.goal }, set: { feature.setGoal($0) }),
                  field: .goal)
        }
        HStack(spacing: 6) {
            label("Тон")
            ForEach(Gatekeeper.tones, id: \.id) { tone in
                chip(tone.name, on: settings.tone == tone.id) { feature.setTone(tone.id) }
            }
        }
        HStack(spacing: 6) {
            label("Строгость")
            ForEach(1...5, id: \.self) { level in
                chip("\(level)", on: settings.strictness == level) { feature.setStrictness(level, now: Date()) }
            }
            if let lowering = settings.lowering {
                Text("станет \(lowering.strictness) через \(countdown(lowering.at.timeIntervalSince(feature.tickNow)))")
                    .font(.system(size: 12)).tracking(-0.12).monospacedDigit()
                    .foregroundStyle(Theme.muted)
                textButton("Отменить") { feature.setStrictness(settings.strictness, now: Date()) }
            }
        }
        note("1 почти всегда пускает, 5 только по срочному. Строже можно сразу, мягче только через час. "
             + "Изменения действуют со следующей реплики.")
    }

    // MARK: Общее

    @ViewBuilder
    private var general: some View {
        HStack(spacing: 6) {
            label("Цель дня")
            input("300", text: $targetText, field: .deepTarget, width: 56)
                .onSubmit(commitTarget)
            note("минут")
            chip(feature.settings.soundEnabled ? "Звук" : "Без звука",
                 icon: feature.settings.soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                 on: feature.settings.soundEnabled) { feature.setSoundEnabled(!feature.settings.soundEnabled) }
        }
        Spacer(minLength: 0)
        // Необратимое действие — отдельно от обычных настроек.
        Rectangle().fill(Theme.line).frame(height: 1)
        HStack(spacing: 8) {
            label("Выход")
            HoldButton(title: "Удерживай 10 с — выйти из BigIsland", icon: "power", holdSeconds: 10, enabled: true, small: true) {
                feature.quitApp()
            }
            Spacer(minLength: 0)
        }
    }

    private func commitTarget() {
        if let v = Double(targetText.trimmingCharacters(in: .whitespaces)), v >= 1 {
            feature.setDeepTarget(minutes: min(v, 24 * 60))
        }
        targetText = String(Int(feature.settings.deepTargetSec / 60))
    }

    // MARK: Мелочи

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).tracking(-0.12)
            .foregroundStyle(Theme.faint)
            .frame(width: 64, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).tracking(-0.12)
            .foregroundStyle(Theme.faint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chip(_ title: String, icon: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 10)) }
                Text(title).font(.system(size: 12)).tracking(-0.12).lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(on ? Theme.text : Theme.muted)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(on ? Theme.line : .clear))
            .overlay(Capsule().strokeBorder(on ? .clear : Theme.line, lineWidth: 1))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func input(_ placeholder: String, text: Binding<String>, field: Field, width: CGFloat? = nil) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12)).tracking(-0.12)
            .focused($focus, equals: field)
            .padding(.horizontal, 9)
            .frame(width: width)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.line))
            // Вся плашка — зона клика, а не только строка текста.
            .contentShape(Rectangle())
            .onTapGesture {
                NSApp.currentEvent?.window?.makeKey() // иначе клавиатура не дойдёт до панели
                focus = field
            }
    }
}

// MARK: - Кнопка с удержанием

/// Нажатие и удержание `holdSeconds` — срабатывает. Отпустил раньше — просто сброс прогресса.
struct HoldButton: View {
    let title: String
    var icon: String? = nil
    let holdSeconds: TimeInterval
    let enabled: Bool
    var small = false
    let action: () -> Void

    @State private var pressStart: Date?
    @State private var fired = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.05)) { _ in
            GeometryReader { geo in
                let progress = progressNow
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(Theme.press)
                        .frame(width: max(0, geo.size.width * progress), alignment: .leading)
                        .opacity(enabled ? 1 : 0)
                    HStack(spacing: 6) {
                        if let icon { Image(systemName: icon).font(.system(size: small ? 10 : 12)) }
                        Text(title)
                            .font(.system(size: small ? 11 : 12, weight: .semibold)).tracking(-0.12)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .foregroundStyle(enabled ? Theme.text : Theme.faint)
                    .padding(.horizontal, 12).padding(.vertical, small ? 5 : 7)
                }
                .frame(width: geo.size.width, height: small ? 26 : 32)
                .clipShape(Capsule())
            }
            .frame(height: small ? 26 : 32)
            .frame(maxWidth: small ? 280 : .infinity)
            .opacity(enabled ? 1 : 0.45)
            .gesture(drag)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityHint("Нажмите и удерживайте")
            .accessibilityAddTraits(.isButton)
            // Неподвижно зажатая мышь не генерирует drag-событий: прогресс проверяем по таймеру.
            .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in checkHold() }
        }
    }

    private func checkHold() {
        if !fired, progressNow >= 1 {
            fired = true
            action()
        }
    }

    private var progressNow: Double {
        guard let pressStart, enabled, !fired else { return 0 }
        return min(1, Date().timeIntervalSince(pressStart) / max(holdSeconds, 0.1))
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                if pressStart == nil { pressStart = Date(); fired = false }
                checkHold()
            }
            .onEnded { _ in
                pressStart = nil
                fired = false
            }
    }
}

// MARK: - Форматирование

private func clock(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}

func countdown(_ seconds: TimeInterval) -> String { clock(seconds) }

/// «5 ч» для круглых часов, иначе «2ч 15м»
private func hours(_ seconds: TimeInterval) -> String {
    let m = Int(seconds) / 60
    return m >= 60 && m % 60 == 0 ? "\(m / 60) ч" : duration(seconds)
}

/// «2ч15м», «45м»
private func duration(_ seconds: TimeInterval) -> String {
    let m = Int(seconds) / 60
    return m >= 60 ? "\(m / 60)ч \(m % 60)м" : "\(m)м"
}

private func compact(_ seconds: TimeInterval) -> String {
    let m = Int(seconds) / 60
    return m >= 60 ? "\(m / 60)ч\(String(format: "%02d", m % 60))м" : "\(m)м"
}
