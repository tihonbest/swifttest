import Foundation

struct LibraryBook: Codable, Identifiable, Equatable {
    var id: UUID
    var fileName: String
    var title: String
    var author: String
    var pageCount: Int
    var lastPage: Int
    var isFavorite: Bool
    var bookmarks: [Int]
    var coverFileName: String?
    var addedAt: Date
    var lastOpenedAt: Date

    var progress: Double {
        guard pageCount > 0 else { return 0 }
        if pageCount == 1 {
            return lastOpenedAt > .distantPast ? 1 : 0
        }
        return min(1, max(0, Double(lastPage) / Double(pageCount - 1)))
    }
}

struct HighlightBox: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct BookStudyEntry: Codable, Identifiable {
    var id = UUID()
    var page: Int
    var title: String
    var body: String
    var kind: String
    var createdAt = Date()
    var highlights: [HighlightBox]?
}

struct NotebookPage: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date = Date()
    var paperStyle: String = "ruled"
    var recognizedText: String = ""

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, paperStyle, recognizedText
    }

    init(id: UUID = UUID(), title: String, createdAt: Date = Date(),
         paperStyle: String = "ruled", recognizedText: String = "") {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.paperStyle = paperStyle
        self.recognizedText = recognizedText
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? "Страница"
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        paperStyle = try values.decodeIfPresent(String.self, forKey: .paperStyle) ?? "ruled"
        recognizedText = try values.decodeIfPresent(String.self, forKey: .recognizedText) ?? ""
    }
}

struct Notebook: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var paperStyle: String = "ruled"
    var sourceBook: UUID?
    var sourcePages: [String: UUID]?
    var pages: [NotebookPage] = [NotebookPage(title: "Страница 1")]

    /// Keep a notebook usable and remove links to intentionally deleted pages.
    /// Returns the adjacent page to select after a successful deletion.
    mutating func removePage(_ id: UUID) -> UUID? {
        guard pages.count > 1, let index = pages.firstIndex(where: { $0.id == id }) else { return nil }
        pages.remove(at: index)
        sourcePages = sourcePages?.filter { $0.value != id }
        return pages[min(index, pages.count - 1)].id
    }
}

struct StudyLabArtifact: Codable, Identifiable {
    var id: UUID = UUID()
    var title: String
    var sourceTitle: String
    var kind: String
    var markdown: String
    var createdAt: Date = Date()
    var sourceID: String? = nil
}

struct StudyReviewCard: Identifiable {
    let index: Int
    let question: String
    let answer: String
    var id: String { "card-\(index)" }

    func progressKey(for artifact: StudyLabArtifact) -> String {
        "\(artifact.id.uuidString)::\(id)"
    }
}

enum StudyReviewParser {
    static func parse(_ markdown: String) -> [StudyReviewCard] {
        let lines = markdown.components(separatedBy: .newlines)
        var blocks: [[String]] = []
        var current: [String] = []

        for line in lines {
            let nextQuestion = label(in: line)?.field == "question" && current.contains { label(in: $0)?.field == "answer" }
            if isCardHeading(line) || nextQuestion {
                if !current.isEmpty { blocks.append(current) }
                current = []
            }
            current.append(line)
        }
        if !current.isEmpty { blocks.append(current) }

        if !blocks.contains(where: { block in
            block.contains { label(in: $0) != nil }
        }) {
            return []
        }

        return blocks.enumerated().compactMap { blockIndex, block in
            var questionLines: [String] = []
            var answerLines: [String] = []
            var activeField: String?

            for line in block {
                if let parsed = label(in: line) {
                    activeField = parsed.field
                    if !parsed.value.isEmpty {
                        if parsed.field == "question" {
                            questionLines.append(parsed.value)
                        } else {
                            answerLines.append(parsed.value)
                        }
                    }
                } else if let field = activeField {
                    if field == "question" {
                        questionLines.append(line)
                    } else {
                        answerLines.append(line)
                    }
                }
            }

            let question = clean(questionLines.joined(separator: "\n"))
            let answer = clean(answerLines.joined(separator: "\n"))
            guard !question.isEmpty, !answer.isEmpty else { return nil }
            return StudyReviewCard(
                index: blockIndex,
                question: question,
                answer: answer
            )
        }
    }

    private struct GeneratedCard: Decodable {
        let question: String
        let answer: String
    }

    // Decode complete card objects independently. A truncated final card does not
    // invalidate earlier objects, and JSONDecoder handles escaping and Unicode.
    static func parseGenerated(_ response: String) -> [StudyReviewCard] {
        var objects: [GeneratedCard] = []
        var start: String.Index?
        var quoted = false
        var escaped = false
        for index in response.indices {
            let character = response[index]
            if quoted {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    quoted = false
                }
            } else if character == "{" {
                start = index
            } else if character == "\"", start != nil {
                quoted = true
            } else if character == "}", let objectStart = start {
                let data = Data(response[objectStart...index].utf8)
                if let card = try? JSONDecoder().decode(GeneratedCard.self, from: data) {
                    objects.append(card)
                }
                start = nil
            }
        }

        var seen = Set<String>()
        var cards: [StudyReviewCard] = []
        for object in objects {
            let question = clean(object.question)
            let answer = clean(object.answer)
            guard !question.isEmpty, !answer.isEmpty,
                  seen.insert(question.lowercased()).inserted else { continue }
            cards.append(StudyReviewCard(index: cards.count, question: question, answer: answer))
        }
        return cards.isEmpty ? parse(response) : cards
    }

    static func markdown(for cards: [StudyReviewCard]) -> String {
        cards.enumerated().map { position, card in
            "### Карточка \(position + 1)\n**Вопрос:** \(card.question)\n**Ответ:** \(card.answer)"
        }.joined(separator: "\n\n")
    }

    private static func isCardHeading(_ line: String) -> Bool {
        let value = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.contains("карточка") else { return false }
        return value.hasPrefix("#") || value.range(of: "^карточка\\s*\\d+", options: .regularExpression) != nil
    }

    private static func label(in line: String) -> (field: String, value: String)? {
        let value = line
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespaces)

        for (name, field) in [("вопрос:", "question"), ("ответ:", "answer")] {
            if let range = value.range(of: name, options: [.anchored, .caseInsensitive]) {
                let remainder = value[range.upperBound...]
                    .trimmingCharacters(in: .whitespaces)
                return (field, remainder)
            }
        }
        return nil
    }

    private static func clean(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n\n\n", with: "\n\n")
    }
}

// Independent of the device model and orientation.
struct WorkspaceLayout {
    let width: CGFloat
    let detail: Bool
    let focus: Bool
    var sidebarHidden = false
    var compact: Bool { width < 600 }
    var showsList: Bool { !focus && (!compact || !detail) }
    var showsSidebar: Bool { showsList && width >= 960 && !sidebarHidden }
    var showsDetail: Bool { !compact || detail || focus }
    var listWidth: CGFloat { compact ? width : min(310, max(240, width * 0.31)) }
}

enum TranscriptOverlap {
    static func removeRepeatedPrefix(previous: String, next: String) -> String {
        let older = previous.split(whereSeparator: \.isWhitespace)
        let newer = next.split(whereSeparator: \.isWhitespace)
        let limit = min(8, older.count, newer.count)
        guard limit >= 2 else { return next }
        func normalized(_ word: Substring) -> String {
            word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        }
        for count in stride(from: limit, through: 2, by: -1) {
            let tail = older.suffix(count).map(normalized)
            guard tail.allSatisfy({ !$0.isEmpty }), tail == newer.prefix(count).map(normalized) else { continue }
            return newer.dropFirst(count).joined(separator: " ")
        }
        return next
    }
}
