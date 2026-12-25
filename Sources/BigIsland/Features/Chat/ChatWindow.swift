import AppKit
import SwiftMath
import SwiftUI
import UniformTypeIdentifiers

/// Чат с DeepSeek в маленьком окне у курсора. Открывается и закрывается жестом «Чат» (по умолчанию касание 4 пальцами).
/// Окно только прячется, поэтому прокрутка и черновик остаются на месте.
/// История всех чатов — ~/Library/Application Support/BigIsland/chats.json; в запрос уходит весь текущий чат (контекст).
@MainActor
final class ChatWindow: ObservableObject {
    static let shared = ChatWindow()

    struct Message: Codable, Equatable {
        var role: String
        var content: String
        /// Имена файлов в `imageDir`; nil — без картинок (так же читается старая история).
        var images: [String]?
    }

    struct Chat: Codable, Identifiable {
        var id = UUID()
        var messages: [Message] = []
        var title: String {
            guard let first = messages.first else { return "Новый чат" }
            return first.content.isEmpty ? "Изображение" : String(first.content.prefix(40))
        }
    }

    private struct Store: Codable {
        var chats: [Chat]
        var current: UUID
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Новые сверху.
    @Published private(set) var chats: [Chat]
    @Published private(set) var current: UUID
    @Published var draft = ""
    /// Картинки к следующему сообщению (уже уменьшенный JPEG).
    @Published var attached: [Data] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    /// Растёт при каждом показе — поле ввода берёт фокус.
    @Published private(set) var shown = 0

    private var panel: NSPanel?
    private var task: Task<Void, Never>?
    /// Файл истории не прочитался и не отложился в сторону — не перезаписываем.
    private var canSave = true

    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("BigIsland/chats.json")
    nonisolated static let imageDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("BigIsland/chat-images")

    private init() {
        let first = Chat()
        chats = [first]
        current = first.id
        guard let data = try? Data(contentsOf: Self.file) else { return }
        if let store = try? JSONDecoder().decode(Store.self, from: data), !store.chats.isEmpty {
            chats = store.chats
            current = store.chats.contains { $0.id == store.current } ? store.current : store.chats[0].id
        } else {
            let broken = Self.file.deletingLastPathComponent()
                .appendingPathComponent("chats.broken-\(Int(Date().timeIntervalSince1970)).json")
            canSave = (try? FileManager.default.moveItem(at: Self.file, to: broken)) != nil
        }
    }

    private var index: Int { chats.firstIndex { $0.id == current } ?? 0 }
    var messages: [Message] { chats[index].messages }
    var title: String { chats[index].title }

    // MARK: - Окно

    func toggle() {
        let panel = panel ?? makePanel()
        if panel.isVisible { return panel.orderOut(nil) } // клавиатура сама вернётся прошлому приложению
        // Левый верхний угол — у курсора, но целиком на экране.
        let mouse = NSEvent.mouseLocation
        var frame = panel.frame
        frame.origin = NSPoint(x: mouse.x, y: mouse.y - frame.height)
        if let visible = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        shown += 1
    }

    private func makePanel() -> NSPanel {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 480),
                             styleMask: [.nonactivatingPanel, .resizable], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = FirstMouseHostingView(rootView: ChatView(chat: self))
        panel.onPaste = { [weak self] in self?.paste(.general) ?? false }
        self.panel = panel
        return panel
    }

    // MARK: - Чаты

    func newChat() {
        guard !messages.isEmpty else { return }
        let chat = Chat()
        chats.insert(chat, at: 0)
        current = chat.id
        error = nil
        save()
    }

    func select(_ id: UUID) {
        current = id
        error = nil
        save()
    }

    func delete(_ id: UUID) {
        guard !(isLoading && id == current) else { return }
        for name in chats.first(where: { $0.id == id })?.messages.flatMap({ $0.images ?? [] }) ?? [] {
            try? FileManager.default.removeItem(at: Self.imageDir.appendingPathComponent(name))
        }
        chats.removeAll { $0.id == id }
        if chats.isEmpty { chats = [Chat()] }
        if !chats.contains(where: { $0.id == current }) { current = chats[0].id }
        save()
    }

    // MARK: - Картинки

    /// false — в буфере не картинка, пусть вставляется как текст.
    private func paste(_ pasteboard: NSPasteboard) -> Bool {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]) as? [URL] ?? []
        if !files.isEmpty {
            files.compactMap { try? Data(contentsOf: $0) }.forEach(attach)
            return true
        }
        // Копия файла в Finder несёт ещё и его значок — это не картинка.
        guard pasteboard.types?.contains(.fileURL) != true,
              let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else { return false }
        attach(data)
        return true
    }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data { Task { @MainActor in ChatWindow.shared.attach(data) } }
                }
            } else {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url, let data = try? Data(contentsOf: url) { Task { @MainActor in ChatWindow.shared.attach(data) } }
                }
            }
        }
        return true
    }

    /// Не картинка — молча пропускается.
    private func attach(_ data: Data) {
        Task {
            if let jpeg = await Task.detached(operation: { Self.jpeg(data) }).value { attached.append(jpeg) }
        }
    }

    /// Длинная сторона не больше 2048 px, прозрачность — на белом.
    nonisolated static func jpeg(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.85,
            kCGImageDestinationBackgroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    private static func store(_ jpeg: Data) throws -> String {
        let name = "\(UUID().uuidString).jpg"
        try FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)
        try jpeg.write(to: imageDir.appendingPathComponent(name), options: .atomic)
        return name
    }

    /// Сообщение в формате API: с картинками `content` — массив частей.
    nonisolated static func payload(_ message: Message) -> [String: Any] {
        guard let names = message.images, !names.isEmpty else { return ["role": message.role, "content": message.content] }
        var parts: [[String: Any]] = message.content.isEmpty ? [] : [["type": "text", "text": message.content]]
        for name in names {
            guard let data = try? Data(contentsOf: imageDir.appendingPathComponent(name)) else { continue }
            parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(data.base64EncodedString())"]])
        }
        return ["role": message.role, "content": parts]
    }

    // MARK: - Отправка

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attached.isEmpty, !isLoading else { return }
        let images: [String]
        do {
            images = try attached.map(Self.store)
        } catch {
            self.error = error.localizedDescription
            return
        }
        draft = ""
        attached = []
        error = nil
        let id = current
        chats[index].messages.append(Message(role: "user", content: text, images: images.isEmpty ? nil : images))
        let history = chats[index].messages
        chats[index].messages.append(Message(role: "assistant", content: ""))
        isLoading = true
        save()
        task = Task {
            do {
                try await stream(history, into: id)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            // Ответ, не успевший начаться, не храним.
            if let i = chats.firstIndex(where: { $0.id == id }), chats[i].messages.last?.content.isEmpty == true {
                chats[i].messages.removeLast()
            }
            isLoading = false
            save()
        }
    }

    /// Остановить ответ; уже пришедший текст остаётся.
    func cancel() { task?.cancel() }

    // ponytail: вся история переписывается после каждого сообщения; разбить по файлам, если дорастёт до мегабайтов.
    private func save() {
        guard canSave, let data = try? JSONEncoder().encode(Store(chats: chats, current: current)) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: .atomic)
    }

    // MARK: - Модель

    /// Формат разбора задач выбран пользователем. Окно рисует только строчный Markdown и LaTeX — отсюда запреты.
    nonisolated static let instructions = #"""
    Reply in the language of the user's message; if there is only an image, in the language of the text in it.

    When asked to solve a problem or a quiz question (math, statistics, science and the like), use this structure, \
    with the labels translated into the reply language:

    **Formulas used**
    every formula the solutions need, one per line

    **In simple words:** what is being asked and the idea of the solution, for a beginner, without jargon \
    or with each term explained.

    **Solution 1**
    numbered steps with the numbers substituted, one small action per step

    **Answer:** the final answer

    **To repeat it:** the recipe for a similar problem in one or two lines

    **Solution 2**
    a genuinely different way (another method, by hand instead of a calculator function, or an independent check), \
    also in numbered steps. If it is only approximate, say so and give the difference. If no honest second way \
    exists, say that instead of repeating the first.

    For several questions, do this for each one in order. For anything that is not a problem to solve, answer normally.

    Formatting: no # headings, no tables, no code blocks. Write math as LaTeX: $...$ inside a line, $$...$$ on its \
    own line. Keep words in other alphabets outside formulas. Never put a formula inside **bold**.
    """#

    private func stream(_ history: [Message], into id: UUID) async throws {
        guard let key = OpenRouter.apiKey() else {
            throw Failure(errorDescription: "Нет ключа OpenRouter. Добавь строку OPENROUTER_API_KEY=… в ~/Library/Application Support/BigIsland/.env")
        }
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300 // reasoning high может долго молчать перед ответом
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "deepseek/deepseek-v4.1-flash",
            "reasoning": ["effort": "high"],
            "stream": true,
            "messages": [["role": "system", "content": Self.instructions]] + history.map(Self.payload),
        ] as [String: Any])
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            var body = ""
            for try await line in bytes.lines { body += line }
            let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
            throw Failure(errorDescription: (json?["error"] as? [String: Any])?["message"] as? String ?? "Ошибка сервера")
        }
        for try await line in bytes.lines {
            guard let delta = try Self.delta(line), !delta.isEmpty,
                  let i = chats.firstIndex(where: { $0.id == id }) else { continue }
            chats[i].messages[chats[i].messages.count - 1].content += delta
        }
    }

    /// Кусок ответа из строки SSE (`data: {…}`); комментарии, `[DONE]` и рассуждения — nil.
    nonisolated static func delta(_ line: String) throws -> String? {
        guard line.hasPrefix("data: "),
              let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any] {
            throw Failure(errorDescription: error["message"] as? String ?? "Ошибка сервера")
        }
        return ((json["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String
    }
}

func chatSelfTest() {
    let delta = { try? ChatWindow.delta($0) }
    precondition(delta(#"data: {"choices":[{"delta":{"content":"При"}}]}"#) == "При")
    precondition(delta(#"data: {"choices":[{"delta":{"reasoning":"хм"}}]}"#) == .some(nil))
    precondition(delta(": OPENROUTER PROCESSING") == .some(nil))
    precondition(delta("data: [DONE]") == .some(nil))
    precondition((try? ChatWindow.delta(#"data: {"error":{"message":"нет денег"}}"#)) == nil) // бросает

    // Старая история без картинок читается.
    let old = try? JSONDecoder().decode(ChatWindow.Message.self, from: Data(#"{"role":"user","content":"a"}"#.utf8))
    precondition(old?.content == "a" && old?.images == nil)
    precondition(ChatWindow.payload(old!)["content"] as? String == "a")
    let parts = ChatWindow.payload(.init(role: "user", content: "что тут?", images: ["нет-такого.jpg"]))["content"] as? [[String: Any]]
    precondition(parts?.count == 1 && parts?[0]["type"] as? String == "text")

    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let jpeg = ChatWindow.jpeg(bitmap.representation(using: .png, properties: [:])!)
    precondition(jpeg.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 2048)
    precondition(ChatWindow.jpeg(Data("не картинка".utf8)) == nil)
}

// MARK: - UI

struct ChatView: View {
    @ObservedObject var chat: ChatWindow
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(chat.messages.enumerated()), id: \.offset) { _, message in bubble(message) }
                        // Пока ответ пуст, спиннер стоит на его месте; дальше — под растущим текстом.
                        if chat.isLoading, chat.messages.last?.content.isEmpty == false { spinner }
                        Color.clear.frame(height: 1).id("end")
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: chat.messages.last?.content) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.current) { proxy.scrollTo("end", anchor: .bottom) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            if let error = chat.error {
                Text(error)
                    .caption()
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !chat.attached.isEmpty { attachments }
            input
        }
        .padding(16)
        .frame(minWidth: 280, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .foregroundStyle(Theme.text)
        .background(Haze())
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
        .onDrop(of: [.image, .fileURL], isTargeted: nil, perform: chat.drop)
        .onAppear { focused = true }
        .onChange(of: chat.shown) { focused = true }
    }

    private var spinner: some View {
        ProgressView().controlSize(.small).tint(Theme.muted).accessibilityLabel("Жду ответа")
    }

    /// Как верхняя строка Check In: круглые кнопки по краям, подпись по центру.
    private var header: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(chat.chats) { item in
                    Button(item.title) { chat.select(item.id) }
                }
                Divider()
                Button("Удалить этот чат", role: .destructive) { chat.delete(chat.current) }
            } label: {
                Image(systemName: "list.bullet")
            }
            .menuStyle(.button)
            .buttonStyle(RoundButtonStyle(size: 40))
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Чаты")
            .accessibilityLabel("Чаты")
            Text(chat.title)
                .caption()
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            Button(action: chat.newChat) { Image(systemName: "square.and.pencil") }
                .buttonStyle(RoundButtonStyle(size: 40))
                .help("Новый чат")
                .accessibilityLabel("Новый чат")
        }
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(chat.attached.enumerated()), id: \.offset) { index, data in
                    Button { chat.attached.remove(at: index) } label: {
                        Image(nsImage: NSImage(data: data) ?? NSImage())
                            .resizable().scaledToFill()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 12))
                                    .foregroundStyle(.white, .black).padding(2)
                            }
                    }
                    .buttonStyle(PressStyle())
                    .help("Убрать")
                }
            }
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Сообщение", text: $chat.draft, prompt: Text("Сообщение").foregroundStyle(Theme.muted), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit(chat.send)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .frame(minHeight: 40)
                // Одна строка — капсула, несколько — скруглённое поле.
                .surface(RoundedRectangle(cornerRadius: 20, style: .continuous))
            Button(action: chat.isLoading ? chat.cancel : chat.send) {
                Image(systemName: chat.isLoading ? "stop.fill" : "arrow.up")
            }
            .buttonStyle(RoundButtonStyle(size: 40))
            .disabled(!chat.isLoading && chat.attached.isEmpty && chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(chat.isLoading ? "Остановить" : "Отправить")
        }
    }

    /// Реплика человека — пузырь, ответ — текст без пузыря, как в Check In.
    @ViewBuilder
    private func bubble(_ message: ChatWindow.Message) -> some View {
        let user = message.role == "user"
        let parts = VStack(alignment: user ? .trailing : .leading, spacing: 8) {
            ForEach(message.images ?? [], id: \.self) { name in
                if let image = Self.image(name) {
                    Image(nsImage: image)
                        .resizable().scaledToFit()
                        .frame(maxWidth: 200, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                }
            }
            if !message.content.isEmpty {
                Self.content(message.content)
            } else if !user {
                spinner
            }
        }
        .font(.system(size: 17))
        .textSelection(.enabled)

        if user {
            parts.userBubble()
        } else {
            parts.lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Чтобы не читать файл на каждый токен ответа.
    private static let images = NSCache<NSString, NSImage>()

    private static func image(_ name: String) -> NSImage? {
        if let cached = images.object(forKey: name as NSString) { return cached }
        guard let image = NSImage(contentsOf: ChatWindow.imageDir.appendingPathComponent(name)) else { return nil }
        images.setObject(image, forKey: name as NSString)
        return image
    }

    /// Абзацы с формулами в строке; формула `$$…$$` / `\[…\]` — отдельной строкой по центру.
    @ViewBuilder
    private static func content(_ text: String) -> some View {
        let pieces = Math.pieces(text)
        if pieces.count == 1, case .text = pieces[0] {
            Text(markdown(text))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(Math.blocks(pieces).enumerated()), id: \.offset) { _, block in
                    if block.count == 1, case let .math(latex, true) = block[0], let math = Math.render(latex, display: true) {
                        // Не влезает в ширину окна — уменьшается целиком.
                        ViewThatFits(in: .horizontal) {
                            Image(nsImage: math.image)
                            Image(nsImage: math.image).resizable().scaledToFit()
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        paragraph(block)
                    }
                }
            }
        }
    }

    private static func paragraph(_ pieces: [Math.Piece]) -> Text {
        pieces.reduce(Text("")) { text, piece in
            switch piece {
            case let .text(string):
                return Text("\(text)\(Text(markdown(string)))")
            case let .math(latex, display):
                guard let math = Math.render(latex, display: false) else {
                    return Text("\(text)\(display ? "$$\(latex)$$" : "$\(latex)$")") // не разобралась — как есть
                }
                return Text("\(text)\(Text(Image(nsImage: math.image)).baselineOffset(-math.descent))")
            }
        }
    }

    /// Жирный, курсив, `код`, ссылки; переносы строк сохраняются. Заголовки и таблицы — как есть.
    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// LaTeX в ответах: поиск формул в тексте и отрисовка через SwiftMath.
enum Math {
    enum Piece: Equatable {
        case text(String)
        case math(String, display: Bool)
    }

    /// Текст и формулы: `$$…$$`, `\[…\]` — отдельной строкой; `\(…\)`, `$…$` — в строке.
    /// `$` — формула, только если внутри без пробелов по краям и переносов, а после нет цифры: «$5 и $10» — текст.
    /// Внутри `кода` формулы не ищутся.
    static func pieces(_ string: String) -> [Piece] {
        let chars = Array(string)
        var result: [Piece] = []
        var text = ""
        func starts(_ token: String, at index: Int) -> Bool {
            let token = Array(token)
            return index + token.count <= chars.count && Array(chars[index..<index + token.count]) == token
        }
        func find(_ token: String, from index: Int) -> Int? {
            (index..<max(index, chars.count)).first { starts(token, at: $0) }
        }
        var index = 0
        scan: while index < chars.count {
            if chars[index] == "`", let end = find("`", from: index + 1) {
                text += String(chars[index...end])
                index = end + 1
                continue
            }
            for (open, close, display) in [("$$", "$$", true), ("\\[", "\\]", true), ("\\(", "\\)", false), ("$", "$", false)] {
                guard starts(open, at: index), let end = find(close, from: index + open.count) else { continue }
                let body = String(chars[index + open.count..<end])
                if open == "$" {
                    guard let first = body.first, let last = body.last, !first.isWhitespace, !last.isWhitespace,
                          !body.contains("\n"), !(end + 1 < chars.count && chars[end + 1].isNumber) else { continue }
                }
                let latex = body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !latex.isEmpty else { continue }
                if !text.isEmpty { result.append(.text(text)) }
                text = ""
                result.append(.math(latex, display: display))
                index = end + close.count
                continue scan
            }
            text.append(chars[index])
            index += 1
        }
        if !text.isEmpty { result.append(.text(text)) }
        return result
    }

    /// Абзацы: формула отдельной строкой — свой блок, переносы вокруг неё убираются.
    static func blocks(_ pieces: [Piece]) -> [[Piece]] {
        var blocks: [[Piece]] = [[]]
        for piece in pieces {
            switch piece {
            case .math(_, true):
                blocks.append([piece])
                blocks.append([])
            case let .text(string):
                let trimmed = blocks[blocks.count - 1].isEmpty ? String(string.drop { $0.isNewline }) : string
                if !trimmed.isEmpty { blocks[blocks.count - 1].append(.text(trimmed)) }
            default:
                blocks[blocks.count - 1].append(piece)
            }
        }
        // Хвостовые переносы перед формулой.
        return blocks.compactMap { block in
            var block = block
            if case let .text(string)? = block.last {
                let trimmed = String(string.reversed().drop { $0.isNewline }.reversed())
                block[block.count - 1] = .text(trimmed)
                if trimmed.isEmpty { block.removeLast() }
            }
            return block.isEmpty ? nil : block
        }
    }

    struct Rendered {
        let image: NSImage
        let descent: CGFloat
    }

    // ponytail: кэш без вытеснения — формулы маленькие, а при стриминге каждая перерисовывается на каждом токене.
    @MainActor private static var cache: [String: Rendered?] = [:]

    /// nil — SwiftMath не разобрала формулу.
    @MainActor static func render(_ latex: String, display: Bool) -> Rendered? {
        let key = "\(display)|\(latex)"
        if let cached = cache[key] { return cached }
        var image = MathImage(latex: latex, fontSize: display ? 20 : 17, textColor: .white,
                              labelMode: display ? .display : .text, textAlignment: .left)
        let (error, result, layout) = image.asImage()
        let rendered = error == nil ? result.map { Rendered(image: $0, descent: layout?.descent ?? 0) } : nil
        cache[key] = rendered
        return rendered
    }
}

func mathSelfTest() {
    let p = Math.pieces
    precondition(p("Площадь $S = \\pi r^2$ круга") == [.text("Площадь "), .math("S = \\pi r^2", display: false), .text(" круга")])
    precondition(p("\\(x\\) и \\[\\frac{a}{b}\\]") == [.math("x", display: false), .text(" и "), .math("\\frac{a}{b}", display: true)])
    precondition(p("$$\nE=mc^2\n$$") == [.math("E=mc^2", display: true)])
    precondition(p("от $5 до $10") == [.text("от $5 до $10")])
    precondition(p("цена $ 5 $") == [.text("цена $ 5 $")])
    precondition(p("`echo $HOME$` и $x$") == [.text("`echo $HOME$` и "), .math("x", display: false)])
    precondition(p("пишется $x^") == [.text("пишется $x^")]) // ещё не дописана при стриминге
    precondition(Math.blocks(p("Итак:\n$$x=1$$\nГотово")) == [[.text("Итак:")], [.math("x=1", display: true)], [.text("Готово")]])
    MainActor.assumeIsolated {
        precondition(Math.render("\\frac{1}{2}", display: true) != nil)
        precondition(Math.render("\\frac{1}{", display: false) == nil)
    }
}
