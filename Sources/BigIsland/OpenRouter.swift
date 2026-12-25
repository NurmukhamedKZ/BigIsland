import Foundation

/// Общее для чата и формы: ключ OpenRouter и ошибка с готовым текстом.
enum OpenRouter {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Ключ из `~/Library/Application Support/BigIsland/.env` (строка `OPENROUTER_API_KEY=…`);
    /// переменная окружения — для запуска из терминала.
    /// Не связка ключей: у ad-hoc подписи macOS спрашивает пароль после каждой пересборки.
    nonisolated static func apiKey() -> String? {
        if let key = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"] { return key }
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BigIsland/.env")
        guard let env = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return envValue("OPENROUTER_API_KEY", in: env)
    }

    /// `KEY=value`, `KEY="value"`, `export KEY=value`; комментарии и пустые строки пропускаются.
    nonisolated static func envValue(_ name: String, in env: String) -> String? {
        for line in env.split(whereSeparator: \.isNewline) {
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard line.hasPrefix(name + "=") else { continue }
            let value = line.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return value.isEmpty ? nil : value
        }
        return nil
    }
}
