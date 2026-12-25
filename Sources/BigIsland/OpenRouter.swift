import Foundation

/// Ключ OpenRouter для чата и чтение `.env`.
enum OpenRouter {
    nonisolated static func apiKey() -> String? { env("OPENROUTER_API_KEY") }

    /// Значение из `~/Library/Application Support/BigIsland/.env` (строка `KEY=…`);
    /// переменная окружения — для запуска из терминала.
    /// Не связка ключей: у ad-hoc подписи macOS спрашивает пароль после каждой пересборки.
    nonisolated static func env(_ name: String) -> String? {
        if let value = ProcessInfo.processInfo.environment[name] { return value }
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BigIsland/.env")
        guard let env = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return envValue(name, in: env)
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
