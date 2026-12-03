import NaturalLanguage

enum LanguageDetector {
    struct Segment: Equatable {
        var text: String
        /// Переносы строк, которые идут за этим участком в исходном тексте.
        var separator = ""
    }

    /// Текст, разбитый на участки по языку: соседние строки на одном языке — вместе, чтобы перевод видел контекст.
    /// И DeepL, и модели считают текст написанным на одном языке и оставляют как есть строки на другом — например,
    /// русские строки в украинском тексте при переводе на украинский. Слишком пёстрый текст остаётся одним участком:
    /// десятки запросов на один перевод того не стоят.
    static func segments(of text: String) -> [Segment] {
        var segments: [Segment] = []
        var language: String?
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard !line.allSatisfy(\.isWhitespace) else {
                if !segments.isEmpty { segments[segments.count - 1].separator += "\n" }
                continue
            }
            let detected = detect(String(line), among: Language.codes)
            if let last = segments.indices.last, detected == nil || language == nil || detected == language {
                segments[last].text += segments[last].separator + line
                segments[last].separator = "\n"
            } else {
                segments.append(Segment(text: String(line), separator: "\n"))
            }
            language = detected ?? language
        }
        guard segments.count > 1, segments.count <= 20 else { return [Segment(text: text)] }
        segments[segments.count - 1].separator.removeLast()
        return segments
    }

    /// Целевой язык перевода: если исходник на `pair.first` — `pair.second`, иначе `pair.first`.
    /// Для одностороннего перевода (автоопределение) — всегда `pair.second`.
    static func target(for text: String, pair: TranslationPair) -> String {
        if pair.isOneWay { return pair.second }
        return detect(text, among: [pair.first, pair.second]) == pair.first ? pair.second : pair.first
    }

    static func detect(_ text: String, among codes: [String]) -> String? {
        // Короткие русские и украинские фразы распознаватель путает — сначала смотрим на характерные буквы.
        if Set(codes).isSuperset(of: ["ru", "uk"]) {
            let lower = text.lowercased()
            if lower.contains(where: { "іїєґ".contains($0) }) { return "uk" }
            if lower.contains(where: { "ыэёъ".contains($0) }) { return "ru" }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = codes.map { NLLanguage(rawValue: $0) }
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }
}
