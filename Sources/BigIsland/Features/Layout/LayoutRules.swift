import AppKit
import Carbon

/// Нажатие клавиши: код + Shift/Caps. Слово храним нажатиями, а не буквами — так его можно прочитать в любой раскладке.
struct Key: Equatable {
    let code: UInt16
    var shift = false
    var caps = false
}

/// Раскладка клавиатуры из системного списка (`TISInputSource`).
struct KeyLayout {
    let source: TISInputSource
    let id: String
    let lang: String

    init?(_ source: TISInputSource) {
        guard let id: String = Self.property(source, kTISPropertyInputSourceID),
              let lang = (Self.property(source, kTISPropertyInputSourceLanguages) as [String]?)?.first else { return nil }
        self.source = source
        self.id = id
        self.lang = lang
    }

    /// Что эти нажатия напечатают в этой раскладке.
    func translate(_ keys: [Key]) -> String {
        guard let data: CFData = Self.property(source, kTISPropertyUnicodeKeyLayoutData) else { return "" }
        let keyboard = unsafeBitCast(CFDataGetBytePtr(data), to: UnsafePointer<UCKeyboardLayout>.self)
        var result = ""
        for key in keys {
            var dead: UInt32 = 0, length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let mods = UInt32(((key.shift ? shiftKey : 0) | (key.caps ? alphaLock : 0)) >> 8)
            UCKeyTranslate(keyboard, key.code, UInt16(kUCKeyActionDown), mods, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
            result += String(utf16CodeUnits: chars, count: length)
        }
        return result
    }

    func select() { TISSelectInputSource(source) }

    /// Включённые раскладки (`all: true` — все установленные в системе, для selftest).
    static func list(all: Bool = false) -> [KeyLayout] {
        let filter = [kTISPropertyInputSourceType: kTISTypeKeyboardLayout] as CFDictionary
        let sources = TISCreateInputSourceList(filter, all).takeRetainedValue() as? [TISInputSource] ?? []
        return sources.compactMap(KeyLayout.init)
    }

    static var current: KeyLayout? { KeyLayout(TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()) }

    private static func property<T>(_ source: TISInputSource, _ key: CFString) -> T? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? T
    }
}

/// Решение «набрано не в той раскладке?». Идеи из открытых переключателей (layout-switcher, RuSwitcher, KeySwitcher):
/// слово — это нажатия; меняем, только если как набрано — не слово, а в другой раскладке — слово системного словаря.
/// Словарь не знает ни того, ни другого (жаргон, формы: «ltdjgcjd» — «девопсов») — решает статистика троек букв.
/// Двухбуквенные — только по списку частых (словарь на двух буквах врёт). Одиночные — «z» → «я», «d» → «в», но не в коде.
@MainActor
enum LayoutRules {
    /// `code` — строгий режим (редакторы и терминалы): английское не превращаем в русское,
    /// если это похоже на код — знаки внутри, camelCase, короче 3 букв.
    static func shouldSwitch(typed: String, meant: String, from: String, to: String,
                             code: Bool = false, exceptions: Set<String> = []) -> Bool {
        let word = core(typed), other = core(meant)
        if word.count == 1, other.count == 1, word == typed, !code {
            let (w, o) = (word.lowercased(), other.lowercased())
            return oneLetterWords[from]?.contains(w) != true && oneLetterWords[to]?.contains(o) == true
                && !exceptions.contains(w) && !exceptions.contains(o)
        }
        // «СДФГВУюьв» → «CLAUDE.md»: в русской раскладке точка — это «ю», `@` — это `"`, поэтому в кириллице
        // имя файла и почта — одно слово. Термины с цифрами («у2у» → «e2e») — только по списку: проверщик пропускает любое слово с цифрой.
        if to == "en", isFileName(other) || isEmail(other) || other.contains(where: \.isNumber) && knownWords[to]?.contains(other.lowercased()) == true,
           !isWord(word, lang: from),
           !exceptions.contains(word.lowercased()), !exceptions.contains(other.lowercased()) {
            return true
        }
        // «СУЩ» → «CEO»: русское прочтение — слово («сущ.»), но капсом это аббревиатура; строчное «сущ» не трогаем.
        if to == "en", word.count == 3, word == word.uppercased(), word != word.lowercased(),
           capsAbbreviations.contains(other.lowercased()),
           !exceptions.contains(word.lowercased()), !exceptions.contains(other.lowercased()) {
            return true
        }
        // «фккфн_тгь» → «array_num»: кириллицу через `_` по-русски не пишут, это идентификатор — словарь не спрашиваем
        // («мфд_шв» → «val_id»). Остаётся только то, где каждая часть — русское слово («имя_файла»).
        if to == "en", other.range(of: #"^[A-Za-z][A-Za-z0-9]*(_[A-Za-z0-9]+)+$"#, options: .regularExpression) != nil,
           !word.split(separator: "_").allSatisfy({ isWord(String($0), lang: from) }),
           !exceptions.contains(word.lowercased()), !exceptions.contains(other.lowercased()) {
            return true
        }
        guard word.count >= 2, other.count >= 2, other.allSatisfy(\.isLetter),
              !exceptions.contains(word.lowercased()), !exceptions.contains(other.lowercased()) else { return false }
        // Набирали латиницей код: `a.b`, `x[i]`, `getUser`, `fn` — не наше дело.
        if code, from == "en", word != typed || word.count < 3 || !word.allSatisfy(\.isLetter) || isCamel(word) {
            return false
        }
        // «tot» → «еще»: «tot» есть в английском словаре, но обычно это «еще» не в той раскладке.
        if from == "en", to == "ru", forcedEnToRu[word.lowercased()] == other.lowercased() {
            return true
        }
        // «,fu» — это «баг»: в английской раскладке `,` — русская «б», так что со знаками внутри это не слово.
        guard !(word.allSatisfy(\.isLetter) && isWord(word, lang: from)) else { return false }
        if isWord(other, lang: to) { return true }
        // Латиницу в коде по статистике не трогаем: идентификаторы бывают какие угодно.
        guard !(code && from == "en"), word.count >= 4, word.allSatisfy(\.isLetter),
              let odd = strangeness(word, lang: from), let usual = strangeness(other, lang: to) else { return false }
        // Порог подобран на 20 тыс. слов и 4 тыс. идентификаторов из кода: 0 ложных, ловит ~70% (40 → ~0.7, 30 → ~0.88 и 1 ложное).
        return odd - usual > 40
    }

    /// Средняя цена троек букв: у настоящих слов 60–100, у набранных не в той раскладке 130+. nil — нет таблицы.
    static func strangeness(_ word: String, lang: String) -> Double? {
        guard let (unseen, table) = trigrams[lang] else { return nil }
        let padded = Array("^^" + word.lowercased().replacingOccurrences(of: "ё", with: "е") + "$")
        let costs = (0..<padded.count - 2).map { table[String(padded[$0..<$0 + 3])] ?? unseen }
        return costs.reduce(0, +) / Double(costs.count)
    }

    /// Разбирается один раз, при первом слове (~14 тыс. троек).
    private static let trigrams: [String: (Double, [String: Double])] = layoutTrigrams.mapValues { entry in
        (entry.unseen, Dictionary(entry.table.split(whereSeparator: \.isWhitespace).map {
            (String($0.prefix(3)), Double($0.dropFirst(3))!)
        }, uniquingKeysWith: { a, _ in a }))
    }

    /// Короткое слово, оставленное как есть, но в другой раскладке — тоже слово: «b» → «и», «z» → «я».
    /// Само по себе ничего не доказывает; чиним, только когда следующее слово переключили.
    static func isMistypedShort(_ keys: [Key], from: KeyLayout, to: KeyLayout) -> Bool {
        let typed = from.translate(keys).lowercased(), meant = to.translate(keys).lowercased()
        if keys.count == 1 {
            return oneLetterWords[from.lang]?.contains(typed) != true && oneLetterWords[to.lang]?.contains(meant) == true
        }
        return core(meant) == meant && meant.count >= 2 && isWord(meant, lang: to.lang)
    }

    private static let oneLetterWords: [String: Set<String>] = [
        "ru": ["я", "в", "с", "к", "о", "у", "а", "и"],
        "en": ["a", "i"],
    ]

    static func isWord(_ text: String, lang: String) -> Bool {
        // «хмммм», «дааааа»: растянутое слово — три и больше одинаковых букв подряд сжимаем до двух и до одной.
        // Сам растянутый вариант проверщику не даём: он пропускает «vvvvvv».
        if text.range(of: stretched, options: .regularExpression) != nil {
            return ["$1$1", "$1"].contains {
                let short = text.replacingOccurrences(of: stretched, with: $0, options: .regularExpression)
                return short.count >= 2 && isWord(short, lang: lang)
            }
        }
        // Проверщик пропускает всё капсом («GHBDTN»), поэтому проверяем в нижнем регистре.
        let word = text == text.uppercased() ? text.lowercased() : text
        let lower = word.lowercased()
        if word.count == 2 { return shortWords[lang]?.contains(lower) == true }
        if knownWords[lang]?.contains(lower) == true { return true }
        guard NSSpellChecker.shared.availableLanguages.contains(where: { $0 == lang || $0.hasPrefix(lang + "_") })
        else { return false }
        return NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: lang, wrap: false,
                                                   inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    private static let stretched = #"(\p{L})\1{2,}"#

    /// «привет,» → «привет»: знаки по краям — не часть слова.
    static func core(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.letters.inverted)
    }

    /// «block.pdf», «CLAUDE.md», «app.test.ts»: имя из букв/цифр/`_-.` и известное расширение (≥ 2 букв — «плюс» ≠ «gk.c»).
    private static func isFileName(_ text: String) -> Bool {
        guard let dot = text.lastIndex(of: "."), fileExtensions.contains(text[text.index(after: dot)...].lowercased())
        else { return false }
        let name = text[..<dot]
        return name.contains(where: \.isLetter) && name.allSatisfy { $0.isLetter || $0.isNumber || "_-.".contains($0) }
    }

    /// «nurekeashekei@gmail.com»: `имя@домен.зона`, зона — ≥ 2 букв.
    private static func isEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              parts[0].allSatisfy({ $0.isLetter || $0.isNumber || "._-+".contains($0) }) else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
            && labels.last!.count >= 2 && labels.last!.allSatisfy(\.isLetter)
    }

    private static let fileExtensions = Set("""
        md txt pdf png jpg jpeg gif svg webp heic mov mp3 mp4 wav zip tar gz dmg app plist json yaml yml toml xml csv
        html css js ts tsx jsx py swift go rs rb java kt sh zsh env lock log sql doc docx xls xlsx ppt pptx ipynb
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func isCamel(_ word: String) -> Bool {
        word.dropFirst().contains { $0.isUppercase } && word != word.uppercased()
    }

    /// Аббревиатуры, чьё русское прочтение — слово: переключаем только если набрано капсом.
    private static let capsAbbreviations: Set<String> = ["ceo", "ctr"]

    /// Слова из английского словаря, которые при наборе латиницей переключаем на русское прочтение.
    private static let forcedEnToRu: [String: String] = ["tot": "еще"]

    // ponytail: короткие слова и термины — ручные списки; расширять, когда что-то конкретное не переключается.
    private static let shortWords: [String: Set<String>] = [
        "ru": ["не", "на", "то", "по", "но", "за", "из", "от", "до", "он", "же", "мы", "вы", "ты", "да", "ну", "уж", "ок",
               "ли", "бы", "её", "их", "ей", "им", "ко", "со", "во", "об", "че", "хм"],
        "en": ["to", "of", "in", "it", "is", "be", "as", "at", "so", "we", "he", "by", "or", "on", "do", "if", "me",
               "my", "up", "an", "go", "no", "us", "am", "hi", "ok",
               "cd", "ls", "rm", "mv", "cp", "ps", "pr", "ci",
               "ui", "ux", "qa", "hr", "ai"], // аббревиатуры: «ЬКК» → «MRR»; команды терминала: «св ..» → «cd ..», «зк» → «pr», «СШ» → «CI»
    ]

    /// Слова, которых нет в системном словаре, но которые печатают постоянно.
    /// Русское прочтение каждого не должно быть русским словом (проверяется в selftest).
    private static let knownWords: [String: Set<String>] = [
        "en": Set("""
            api async await bash brew cli config css csv curl docker env git github gitlab grep html http https ios
            json jwt kubectl localhost macos nginx npm npx pnpm postgres regex repo sdk sql ssh sudo swift swiftui
            tmux url utf vscode xcode yaml yml zsh claude cursor typescript javascript nodejs frontend backend
            pwd mkdir rmdir chmod chown pip vercel mvp vps ashekey worktree e2e k8s i18n b2b b2c higgsfield otclick wsp
            mrr arr cto ceo cfo coo cmo cpo kpi roi cac ltv cpc cpm cpa sla seo sem smm crm erp saas
            mcp drex zimran nureke
            """.split(whereSeparator: \.isWhitespace).map(String.init)),
        "ru": ["баг", "баги", "бэкенд", "фронтенд", "коммит", "пуш", "мерж", "деплой", "релиз", "линтер", "кэш", "аха", "пон", "хмм"],
    ]
}

/// Что набрано с последнего сдвига каретки. Отдельно от перехвата клавиш, чтобы selftest прогонял целые фразы.
@MainActor
struct Typing {
    /// Стереть `erase` символов и напечатать `text`, переключиться на `target`.
    struct Fix {
        let erase: Int
        let text: String
        let target: KeyLayout
    }

    /// Слово, которое сейчас набирается.
    private(set) var word: [Key] = []
    /// Короткие слова прямо перед ним, оставленные как есть, через один пробел («z b» перед «ghbdtn»).
    private var recent: [[Key]] = []
    /// Последний законченный кусок — для ручного перевода. `auto` — его заменили мы.
    private var last: (words: [[Key]], from: KeyLayout, to: KeyLayout, auto: Bool)?
    /// Пробелы после `last`.
    private var spaces = 0

    mutating func reset() { self = Typing() }

    mutating func letter(_ key: Key) {
        if word.isEmpty {
            if spaces != 1 { recent = [] } // два пробела или что-то другое — это уже не одна фраза
            last = nil
            spaces = 0
        }
        word.append(key)
    }

    mutating func backspace() {
        if word.isEmpty { reset() } else { word.removeLast() }
    }

    /// Конец слова: пробел или (вне кода) Return/Tab.
    mutating func end(space: Bool, from: KeyLayout, to: KeyLayout, code: Bool, exceptions: Set<String>) -> Fix? {
        guard !word.isEmpty else {
            if space, last != nil { spaces += 1 } else { reset() }
            return nil
        }
        let keys = word
        word = []
        spaces = space ? 1 : 0
        let typed = from.translate(keys)
        // «9ю5» → «9.5»: в русской раскладке точка — это «ю». Раскладку не меняем — дальше, скорее всего, русский текст.
        if from.lang == "ru", typed.range(of: #"^\d+(ю\d+)+$"#, options: .regularExpression) != nil {
            recent = []
            last = nil
            return Fix(erase: typed.count, text: typed.replacingOccurrences(of: "ю", with: "."), target: from)
        }
        guard LayoutRules.shouldSwitch(typed: typed, meant: to.translate(keys), from: from.lang, to: to.lang,
                                       code: code, exceptions: exceptions) else {
            // Длинное слово осталось как есть — раскладка верная, короткие перед ним уже не чиним.
            recent = space && typed.count <= 4 ? Array((recent + [keys]).suffix(3)) : []
            last = space ? ([keys], from, to, false) : nil
            return nil
        }
        var words = [keys]
        if !(code && from.lang == "en") {
            for short in recent.reversed() {
                guard LayoutRules.isMistypedShort(short, from: from, to: to) else { break }
                words.insert(short, at: 0)
            }
        }
        recent = []
        last = space ? (words, from, to, true) : nil
        return Fix(erase: words.map { from.translate($0).count }.reduce(0, +) + words.count - 1,
                   text: words.map { to.translate($0) }.joined(separator: " "), target: to)
    }

    /// Двойной ⌥: переводит набираемое слово или последний кусок. Отмена нашей замены возвращает слово,
    /// которое больше не трогать.
    mutating func manual(pair: (KeyLayout, KeyLayout)?) -> (fix: Fix, exception: String?)? {
        defer { reset() }
        if !word.isEmpty, let (from, to) = pair {
            return (Fix(erase: from.translate(word).count, text: to.translate(word), target: to), nil)
        }
        guard let last else { return nil }
        let (shown, target) = last.auto ? (last.to, last.from) : (last.from, last.to)
        let tail = String(repeating: " ", count: spaces)
        let erase = last.words.map { shown.translate($0).count }.reduce(0, +) + last.words.count - 1 + spaces
        let text = last.words.map { target.translate($0) }.joined(separator: " ") + tail
        let exception = last.auto ? LayoutRules.core(last.from.translate(last.words.last!)).lowercased() : nil
        return (Fix(erase: erase, text: text, target: target), exception)
    }
}

/// Проверки: `swift run BigIsland --selftest`. Нужны установленные раскладки ABC/US и Russian.
@MainActor
func layoutSelfTest() {
    let all = KeyLayout.list(all: true)
    guard let en = all.first(where: { $0.id == "com.apple.keylayout.ABC" || $0.id == "com.apple.keylayout.US" }),
          let ru = all.first(where: { $0.id == "com.apple.keylayout.Russian" }) else { fatalError("нет раскладок ABC/Russian") }
    // Буква → нажатие в английской раскладке.
    var table: [Character: Key] = [:]
    for shift in [true, false] {
        for code in UInt16(0)...50 {
            let key = Key(code: code, shift: shift), char = en.translate([key])
            if char.count == 1 { table[char.first!] = key }
        }
    }
    func keys(_ text: String) -> [Key] { text.map { table[$0]! } }
    /// Набрали латиницей `text`: переключит ли на русский.
    func toRu(_ text: String, code: Bool = false) -> Bool {
        LayoutRules.shouldSwitch(typed: text, meant: ru.translate(keys(text)), from: "en", to: "ru", code: code)
    }
    /// Набрали те же клавиши в русской раскладке (на экране кириллица): переключит ли на английский.
    func toEn(_ text: String, code: Bool = false) -> Bool {
        LayoutRules.shouldSwitch(typed: ru.translate(keys(text)), meant: text, from: "ru", to: "en", code: code)
    }

    precondition(ru.translate(keys("ghbdtn")) == "привет")
    precondition(toRu("ghbdtn") && toRu("GHBDTN") && toRu("Ghbdtn"))
    precondition(!toRu("hello") && !toRu("HELLO") && !toRu("kubectl") && !toRu("vk"))
    precondition(toEn("hello") && toEn("kubectl") && toEn("const") && toEn("func"))
    precondition(!toEn("ghbdtn"))
    precondition(toRu("yt") && toRu("ns") && !toRu("to") && !toRu("in"))       // не, ты; to/in — слова
    precondition(toRu(",fu"))                                                   // баг
    // Строгий режим кода: латинский код не трогаем, русский текст и кириллица вместо кода — чиним.
    precondition(toRu("ghbdtn", code: true) && toRu("rjvvtynfhbq", code: true)) // привет, комментарий
    precondition(!toRu("ns", code: true) && !toRu("yt", code: true))            // короткие идентификаторы
    precondition(!toRu("ghbdtn.ns", code: true) && !toRu("getUser", code: true) && !toRu("b[", code: true))
    precondition(toEn("const", code: true) && toEn("return", code: true))       // сщтые → const
    // Нет в словаре — решает статистика: «ltdjgcjd» → «девопсов», а «девопсов» набранное по-русски остаётся.
    precondition(LayoutRules.isWord("девопсов", lang: "ru") == false, "девопсов в словаре — нужен другой пример")
    precondition(toRu("ltdjgcjd") && !toEn("ltdjgcjd"))
    precondition(!toRu("ltdjgcjd", code: true))                                // латиница в коде — только по словарю
    precondition(!toRu("kwargs") && !toRu("stdin") && !toRu("mkdir") && !toRu("nginx"))

    // Целые фразы через тот же `Typing`, что и перехват клавиш. Набираем клавишами английской раскладки,
    // `shown` — что осталось на экране после замен.
    func screen(_ phrase: String, code: Bool = false) -> String {
        var typing = Typing(), shown = "", from = en, to = ru
        for char in phrase {
            if char == " " {
                if let fix = typing.end(space: true, from: from, to: to, code: code, exceptions: []) {
                    shown = String(shown.dropLast(fix.erase)) + fix.text
                    (from, to) = (to, from)
                }
                shown += " "
                continue
            }
            typing.letter(table[char]!)
            shown += from.translate([table[char]!])
        }
        return shown
    }
    func check(_ phrase: String, _ expected: String, code: Bool = false) {
        let shown = screen(phrase, code: code)
        precondition(shown == expected, "«\(phrase)» → «\(shown)», ждали «\(expected)»")
    }
    check("ghbdtn vbh ", "привет мир ")
    check("b ghbdtn ", "и привет ")                     // «b» чиним задним числом
    check("z b ghbdtn ", "я и привет ")
    check("ye ns ghbdtn ", "ну ты привет ")
    check("to ghbdtn ", "to привет ")                   // «to» — слово, остаётся
    check("press the ghbdtn ", "press the привет ")
    check("hello b ghbdtn ", "hello и привет ")         // до «hello» не доходим
    check("z ", "я ")                                    // одиночные буквы — сами по себе
    check("d ", "в ")
    check("a ", "a ")                                    // «a» — слово
    check("z ", "z ", code: true)
    check("ltdjgcjd ghbdtn ", "девопсов привет ")
    check("kubectl nginx ", "kubectl nginx ")
    check("b ghbdtn ", "b привет ", code: true)         // в коде «b» — скорее переменная

    // Встроенные слова не должны перекрывать настоящие русские («vue» читается как «мгу»).
    precondition(toEn("cd") && toEn("cd", code: true) && toEn("ls", code: true) && toEn("pwd", code: true)) // св → cd
    precondition(!toRu("cd") && !toRu("ls", code: true))
    check("cd ", "cd ")
    precondition(toEn("vercel") && !toRu("vercel"))                         // муксуд → vercel
    precondition(toEn("pr") && toEn("PR") && !toRu("pr"))                    // зк → pr
    precondition(toEn("CI") && toEn("ci") && !toRu("ci"))                    // СШ → CI
    precondition(toEn("mvp") && !toRu("mvp"))                               // ьмз → mvp
    precondition(toEn("vps") && toEn("VPS") && !toRu("vps"))                  // МЗЫ → VPS
    check("f[f ", "аха ")
    check("xt ", "че ")
    precondition(toEn("CLAUDE.md") && toEn("block.pdf") && toEn("app.test.ts") && toEn("README.md"))  // СДФГВУюьв → CLAUDE.md
    precondition(toEn("nurekeashekei@gmail.com") && toEn("a.b-c@mail.co.uk"))  // тгкулуфырулуш"пьфшдюсщь → почта
    precondition(!toEn("a@b") && !toEn("@gmail.com") && !toEn("a@@b.com"))
    precondition(toEn("ashekey") && !toRu("ashekey"))                        // фырулун → ashekey
    precondition(toEn("worktree") && !toRu("worktree"))                      // цщклекуу → worktree
    precondition(toEn("e2e") && toEn("E2E") && toEn("k8s") && toEn("b2c") && !toRu("e2e")) // у2у → e2e, и2с → b2c
    check("e2e ", "e2e ")
    precondition(!toEn("e1a") && !toEn("x7q"))                               // у1ф — не термин
    precondition(toEn("array_num") && toEn("val_id") && toEn("get_user_by_id", code: true) && toEn("i_num", code: true))  // фккфн_тгь → array_num
    precondition(!toEn("bvz_afqkf") && !toRu("array_num") && !toRu("bvz_afqkf"))  // «имя_файла» остаётся; в русский `_` не тянем
    precondition(toEn("higgsfield") && toEn("otclick") && toEn("MRR") && toEn("ARR") && toEn("CTO") && toEn("ui"))  // ршппыашудв, щесдшсл, ЬКК, ФКК, СЕЩ
    precondition(!toRu("ceo") && !toRu("CEO") && !toEn("ceo") && toEn("CEO") && toEn("CTR"))  // СУЩ → CEO, а «сущ» остаётся
    precondition(toEn("wsp") && toEn("WSP") && !toRu("wsp"))                // цыз → wsp
    precondition(toEn("mcp") && toEn("MCP") && toEn("mcp", code: true) && !toRu("mcp")) // ьсз → mcp
    precondition(toEn("drex") && toEn("Drex") && toEn("drex", code: true) && !toRu("drex")) // вкуч → drex
    precondition(toEn("zimran") && toEn("Zimran") && toEn("zimran", code: true) && !toRu("zimran")) // яшькфт → zimran
    precondition(toEn("nureke") && toEn("Nureke") && toEn("nureke", code: true) && !toRu("nureke")) // тгкулу → nureke
    precondition(toRu("tot") && toRu("Tot") && toRu("TOT") && toRu("tot", code: true) && !toEn("tot")) // tot → еще, «еще» остаётся
    precondition(!LayoutRules.shouldSwitch(typed: "tot", meant: "еще", from: "en", to: "ru", exceptions: ["tot"]))
    check("tot ", "еще ")
    check("z tot ", "я еще ")
    check("jr ", "ок ")
    check("gjy ", "пон ")
    check("[vv ", "хмм ")
    check("[vvvvvv ", "хмммммм ")                        // растянутое: «хмммммм» → «хмм»
    check("lfffff ", "дааааа ")
    check("nooooo ", "nooooo ")
    for (number, expected) in [("9.5", "9.5"), ("164.834", "164.834"), ("1.2.3", "1.2.3"), ("9.", nil), (".5", nil)] {
        var typing = Typing()
        keys(number).forEach { typing.letter($0) }
        let fix = typing.end(space: true, from: ru, to: en, code: false, exceptions: [])
        precondition(fix?.text == expected && (fix == nil || fix!.target.id == ru.id), "«\(number)» → \(String(describing: fix?.text))")
    }
    precondition(!toEn("gk.c") && !toEn("foo.bar"))                          // «плюс», неизвестное расширение
    for word in ["api", "npm", "git", "json", "swift", "zsh", "kubectl", "claude", "cursor",
                 "cd", "ls", "rm", "mv", "cp", "ps", "pwd", "mkdir", "rmdir", "chmod", "chown", "pip", "vercel", "pr", "ci", "mvp", "vps", "ashekey", "worktree", "e2e", "k8s", "i18n", "b2b", "b2c", "higgsfield", "otclick", "wsp",
                 "mrr", "arr", "cto", "cfo", "coo", "cmo", "cpo", "kpi", "roi", "cac", "ltv", "cpc", "cpm", "cpa", "sla", "seo", "sem", "smm", "crm", "erp", "saas", "ui", "ux", "qa", "hr", "ai",
                 "mcp", "drex", "zimran", "nureke"] {
        precondition(!LayoutRules.isWord(ru.translate(keys(word)), lang: "ru"), "\(word) перекрывает русское слово")
    }
}
