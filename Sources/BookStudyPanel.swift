import SwiftUI
import PDFKit
import Vision

// MARK: - Учебная работа с книгой

@MainActor
final class BookStudyStore: ObservableObject {
    static let shared = BookStudyStore()
    @Published private(set) var entries: [String: [BookStudyEntry]] = [:]
    @Published var storageError: String?

    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BookStudyNotes.json")
    }

    private var unreadable = false
    private init() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            entries = try JSONDecoder().decode([String: [BookStudyEntry]].self, from: Data(contentsOf: fileURL))
        } catch {
            unreadable = true
            storageError = "Не удалось открыть заметки. Исходный файл сохранён."
        }
    }

    func items(for bookID: UUID) -> [BookStudyEntry] {
        (entries[bookID.uuidString] ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    func add(_ entry: BookStudyEntry, to bookID: UUID) {
        var next = entries
        next[bookID.uuidString, default: []].insert(entry, at: 0)
        persist(next)
    }

    func delete(_ entry: BookStudyEntry, from bookID: UUID) {
        var next = entries
        next[bookID.uuidString]?.removeAll { $0.id == entry.id }
        persist(next)
    }

    func removeAll(for bookID: UUID) {
        var next = entries
        next.removeValue(forKey: bookID.uuidString)
        persist(next)
    }

    private func persist(_ next: [String: [BookStudyEntry]]) {
        guard !unreadable else {
            storageError = "Сохранение приостановлено, чтобы не перезаписать повреждённый файл заметок."
            return
        }
        do {
            let data = try JSONEncoder().encode(next)
            try data.write(to: fileURL, options: .atomic)
            entries = next
            storageError = nil
        } catch {
            storageError = "Не удалось сохранить заметки к книге. Проверь свободное место и доступ к хранилищу."
        }
    }
}

struct BookStudyPanel: View {
    let book: LibraryBook
    let page: Int
    let excerpt: String?
    let close: () -> Void
    let navigate: (Int) -> Void

    @ObservedObject private var store = BookStudyStore.shared
    @ObservedObject private var ai = LocalAIHub.shared
    @State private var requestID = "book-" + UUID().uuidString
    @State private var studySaveID = UUID()
    @State private var savedToStudy = false
    @State private var promptKind = "explain"
    @State private var resultKind = "explain"
    @State private var noteTitle = ""
    @State private var noteBody = ""
    @State private var question = ""
    @State private var result = ""
    @State private var errorText: String?
    @State private var selectedSection = 1

    @State private var pageText = ""
    @State private var loadingPage = true
    @State private var scanned = false

    nonisolated private static func extract(_ url: URL, index: Int) async throws -> (String, Bool) {
        guard let pdf = PDFDocument(url: url), let page = pdf.page(at: index) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return (String(text.prefix(6500)), false) }
        try Task.checkCancellation()
        let box = page.bounds(for: .cropBox)
        let ratio = 1800 / max(1, max(box.width, box.height))
        let size = CGSize(width: box.width * ratio, height: box.height * ratio)
        guard let image = page.thumbnail(of: size, for: .cropBox).cgImage else { return ("", true) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return (String(lines.joined(separator: "\n").prefix(6500)), true)
    }

    private var notes: [BookStudyEntry] { store.items(for: book.id) }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    pageContext
                    sectionPicker
                    if selectedSection == 0 { notesSection }
                    else { assistantSection }
                }
                .padding(18)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.bg)
            .navigationTitle("Работа с книгой")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Готово") { close() }
                }
            }
            .alert("Не удалось выполнить запрос", isPresented: Binding(
                get: { errorText != nil },
                set: { if !$0 { errorText = nil } }
            )) {
                Button("Понятно", role: .cancel) { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onDisappear { if ai.activeRecID == requestID { ai.stop() } }
        .task(id: page) {
            defer { loadingPage = false }
            if let excerpt {
                pageText = String(excerpt.prefix(6500))
                selectedSection = 1
                return
            }
            do {
                let extracted = try await Self.extract(BooksLibraryStore.shared.fileURL(for: book), index: page)
                pageText = extracted.0
                scanned = extracted.1
            } catch {
                if !Task.isCancelled { errorText = "Не удалось прочитать страницу." }
            }
        }
        .onChange(of: store.storageError) { value in
            if let value { errorText = value }
        }
    }

    private var pageContext: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(book.title)
                .font(Theme.serif(21, .bold))
                .foregroundColor(Theme.text)
            Text("Страница \(page + 1) · Материал обрабатывается локально")
                .font(.caption)
                .foregroundColor(Theme.muted)
            if loadingPage {
                ProgressView("Извлекаю текст…")
            } else if !pageText.isEmpty {
                DisclosureGroup(scanned ? "Текст скана · проверь распознавание" : "Текст для ИИ") {
                    TextEditor(text: $pageText).frame(height: 145)
                    Button("Вставить в заметку") {
                        noteBody += (noteBody.isEmpty ? "" : "\n") + pageText
                        selectedSection = 0
                    }
                }
            } else {
                Label("В этой странице PDF нет извлекаемого текста. Можно добавить заметку вручную.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundColor(Theme.muted)
                    .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var sectionPicker: some View {
        HStack(spacing: 8) {
            sectionButton("Заметки", value: 0)
            sectionButton("ИИ-помощник", value: 1)
        }
    }

    private func sectionButton(_ title: String, value: Int) -> some View {
        Button { selectedSection = value } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(selectedSection == value ? .white : Theme.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(selectedSection == value ? Theme.accent : Theme.surface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Новая заметка")
                .font(Theme.serif(20, .bold))
                .foregroundColor(Theme.text)
            TextField("Заголовок", text: $noteTitle)
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            TextEditor(text: $noteBody)
                .font(Theme.serif(16))
                .frame(minHeight: 115)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            Button {
                let body = noteBody.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { return }
                store.add(BookStudyEntry(
                    page: page,
                    title: noteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Заметка к странице \(page + 1)" : noteTitle,
                    body: body,
                    kind: "note"
                ), to: book.id)
                guard store.storageError == nil else { errorText = store.storageError; return }
                noteTitle = ""
                noteBody = ""
            } label: {
                Label("Сохранить заметку", systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(13)
                    .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)

            if !notes.isEmpty {
                Text("Сохранённое")
                    .font(Theme.serif(20, .bold))
                    .foregroundColor(Theme.text)
                    .padding(.top, 8)
                ForEach(notes) { item in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(item.title).font(.headline).foregroundColor(Theme.text)
                            Spacer()
                            Button("К стр. \(item.page + 1)") {
                                navigate(item.page)
                                close()
                            }.font(.caption)
                        }
                        Text(item.body)
                            .font(Theme.serif(15))
                            .foregroundColor(Theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Text(item.kind == "ai" ? "Материал ИИ" : (item.kind == "quote" ? "Цитата" : "Личная заметка"))
                                .font(.caption2).foregroundColor(Theme.muted)
                            Spacer()
                            Button(role: .destructive) {
                                store.delete(item, from: book.id)
                            } label: {
                                Image(systemName: "trash").font(.caption)
                            }
                        }
                    }
                    .padding(13)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    private var assistantSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Что разобрать на этой странице?")
                .font(Theme.serif(20, .bold))
                .foregroundColor(Theme.text)
            Text("ИИ получит только извлечённый текст текущей страницы, а не всю книгу. Обработка выполняется установленной локальной моделью.")
                .font(.caption)
                .foregroundColor(Theme.muted)
            Menu("Задание") {
                quickPrompt("Объясни", "explain", "Объясни основные идеи и сложные термины простыми словами.")
                quickPrompt("Краткий конспект", "summary", "Составь краткий конспект страницы.")
                quickPrompt("Карточки", "cards", #"Создай 3–5 карточек. Верни JSON-массив [{"question":"Вопрос","answer":"Ответ"}]."#)
                quickPrompt("Тест", "quiz", "Составь тест с вариантами и ключом ответов в конце.")
                quickPrompt("Перевод", "explain", "Переведи на русский, а если источник на русском — на английский.")
                quickPrompt("Разбор формул", "explain", "Объясни формулы, обозначения и промежуточные шаги.")
            }
            TextField("Например: объясни главную мысль и термины", text: $question, axis: .vertical)
                .lineLimit(2...4)
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            Button(action: askAI) {
                HStack {
                    if ai.activeRecID == requestID { ProgressView().tint(.white) }
                    Text(ai.activeRecID == requestID ? "ИИ работает…" : "Спросить ИИ")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(13)
                .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(ai.isGenerating || pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if ai.activeRecID == requestID {
                Button("Остановить") { ai.stop() }
                    .font(.caption)
                    .foregroundColor(Theme.accent)
            }
            if !result.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ответ")
                        .font(Theme.serif(20, .bold))
                        .foregroundColor(Theme.text)
                    NotebookMarkdownView(markdown: result)
                        .font(Theme.serif(16))
                        .foregroundColor(Theme.text)
                        .textSelection(.enabled)
                    Button {
                        store.add(BookStudyEntry(
                            page: page,
                            title: question.isEmpty ? "Разбор страницы \(page + 1)" : String(question.prefix(70)),
                            body: result,
                            kind: "ai"
                        ), to: book.id)
                    } label: {
                        Label("Сохранить в заметки", systemImage: "bookmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Theme.accent)
                    }
                    Button {
                        let artifact = StudyLabArtifact(
                            id: studySaveID, title: "Стр. \(page + 1) · \(book.title)",
                            sourceTitle: "\(book.title) · стр. \(page + 1)", kind: resultKind,
                            markdown: result, sourceID: "book-\(book.id.uuidString)#page=\(page + 1)"
                        )
                        savedToStudy = StudyLabStore.shared.save(artifact)
                        if !savedToStudy { errorText = "Не удалось сохранить материал в учебном центре." }
                    } label: {
                        Label(savedToStudy ? "Сохранено в учебном центре" : "В учебный центр",
                              systemImage: savedToStudy ? "checkmark" : "graduationcap")
                    }
                    .disabled(savedToStudy)
                }
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func quickPrompt(_ title: String, _ kind: String, _ text: String) -> some View {
        Button(title) {
            question = text
            promptKind = kind
        }
    }
    private func askAI() {
        let prompt = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            errorText = "Напиши, что нужно сделать с текстом страницы."
            return
        }
        guard !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorText = "В PDF не удалось извлечь текст этой страницы."
            return
        }
        result = ""
        savedToStudy = false
        studySaveID = UUID()
        let kind = promptKind
        ai.runNotebookTask(
            input: "Книга: \(book.title)\nСтраница: \(page + 1)\n\n\(pageText)",
            instruction: prompt + "\n\nНе повторяй запрос. Не пересказывай его. Выполни задание по материалу. Если данных недостаточно, прямо скажи об этом. Не добавляй сведения, которых нет в тексте.",
            requestID: requestID,
            completion: { output, error in
                if let output {
                    if kind == "cards" {
                        let cards = StudyReviewParser.parseGenerated(output)
                        guard !cards.isEmpty else {
                            errorText = "Модель не вернула полные карточки."
                            return
                        }
                        result = StudyReviewParser.markdown(for: cards)
                    } else {
                        result = output
                    }
                    resultKind = kind
                }
                if let error { errorText = error }
            }
        )
    }
}
