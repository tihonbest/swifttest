import SwiftUI


// MARK: - Spaced repetition

private struct StudyReviewCard: Identifiable {
    let index: Int
    let question: String
    let answer: String
    var id: String { "card-\(index)" }

    func progressKey(for artifact: StudyLabArtifact) -> String {
        "\(artifact.id.uuidString)::\(id)"
    }
}

private enum StudyReviewParser {
    static func parse(_ markdown: String) -> [StudyReviewCard] {
        let lines = markdown.components(separatedBy: .newlines)
        var blocks: [[String]] = []
        var current: [String] = []

        for line in lines {
            if isCardHeading(line) {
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
        let lower = value.lowercased()
        for (name, field) in [("вопрос:", "question"), ("ответ:", "answer")] {
            if let range = lower.range(of: name), range.lowerBound == lower.startIndex {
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

private struct StudyReviewSchedule: Codable {
    var dueAt: Date = .distantPast
    var intervalDays: Int = 0
    var repetitions: Int = 0
    var easeFactor: Double = 2.5
    var lapses: Int = 0
    var totalReviews: Int = 0
    var lastReviewedAt: Date?
}

private enum StudyReviewRating {
    case again
    case hard
    case good
    case easy
}

@MainActor
private final class StudyReviewProgressStore: ObservableObject {
    static let shared = StudyReviewProgressStore()

    @Published private var schedules: [String: StudyReviewSchedule] = [:]

    private var storageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("StudyLab", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("review-progress.json")
    }

    private init() { reload() }

    func schedule(for key: String) -> StudyReviewSchedule {
        schedules[key] ?? StudyReviewSchedule()
    }

    func review(_ key: String, rating: StudyReviewRating, now: Date = Date()) {
        var item = schedule(for: key)

        switch rating {
        case .again:
            item.intervalDays = 1
            item.repetitions = 0
            item.easeFactor = max(1.3, item.easeFactor - 0.2)
            item.lapses += 1
        case .hard:
            if item.repetitions == 0 {
                item.intervalDays = 1
            } else {
                item.intervalDays = max(1, Int((Double(max(1, item.intervalDays)) * 1.2).rounded()))
            }
            item.easeFactor = max(1.3, item.easeFactor - 0.15)
            item.repetitions += 1
        case .good:
            if item.repetitions == 0 {
                item.intervalDays = 1
            } else if item.repetitions == 1 {
                item.intervalDays = 6
            } else {
                item.intervalDays = max(1, Int((Double(item.intervalDays) * item.easeFactor).rounded()))
            }
            item.repetitions += 1
        case .easy:
            if item.repetitions == 0 {
                item.intervalDays = 4
            } else if item.repetitions == 1 {
                item.intervalDays = 7
            } else {
                item.intervalDays = max(1, Int((Double(item.intervalDays) * item.easeFactor * 1.3).rounded()))
            }
            item.easeFactor += 0.15
            item.repetitions += 1
        }

        item.totalReviews += 1
        item.lastReviewedAt = now
        item.dueAt = Calendar.current.date(byAdding: .day, value: max(1, item.intervalDays), to: now)
            ?? now.addingTimeInterval(Double(max(1, item.intervalDays)) * 86_400)
        schedules[key] = item
        persist()
    }

    private func reload() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([String: StudyReviewSchedule].self, from: data) else {
            schedules = [:]
            return
        }
        schedules = decoded
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(schedules) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}

private struct StudyReviewSessionView: View {
    let artifact: StudyLabArtifact

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var progress = StudyReviewProgressStore.shared
    @State private var sessionCards: [StudyReviewCard] = []
    @State private var currentIndex = 0
    @State private var isAnswerVisible = false
    @State private var didFinish = false
    @State private var didPrepare = false

    private var currentCard: StudyReviewCard? {
        guard sessionCards.indices.contains(currentIndex) else { return nil }
        return sessionCards[currentIndex]
    }

    var body: some View {
        NavigationView {
            ZStack {
                Theme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if didFinish {
                            completionView
                        } else if sessionCards.isEmpty && didPrepare {
                            emptyReviewView
                        } else if let card = currentCard {
                            sessionHeader
                            flashcard(card)
                            if isAnswerVisible {
                                ratingControls(for: card)
                            } else {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        isAnswerVisible = true
                                    }
                                } label: {
                                    Text("Показать ответ")
                                        .font(.headline)
                                        .foregroundColor(Theme.bg)
                                        .frame(maxWidth: .infinity)
                                        .padding(15)
                                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Повторение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .onAppear(perform: prepareSession)
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .tint(Theme.accent)
    }

    private var sessionHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(artifact.title)
                .font(Theme.serif(23, .bold))
                .foregroundColor(Theme.text)
            Text("Карточка \(currentIndex + 1) из \(sessionCards.count)")
                .font(.caption.weight(.semibold))
                .foregroundColor(Theme.muted)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(Theme.accent)
                        .frame(width: proxy.size.width * CGFloat(currentIndex + 1) / CGFloat(max(1, sessionCards.count)))
                }
            }
            .frame(height: 5)
        }
    }

    private func flashcard(_ card: StudyReviewCard) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(isAnswerVisible ? "ОТВЕТ" : "ВОПРОС")
                    .font(.caption.weight(.bold))
                    .tracking(1)
                    .foregroundColor(Theme.accent)
                Spacer()
                Image(systemName: isAnswerVisible ? "checkmark.seal" : "rectangle.on.rectangle")
                    .foregroundColor(Theme.muted)
            }
            Text(isAnswerVisible ? card.answer : card.question)
                .font(Theme.serif(22, .medium))
                .foregroundColor(Theme.text)
                .frame(maxWidth: .infinity, minHeight: 210, alignment: .leading)
                .textSelection(.enabled)
            if !isAnswerVisible {
                Text("Попробуй ответить самостоятельно, прежде чем открывать ответ.")
                    .font(.caption)
                    .foregroundColor(Theme.muted)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.line, lineWidth: 0.8))
    }

    private func ratingControls(for card: StudyReviewCard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Насколько хорошо вспомнил?")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Theme.text)
            ratingButton("Снова", detail: "Не вспомнил", color: .red, rating: .again, card: card)
            ratingButton("Трудно", detail: "Вспомнил с усилием", color: .orange, rating: .hard, card: card)
            ratingButton("Хорошо", detail: "Вспомнил правильно", color: Theme.accent, rating: .good, card: card)
            ratingButton("Легко", detail: "Ответил без труда", color: .green, rating: .easy, card: card)
        }
    }

    private func ratingButton(_ title: String, detail: String, color: Color,
                              rating: StudyReviewRating, card: StudyReviewCard) -> some View {
        Button {
            progress.review(card.progressKey(for: artifact), rating: rating)
            if currentIndex + 1 < sessionCards.count {
                currentIndex += 1
                isAnswerVisible = false
            } else {
                didFinish = true
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).opacity(0.75)
                }
                Spacer()
                Text(nextInterval(for: card, rating: rating))
                    .font(.caption.weight(.semibold))
            }
            .foregroundColor(Theme.text)
            .padding(13)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(color.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func nextInterval(for card: StudyReviewCard, rating: StudyReviewRating) -> String {
        let old = progress.schedule(for: card.progressKey(for: artifact))
        let days: Int
        switch rating {
        case .again: days = 1
        case .hard: days = old.repetitions == 0 ? 1 : max(1, Int((Double(max(1, old.intervalDays)) * 1.2).rounded()))
        case .good: days = old.repetitions == 0 ? 1 : (old.repetitions == 1 ? 6 : max(1, Int((Double(old.intervalDays) * old.easeFactor).rounded())))
        case .easy: days = old.repetitions == 0 ? 4 : (old.repetitions == 1 ? 7 : max(1, Int((Double(old.intervalDays) * old.easeFactor * 1.3).rounded())))
        }
        return days == 1 ? "1 день" : "\(days) дн."
    }

    private var completionView: some View {
        VStack(spacing: 13) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 48))
                .foregroundColor(Theme.accent)
            Text("Повторение завершено")
                .font(Theme.serif(25, .bold))
                .foregroundColor(Theme.text)
            Text("Сегодня повторено карточек: \(sessionCards.count)")
                .font(.subheadline)
                .foregroundColor(Theme.muted)
            Text("Следующие интервалы сохранены автоматически.")
                .font(.caption)
                .foregroundColor(Theme.muted)
            Button("Готово") { dismiss() }
                .font(.headline)
                .foregroundColor(Theme.bg)
                .frame(maxWidth: .infinity)
                .padding(14)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 55)
    }

    private var emptyReviewView: some View {
        VStack(spacing: 12) {
            Image(systemName: "calendar.badge.check")
                .font(.system(size: 42))
                .foregroundColor(Theme.accent)
            Text("На сегодня всё")
                .font(Theme.serif(24, .bold))
                .foregroundColor(Theme.text)
            Text("Карточки уже повторены. Следующий сеанс появится, когда наступит срок повторения.")
                .font(.subheadline)
                .foregroundColor(Theme.muted)
                .multilineTextAlignment(.center)
            Button("Закрыть") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 55)
    }

    private func prepareSession() {
        guard !didPrepare else { return }
        let parsed = StudyReviewParser.parse(artifact.markdown)
        let now = Date()
        sessionCards = parsed.filter {
            progress.schedule(for: $0.progressKey(for: artifact)).dueAt <= now
        }
        didPrepare = true
    }
}

// MARK: - Study Lab saved materials

struct StudyLabArtifact: Codable, Identifiable {
    var id: UUID = UUID()
    var title: String
    var sourceTitle: String
    var kind: String
    var markdown: String
    var createdAt: Date = Date()
    var sourceID: String? = nil
}

@MainActor
final class StudyLabStore: ObservableObject {
    static let shared = StudyLabStore()

    @Published private(set) var items: [StudyLabArtifact] = []

    private let fileManager = FileManager.default
    private var storageURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("StudyLab", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("materials.json")
    }

    private init() { reload() }

    func reload() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([StudyLabArtifact].self, from: data) else {
            items = []
            return
        }
        items = decoded.sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ item: StudyLabArtifact) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        persist()
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}

private struct StudyLabSource: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let text: String
}

struct StudyLabView: View {
    let recordings: [Rec]
    init(recordings: [Rec], initialSourceID: String? = nil) {
        self.recordings = recordings
        _selectedSourceID = State(initialValue: initialSourceID ?? "")
    }

    @ObservedObject private var notebooks = NotebookStore.shared
    @ObservedObject private var aiHub = LocalAIHub.shared
    @ObservedObject private var saved = StudyLabStore.shared

    @State private var selectedSourceID = ""
    @State private var selectedKind = "summary"
    @State private var generatedTitle = ""
    @State private var generatedMarkdown = ""
    @State private var generatedSourceTitle = ""
    @State private var generatedSourceID: String?
    @State private var generatedArtifactID: UUID?
    @State private var errorText: String?
    @State private var savedItemToDelete: StudyLabArtifact?
    @ObservedObject private var bookNotes = BookStudyStore.shared
    @ObservedObject private var books = BooksLibraryStore.shared
    @State private var exam: PracticeExam?
    @State private var reviewArtifact: StudyLabArtifact?

    private var sources: [StudyLabSource] {
        let recordingSources = recordings.compactMap { record -> StudyLabSource? in
            let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return StudyLabSource(
                id: "record-\(record.id)",
                title: record.title,
                subtitle: "Расшифровка записи",
                text: text
            )
        }

        let notebookSources = notebooks.notebooks.compactMap { notebook -> StudyLabSource? in
            let text = notebook.pages
                .map { $0.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            guard !text.isEmpty else { return nil }
            return StudyLabSource(
                id: "notebook-\(notebook.id.uuidString)",
                title: notebook.title,
                subtitle: "Распознанный текст · \(notebook.pages.count) стр.",
                text: text
            )
        }

        let readingSources = books.books.compactMap { book -> StudyLabSource? in
            let notes = bookNotes.items(for: book.id).sorted { $0.page < $1.page }
            guard !notes.isEmpty else { return nil }
            let text = notes.map { "Стр. \($0.page + 1) · \($0.title)\n\($0.body)" }.joined(separator: "\n\n")
            return StudyLabSource(id: "book-" + book.id.uuidString, title: book.title,
                                    subtitle: "Заметки к книге · \(notes.count)", text: text)
        }
        return readingSources + recordingSources + notebookSources
    }

    private var selectedSource: StudyLabSource? {
        sources.first { $0.id == selectedSourceID } ?? sources.first
    }

    private var kindTitle: String {
        switch selectedKind {
        case "explain": return "Объяснение"
        case "concepts": return "Ключевые понятия"
        case "cards": return "Карточки"
        case "exam": return "Экзамен"
        case "quiz": return "Проверочный тест"
        default: return "Конспект"
        }
    }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    introduction

                    if sources.isEmpty {
                        emptySources
                    } else {
                        sourcePicker
                        taskPicker
                        generateButton
                    }

                    if aiHub.isGenerating {
                        HStack(spacing: 10) {
                            ProgressView().tint(Theme.accent)
                            Text("Лаборатория изучает материал…")
                                .font(Theme.serif(15))
                                .foregroundColor(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
                    }

                    if !generatedMarkdown.isEmpty {
                        resultCard
                    }

                    if !saved.items.isEmpty {
                        savedSection
                    }
                }
                .padding(18)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Умная лаборатория")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if selectedSourceID.isEmpty {
                selectedSourceID = sources.first?.id ?? ""
            }
        }
        .onChange(of: sources.map(\.id)) { ids in
            if !ids.contains(selectedSourceID) {
                selectedSourceID = ids.first ?? ""
            }
        }
        .alert("Не удалось обработать материал", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("ОК") { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
        .alert("Удалить сохранённый материал?", isPresented: Binding(
            get: { savedItemToDelete != nil },
            set: { if !$0 { savedItemToDelete = nil } }
        )) {
            Button("Удалить", role: .destructive) {
                if let item = savedItemToDelete { saved.delete(item.id) }
                savedItemToDelete = nil
            }
            Button("Отмена", role: .cancel) { savedItemToDelete = nil }
        } message: {
            Text("Материал будет удалён из библиотеки лаборатории.")
        }
        .fullScreenCover(item: $exam) { session in
            PracticeExamView(session: session)
        }
        .sheet(item: $reviewArtifact) { artifact in
            StudyReviewSessionView(artifact: artifact)
        }
        .tint(Theme.accent)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: "sparkles")
                .font(.system(size: 28, weight: .medium))
                .foregroundColor(Theme.accent)

            Text("Учись глубже.")
                .font(Theme.serif(30, .bold))
                .foregroundColor(Theme.text)

            Text("Выбери расшифровку или распознанный конспект. ИИ превратит материал в понятное объяснение, краткие тезисы, карточки или проверочный тест.")
                .font(.subheadline)
                .foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 2)
    }

    private var emptySources: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Пока нет материалов для изучения", systemImage: "doc.text.magnifyingglass")
                .font(Theme.serif(19, .bold))
                .foregroundColor(Theme.text)
            Text("Сначала расшифруй аудиозапись или распознай рукописный текст в конспекте. После этого материал появится здесь.")
                .font(.subheadline)
                .foregroundColor(Theme.muted)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 17))
    }

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("ИСТОЧНИК")
                .font(.caption.weight(.semibold))
                .tracking(1.1)
                .foregroundColor(Theme.muted)

            Picker("Материал", selection: $selectedSourceID) {
                ForEach(sources) { source in
                    Text(source.title).tag(source.id)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 13))

            if let source = selectedSource {
                Label(source.subtitle, systemImage: "text.alignleft")
                    .font(.caption)
                    .foregroundColor(Theme.muted)
            }
        }
    }

    private var taskPicker: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("ЧТО СОЗДАТЬ")
                .font(.caption.weight(.semibold))
                .tracking(1.1)
                .foregroundColor(Theme.muted)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                taskTile("Конспект", subtitle: "Главное по теме", icon: "text.alignleft", value: "summary")
                taskTile("Объяснение", subtitle: "Простыми словами", icon: "lightbulb", value: "explain")
                taskTile("Карточки", subtitle: "Вопрос — ответ", icon: "rectangle.on.rectangle", value: "cards")
                taskTile("Тест", subtitle: "Проверь знания", icon: "checkmark.seal", value: "quiz")
                taskTile("Экзамен", subtitle: "Без подсказок", icon: "checklist", value: "exam")
                taskTile("Понятия", subtitle: "Термины и определения", icon: "books.vertical", value: "concepts")
            }
        }
    }

    private func taskTile(_ title: String, subtitle: String, icon: String, value: String) -> some View {
        let isSelected = selectedKind == value
        return Button {
            selectedKind = value
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(isSelected ? Theme.accent : Theme.muted)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Theme.serif(16, .bold))
                        .foregroundColor(Theme.text)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(Theme.muted)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(Theme.accent)
                        .font(.caption)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .background(isSelected ? Theme.accentSoft : Theme.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(isSelected ? Theme.accent.opacity(0.55) : Theme.line, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .disabled(aiHub.isGenerating)
    }

    private var generateButton: some View {
        Button(action: generate) {
            HStack(spacing: 9) {
                Image(systemName: "sparkles")
                Text("Создать · \(kindTitle.lowercased())")
                    .font(Theme.serif(17, .bold))
                Spacer()
                Image(systemName: "arrow.right")
            }
            .foregroundColor(.white)
            .padding(.horizontal, 17)
            .padding(.vertical, 15)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .disabled(aiHub.isGenerating || selectedSource == nil || !aiHub.isAIEnabled || !aiHub.hasInstalledModel)
        .opacity(aiHub.isAIEnabled && aiHub.hasInstalledModel ? 1 : 0.55)
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("РЕЗУЛЬТАТ", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .tracking(1)
                    .foregroundColor(Theme.muted)
                Spacer()
                Button {
                    UIPasteboard.general.string = generatedMarkdown
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .accessibilityLabel("Скопировать результат")
            }

            TextField("Название материала", text: $generatedTitle)
                .font(Theme.serif(21, .bold))
                .foregroundColor(Theme.text)

            if selectedKind == "cards" {
                let cards = StudyReviewParser.parse(generatedMarkdown)
                if !cards.isEmpty {
                    Button("Начать экзамен") { exam = PracticeExam(cards: cards.shuffled()) }
                        .buttonStyle(.borderedProminent)
                    QuestionMap(title: generatedSourceTitle, cards: cards)
                }
            }
            NotebookMarkdownView(markdown: generatedMarkdown)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Button {
                    guard let source = selectedSource else { return }
                    let title = generatedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let artifact = StudyLabArtifact(
                        id: generatedArtifactID ?? UUID(),
                        title: title.isEmpty ? "\(source.title) · \(kindTitle)" : title,
                        sourceTitle: generatedSourceTitle.isEmpty ? source.title : generatedSourceTitle,
                        kind: selectedKind,
                        markdown: generatedMarkdown,
                        sourceID: generatedSourceID
                    )
                    generatedArtifactID = artifact.id
                    saved.save(artifact)
                } label: {
                    Label("Сохранить в лаборатории", systemImage: "bookmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)

                if selectedKind == "cards" && !StudyReviewParser.parse(generatedMarkdown).isEmpty {
                    Button {
                        beginReview()
                    } label: {
                        Label("Повторить", systemImage: "rectangle.on.rectangle")
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                }

                Spacer()
                Button {
                    generate()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Создать заново")
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line, lineWidth: 0.8))
    }

    private var savedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("СОХРАНЁННЫЕ МАТЕРИАЛЫ")
                .font(.caption.weight(.semibold))
                .tracking(1)
                .foregroundColor(Theme.muted)

            ForEach(saved.items) { item in
                Button {
                    generatedTitle = item.title
                    generatedSourceTitle = item.sourceTitle
                    selectedKind = item.kind
                    generatedMarkdown = item.markdown
                    generatedSourceID = item.sourceID
                    generatedArtifactID = item.id
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: iconForKind(item.kind))
                            .foregroundColor(Theme.accent)
                            .frame(width: 34, height: 34)
                            .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(Theme.serif(16, .bold))
                                .foregroundColor(Theme.text)
                                .lineLimit(1)
                            Text("\(item.sourceTitle) · \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundColor(Theme.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(Theme.muted)
                    }
                    .padding(11)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        savedItemToDelete = item
                    } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                }
            }
        }
    }

    private func iconForKind(_ kind: String) -> String {
        switch kind {
        case "explain": return "lightbulb"
        case "concepts": return "books.vertical"
        case "cards": return "rectangle.on.rectangle"
        case "quiz": return "checkmark.seal"
        default: return "text.alignleft"
        }
    }

    private func beginReview() {
        guard !StudyReviewParser.parse(generatedMarkdown).isEmpty else {
            errorText = "Не удалось распознать карточки. Попробуй создать их заново."
            return
        }
        let fallbackSource = selectedSource?.title ?? "Учебный материал"
        let title = generatedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let artifact = StudyLabArtifact(
            id: generatedArtifactID ?? UUID(),
            title: title.isEmpty ? "\(fallbackSource) · Карточки" : title,
            sourceTitle: generatedSourceTitle.isEmpty ? fallbackSource : generatedSourceTitle,
            kind: "cards",
            markdown: generatedMarkdown,
            sourceID: generatedSourceID
        )
        generatedArtifactID = artifact.id
        saved.save(artifact)
        reviewArtifact = artifact
    }

    private func generate() {
        guard let source = selectedSource else { return }
        let material = source.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !material.isEmpty else {
            errorText = "В выбранном источнике пока нет распознанного текста."
            return
        }

        generatedMarkdown = ""
        generatedTitle = ""
        generatedSourceTitle = source.title
        generatedSourceID = source.id
        generatedArtifactID = nil

        let instruction: String
        switch selectedKind {
        case "explain":
            instruction = "Объясни материал простыми словами, как внимательный преподаватель. Сохрани точность терминов, добавь последовательные пояснения и один короткий пример только если он следует из материала. Не выдумывай факты. Если в источнике есть пробелы, прямо укажи на них."
        case "concepts":
            instruction = "Выдели ключевые понятия из исходного материала. Для каждого дай точное определение, затем кратко объясни, как понятия связаны. Не добавляй термины, которых нет в материале, если не помечаешь их как дополнительное пояснение."
        case "cards", "exam":
            instruction = "Каждая карточка занимает три строки. Заголовок, вопрос и ответ начинай с новой строки. Создай 8–12 учебных карточек по исходному материалу. Строго используй формат Markdown: ### Карточка 1, **Вопрос:** ..., **Ответ:** .... От простых вопросов к более сложным. Один вопрос — одна проверяемая идея. Не добавляй сведения, которых нет в источнике."
        case "quiz":
            instruction = "Составь проверочный тест из 8 вопросов по исходному материалу. Используй нумерованный список и четыре варианта ответа А–Г для каждого вопроса. В конце создай отдельный раздел «Ответы и объяснения». Правильные ответы должны опираться только на источник. Не раскрывай ответ сразу после вопроса."
        default:
            instruction = "Создай ясный структурированный конспект по исходному материалу: заголовок, основные идеи, важные факты, определения и вывод. Убери повторы и лишние слова, но не теряй важные детали. Не выдумывай сведения. Используй Markdown."
        }

        let requested = selectedKind
        aiHub.runNotebookTask(input: material, instruction: instruction) { result, error in
            if let result = result {
                selectedKind = requested
                if requested == "exam" {
                    let cards = StudyReviewParser.parse(result)
                    guard !cards.isEmpty else {
                        errorText = "Не удалось выделить вопросы и ответы. Повтори генерацию."
                        return
                    }
                    exam = PracticeExam(cards: cards.shuffled())
                    return
                }
                generatedMarkdown = result
                generatedTitle = "\(source.title) · \(kindTitle)"
            }
            if let error = error {
                errorText = error
            }
        }
    }
}

private struct PracticeExam: Identifiable {
    let id = UUID()
    let cards: [StudyReviewCard]
}

private struct PracticeExamView: View {
    let session: PracticeExam
    @Environment(\.dismiss) private var dismiss
    @State private var answers: [String: String] = [:]
    @State private var checked = Set<String>()
    @State private var finished = false
    @State private var confirm = false
    @State private var exiting = false

    var body: some View {
        NavigationStack {
            List {
                if finished {
                    Text("Самопроверка · зачтено \(checked.count) из \(session.cards.count)")
                        .font(Theme.serif(22, .bold))
                    Text("Сравни свои ответы с ответами модели. При сомнениях сверься с исходным материалом.")
                        .font(.subheadline)
                }
                ForEach(session.cards) { card in
                    Section {
                        Text(card.question).font(Theme.serif(18, .bold))
                        if finished {
                            Text(answers[card.id, default: ""].isEmpty ? "Без ответа" : answers[card.id, default: ""])
                            Text("Ответ модели").font(.caption).foregroundColor(.secondary)
                            Text(card.answer)
                            Toggle("Зачесть", isOn: Binding(get: { checked.contains(card.id) }, set: { value in
                                if value { checked.insert(card.id) } else { checked.remove(card.id) }
                            }))
                        } else {
                            TextField("Твой ответ", text: Binding(get: { answers[card.id] ?? "" },
                                set: { answers[card.id] = $0 }), axis: .vertical)
                                .lineLimit(2...10)
                        }
                    }
                }
                if !finished {
                    Button("Завершить экзамен") { confirm = true }
                        .confirmationDialog("Закончить и показать ответы?", isPresented: $confirm, titleVisibility: .visible) {
                            Button("Показать ответы") { finished = true }
                        }
                }
            }
            .navigationTitle(finished ? "Проверка" : "Экзамен")
            .toolbar {
                Button(finished ? "Готово" : "Выйти") {
                    if finished { dismiss() } else { exiting = true }
                }.confirmationDialog("Выйти без сохранения ответов?", isPresented: $exiting, titleVisibility: .visible) {
                    Button("Выйти", role: .destructive) { dismiss() }
                }
            }
        }
    }
}

private struct QuestionMap: View {
    let title: String
    let cards: [StudyReviewCard]
    var body: some View {
        DisclosureGroup("Карта вопросов") {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.headline).padding(10).background(Theme.accentSoft, in: Capsule())
                ForEach(cards) { card in
                    HStack(spacing: 0) {
                        Rectangle().fill(Theme.accent).frame(width: 2)
                        Rectangle().fill(Theme.accent).frame(width: 18, height: 2)
                        DisclosureGroup(card.question) {
                            Text(card.answer).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        }
                        .padding(12).background(Theme.bg, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.vertical, 4)
                    }.padding(.leading, 14)
                }
            }.padding(.top, 8)
        }
    }
}
