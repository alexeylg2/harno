import AppKit
import PDFKit

enum KnowledgeError: LocalizedError {
    case noFiles
    case noDocuments
    case missing(String)
    case unreadable(String, reason: String?)
    case folderUnreadable(String, reason: String)

    var errorDescription: String? {
        switch self {
        case .noFiles: return String(localized: "У стиля нет документов базы знаний. Добавьте их в настройках → «Стили».")
        case .noDocuments: return String(localized: "В папках базы знаний нет документов поддерживаемых форматов (.md, .txt, .docx, .rtf, .pdf).")
        case .missing(let name): return String(localized: "Не найден файл или папка базы знаний «\(name)». Проверьте их в настройках → «Стили».")
        case .unreadable(let name, let reason):
            return [String(localized: "Не удалось прочитать файл базы знаний «\(name)»."), reason].compactMap { $0 }.joined(separator: " ")
        case .folderUnreadable(let name, let reason):
            return String(localized: "Нет доступа к папке базы знаний «\(name)».") + " " + reason
        }
    }
}

/// Документ базы знаний: название для промпта и путь к файлу.
struct KnowledgeDocument {
    var title: String
    var path: String
}

/// Читает текст документов базы знаний средствами macOS: текст и Markdown — как есть,
/// RTF, Word, OpenDocument и HTML — через NSAttributedString, PDF — через PDFKit.
/// Папка в базе — это все документы в ней и во вложенных папках, поэтому новые файлы подхватываются сами.
enum KnowledgeLoader {
    /// Поддерживаемые расширения: их можно выбрать в окне добавления и они берутся из папок.
    static let extensions: Set<String> = [
        "txt", "text", "md", "markdown", "rtf", "rtfd", "pdf", "html", "htm", "docx", "doc", "odt",
    ]

    /// Файлы, которые лежат в общих папках, но прочитать их нельзя: ярлыки Google Документов и файлы iWork.
    static let unsupportedExtensions: Set<String> = ["gdoc", "gsheet", "gslides", "pages", "numbers", "key"]

    static func title(_ path: String) -> String { (path as NSString).lastPathComponent }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Папка, а не документ. Пакеты вроде .rtfd — документы, хоть и выглядят папками.
    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            && !extensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Документы базы: файлы как есть, папки — раскрытые в документы, отсортированные по пути,
    /// чтобы системный промпт не менялся от запуска к запуску и кешировался провайдерами.
    static func documents(_ paths: [String]) throws -> [KnowledgeDocument] {
        var seen = Set<String>()
        var result: [KnowledgeDocument] = []
        for path in paths {
            guard exists(path) else { throw KnowledgeError.missing(title(path)) }
            var found = [KnowledgeDocument(title: title(path), path: path)]
            if isFolder(path) {
                let scan = scan(path)
                if let error = scan.error { throw KnowledgeError.folderUnreadable(title(path), reason: error) }
                found = scan.documents
            }
            for document in found where seen.insert(document.path).inserted { result.append(document) }
        }
        guard !result.isEmpty else { throw KnowledgeError.noDocuments }
        return result
    }

    /// Документы папки, файлы в ней, которые пропущены из-за формата, и ошибка, если папку не дали прочитать
    /// (например, macOS не разрешила доступ к iCloud Drive). Скрытые файлы и временные файлы Word («~$…») не берутся.
    static func scan(_ folder: String) -> (documents: [KnowledgeDocument], skipped: [String], error: String?) {
        let root = URL(fileURLWithPath: folder)
        var error: String?
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: folder)
        } catch let failure {
            return ([], [], failure.localizedDescription)
        }
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) { _, failure in
            if error == nil { error = failure.localizedDescription }
            return true
        }
        var documents: [KnowledgeDocument] = []
        var skipped: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            let name = url.lastPathComponent
            let ext = url.pathExtension.lowercased()
            let relative = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            if extensions.contains(ext), !name.hasPrefix("~$") {
                documents.append(KnowledgeDocument(title: relative, path: url.path))
            } else if unsupportedExtensions.contains(ext) {
                skipped.append(relative)
            }
        }
        documents.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return (documents, skipped.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                documents.isEmpty ? error : nil)
    }

    static func text(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: path)
        guard exists(path) else { throw KnowledgeError.missing(title(path)) }
        do {
            let text: String?
            switch url.pathExtension.lowercased() {
            case "pdf":
                // PDFKit не сообщает причину, поэтому сначала проверяем, что файл вообще открывается.
                text = PDFDocument(data: try Data(contentsOf: url))?.string
            case "rtf", "rtfd", "docx", "doc", "odt", "html", "htm":
                text = try NSAttributedString(url: url, options: [:], documentAttributes: nil).string
            default:
                let data = try Data(contentsOf: url)
                text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251)
            }
            guard let text else { throw KnowledgeError.unreadable(title(path), reason: nil) }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as KnowledgeError {
            throw error
        } catch {
            // Причина от системы: например, «нет разрешения» — значит, macOS не дала доступ к папке.
            throw KnowledgeError.unreadable(title(path), reason: error.localizedDescription)
        }
    }

    /// Объём базы для подсказки в настройках. Для кириллицы один токен — это примерно 3 символа.
    static func size(of paths: [String]) -> (documents: Int, characters: Int, tokens: Int, failed: [String], skipped: [String],
                                             error: String?) {
        var error: String?
        var documents = 0
        var characters = 0
        var failed: [String] = []
        var skipped: [String] = []
        var seen = Set<String>()
        for path in paths where exists(path) {
            var found = [KnowledgeDocument(title: title(path), path: path)]
            if isFolder(path) {
                let scan = scan(path)
                found = scan.documents
                skipped += scan.skipped
                if let failure = scan.error { error = error ?? KnowledgeError.folderUnreadable(title(path), reason: failure).localizedDescription }
            }
            for document in found where seen.insert(document.path).inserted {
                documents += 1
                do {
                    characters += try text(document.path).count
                } catch let failure {
                    failed.append(document.title)
                    error = error ?? failure.localizedDescription
                }
            }
        }
        return (documents, characters, characters / 3, failed, skipped, error)
    }
}
