import AppKit
import SwiftUI

/// Ответы на Google Форму из Firefox: текст страницы берётся через Accessibility (то же разрешение, что у «Раскладки»),
/// модель с reasoning отвечает на все вопросы, клик по строке копирует ответ.
@MainActor
final class FormFeature: ObservableObject, IslandFeature {
    let id = "form"
    let title = "Форма"
    let icon = "checklist"

    nonisolated static let model = "deepseek/deepseek-v4.1-flash"

    struct Answer: Equatable {
        let question: String
        let answer: String
    }

    @Published private(set) var answers: [Answer] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published private(set) var copied: Int?
    /// Строк прочитано со страницы в последний раз; nil — ещё не читали.
    @Published private(set) var lineCount: Int?

    /// Текст страницы, на который получены `answers`: та же страница — без нового запроса.
    private var answeredText = ""
    private var task: Task<Void, Never>?

    func start() {}
    func stop() { task?.cancel(); task = nil; isLoading = false }
    func makeView() -> AnyView { AnyView(FormView(feature: self)) }

    func read() {
        guard !isLoading else { return }
        isLoading = true
        lineCount = nil
        error = nil
        task = Task {
            do {
                let text = try await Task.detached { try Self.pageText() }.value
                lineCount = text.split(separator: "\n").count
                // Последний прочитанный текст — чтобы видеть, что именно ушло модели.
                try? text.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("BigIsland-form.txt"),
                                atomically: true, encoding: .utf8)
                if text != answeredText || answers.isEmpty {
                    let result = try await Self.ask(text)
                    guard !Task.isCancelled else { return }
                    answers = result
                    answeredText = text
                    copied = nil
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            isLoading = false
        }
    }

    func copy(_ index: Int) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answers[index].answer, forType: .string)
        copied = index
    }

    // MARK: - Чтение страницы

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Текст открытой вкладки Firefox: только поддерево `AXWebArea`, без вкладок и меню.
    /// Варианты ответа помечены `( )` (один) и `[ ]` (несколько), поля ввода — `[поле ввода]`.
    nonisolated static func pageText() throws -> String {
        guard AXIsProcessTrusted() else { throw Failure(errorDescription: "Нет доступа к Accessibility") }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "org.mozilla.firefox").first else {
            throw Failure(errorDescription: "Firefox не запущен")
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // Окно с фокусом, потом остальные окна, потом всё приложение. Firefox строит дерево страницы лениво,
        // на первый запрос может ответить пустым — вторая попытка через полсекунды.
        func webArea() -> AXUIElement? {
            let focused: AXUIElement? = attribute(root, kAXFocusedWindowAttribute)
            let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
            for element in [focused].compactMap({ $0 }) + windows + [root] {
                if let web = find(role: "AXWebArea", in: element) { return web }
            }
            return nil
        }
        guard let web = webArea() ?? { Thread.sleep(forTimeInterval: 0.5); return webArea() }() else {
            let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
            let focused: AXUIElement? = attribute(root, kAXFocusedWindowAttribute)
            let roles = (focused.flatMap { attribute($0, kAXChildrenAttribute) as [AXUIElement]? } ?? [])
                .compactMap { attribute($0, kAXRoleAttribute) as String? }
            throw Failure(errorDescription: "Не нашёл страницу в Firefox (окон: \(windows.count), "
                + "фокус: \(focused.flatMap { attribute($0, kAXTitleAttribute) as String? } ?? "нет"), "
                + "внутри: \(roles.joined(separator: " "))")
        }
        var lines: [String] = []
        var budget = 30_000 // ponytail: потолок узлов от бесконечных страниц; форме хватает с запасом
        func add(_ line: String) {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty, line != lines.last { lines.append(line) }
        }
        func walk(_ element: AXUIElement) {
            budget -= 1
            guard budget > 0 else { return }
            let role = attribute(element, kAXRoleAttribute) as String? ?? ""
            let label = attribute(element, kAXTitleAttribute) as String?
                ?? attribute(element, kAXDescriptionAttribute) as String? ?? ""
            switch role {
            case "AXStaticText": add(attribute(element, kAXValueAttribute) as String? ?? "")
            case "AXRadioButton": add("( ) " + label)
            case "AXCheckBox": add("[ ] " + label)
            case "AXTextField", "AXTextArea": add("[поле ввода] " + label)
            default: break
            }
            for child in attribute(element, kAXChildrenAttribute) as [AXUIElement]? ?? [] { walk(child) }
        }
        walk(web)
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { throw Failure(errorDescription: "Страница в Firefox пустая") }
        return text
    }

    private nonisolated static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private nonisolated static func find(role: String, in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if attribute(element, kAXRoleAttribute) as String? == role { return element }
        guard depth < 60 else { return nil }
        for child in attribute(element, kAXChildrenAttribute) as [AXUIElement]? ?? [] {
            if let found = find(role: role, in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    // MARK: - Модель

    nonisolated static let prompt = """
    Тебе дан текст страницы Google Формы с тестом. `( )` — вариант, где выбирается один ответ, \
    `[ ]` — вариант, где можно выбрать несколько, `[поле ввода]` — вопрос с текстовым ответом.
    Для каждого вопроса дай правильный ответ:
    - один вариант — точный текст этого варианта;
    - несколько вариантов — точные тексты всех правильных вариантов через запятую;
    - текстовый ответ — короткий готовый ответ на языке вопроса.
    Пропусти поля о человеке (имя, почта, группа и т. п.).
    Верни только JSON: {"answers": [{"q": "вопрос кратко, до 60 символов", "a": "ответ"}]}
    """

    nonisolated static func ask(_ page: String) async throws -> [Answer] {
        guard let key = OpenRouter.apiKey() else {
            throw Failure(errorDescription: "Нет ключа OpenRouter. Добавь строку OPENROUTER_API_KEY=… в ~/Library/Application Support/BigIsland/.env")
        }
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300 // reasoning high на длинной форме думает минуту и больше
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "reasoning": ["effort": "high"],
            "response_format": ["type": "json_object"],
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": page]],
        ] as [String: Any])
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let message = (json?["error"] as? [String: Any])?["message"] as? String
            throw Failure(errorDescription: message ?? "Ошибка сервера")
        }
        let message = ((json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])
        guard let content = message?["content"] as? String, let answers = parse(content) else {
            throw Failure(errorDescription: "Модель вернула непонятный ответ")
        }
        return answers
    }

    /// `{"answers": [{"q", "a"}]}`, в том числе внутри ```json …```; `a` может быть массивом (чекбоксы).
    nonisolated static func parse(_ content: String) -> [Answer]? {
        guard let start = content.firstIndex(of: "{"), let end = content.lastIndex(of: "}"),
              let json = try? JSONSerialization.jsonObject(with: Data(content[start...end].utf8)) as? [String: Any],
              let items = json["answers"] as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            let answer = (item["a"] as? String) ?? (item["a"] as? [String])?.joined(separator: ", ")
            guard let answer, !answer.isEmpty else { return nil }
            return Answer(question: item["q"] as? String ?? "", answer: answer)
        }
    }
}

func formSelfTest() {
    let parse = FormFeature.parse
    assert(parse(#"{"answers":[{"q":"2+2","a":"4"}]}"#) == [.init(question: "2+2", answer: "4")])
    assert(parse("```json\n{\"answers\":[{\"q\":\"Цвета\",\"a\":[\"Красный\",\"Синий\"]}]}\n```")
        == [.init(question: "Цвета", answer: "Красный, Синий")])
    assert(parse(#"{"answers":[{"q":"пусто","a":""}]}"#) == [])
    assert(parse("не json") == nil)
}

// MARK: - UI

struct FormView: View {
    @ObservedObject var feature: FormFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Статус на всю ширину: в нём и длинные ошибки с путём к ключу.
            Text(status)
                .font(.system(size: 12, weight: .semibold)).tracking(-0.12)
                .foregroundStyle(feature.isLoading ? Theme.accent : Theme.muted)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                PillButton(title: "Прочитать", icon: "doc.text.magnifyingglass", primary: true, action: feature.read)
                    .disabled(feature.isLoading)
                if feature.isLoading { ProgressView().controlSize(.small) }
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(feature.answers.enumerated()), id: \.offset) { index, item in
                        row(index, item)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private var status: String {
        if let error = feature.error { return error }
        if feature.isLoading { return feature.lineCount.map { "Прочитал \($0) строк, думаю…" } ?? "Читаю страницу…" }
        if feature.answers.isEmpty {
            return feature.lineCount.map { "Вопросов не нашёл (прочитал \($0) строк)" } ?? "Открой форму в Firefox и нажми «Прочитать»"
        }
        return "\(feature.answers.count) ответов · клик копирует"
    }

    private func row(_ index: Int, _ item: FormFeature.Answer) -> some View {
        Button { feature.copy(index) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.question)
                    .font(.system(size: 12)).tracking(-0.12)
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                Text(item.answer)
                    .font(.system(size: 14)).tracking(-0.224)
                    .foregroundStyle(feature.copied == index ? Theme.accent : Theme.text)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.line))
        }
        .buttonStyle(.plain)
        .help("Скопировать ответ")
    }
}
