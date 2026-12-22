import SwiftUI
import PDFKit

// MARK: - Учебная работа с книгой

struct BookStudyEntry: Codable, Identifiable {
    var id = UUID()
    var page: Int
    var title: String
    var body: String
    var kind: String
    var createdAt = Date()
}

@MainActor
final class BookStudyStore: ObservableObject {
    static let shared = BookStudyStore()
    @Published private(set) var entries: [String: [BookStudyEntry]] = [:]
    @Published var storageError: String?

    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BookStudyNotes.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: [BookStudyEntry]].self, from: data) {
            entries = decoded
        }
    }

    func items(for bookID: UUID) -> [BookStudyEntry] {
        (entries[bookID.uuidString] ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    func add(_ entry: BookStudyEntry, to bookID: UUID) {
        entries[bookID.uuidString, default: []].insert(entry, at: 0)
        persist()
    }

    func delete(_ entry: BookStudyEntry, from bookID: UUID) {
        entries[bookID.uuidString]?.removeAll { $0.id == entry.id }
        persist()
    }

    func removeAll(for bookID: UUID) {
        entries.removeValue(forKey: bookID.uuidString)
        persist()
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: .atomic)
            storageError = nil
        } catch {
            storageError = "Не удалось сохранить заметки к книге. Проверь свободное место и доступ к хранилищу."
        }
    }
}

struct BookStudyPanel: View {
    let book: LibraryBook
    let page: Int

    @ObservedObject private var store = BookStudyStore.shared
    @ObservedObject private var ai = LocalAIHub.shared
    @Environment(\.presentationMode) private var presentation
    @State private var noteTitle = ""
    @State private var noteBody = ""
    @State private var question = ""
    @State private var result = ""
    @State private var errorText: String?
    @State private var selectedSection = 0

    private var pageText: String {
        guard let document = PDFDocument(url: BooksLibraryStore.shared.fileURL(for: book)),
              let pdfPage = document.page(at: page) else { return "" }
        return String((pdfPage.string ?? "").prefix(6500))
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
                    Button("Готово") { presentation.wrappedValue.dismiss() }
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
            if pageText.isEmpty {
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
                            Text("стр. \(item.page + 1)").font(.caption2).foregroundColor(Theme.muted)
                        }
                        Text(item.body)
                            .font(Theme.serif(15))
                            .foregroundColor(Theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Text(item.kind == "ai" ? "Материал ИИ" : "Личная заметка")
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
            HStack(spacing: 8) {
                quickPrompt("Объясни")
                quickPrompt("Краткий конспект")
                quickPrompt("Карточки")
            }
            TextField("Например: объясни главную мысль и термины", text: $question, axis: .vertical)
                .lineLimit(2...4)
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            Button(action: askAI) {
                HStack {
                    if ai.isGenerating { ProgressView().tint(.white) }
                    Text(ai.isGenerating ? "ИИ работает…" : "Спросить ИИ")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(13)
                .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(ai.isGenerating || pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if ai.isGenerating {
                Button("Остановить") { ai.stop() }
                    .font(.caption)
                    .foregroundColor(Theme.accent)
            }
            if !result.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ответ")
                        .font(Theme.serif(20, .bold))
                        .foregroundColor(Theme.text)
                    Text(result)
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
                }
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func quickPrompt(_ title: String) -> some View {
        Button(title) {
            switch title {
            case "Объясни": question = "Объясни основные идеи и сложные термины простыми словами."
            case "Краткий конспект": question = "Составь краткий конспект страницы: главная мысль, ключевые тезисы и вывод."
            default: question = "Создай 5 учебных карточек в формате «Вопрос — Ответ» только по этому тексту."
            }
        }
        .font(.caption.weight(.medium))
        .foregroundColor(Theme.accent)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.accent.opacity(0.10), in: Capsule())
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
        ai.runNotebookTask(
            input: "Книга: \(book.title)\nСтраница: \(page + 1)\n\n\(pageText)",
            instruction: prompt + "\n\nНе повторяй запрос. Не пересказывай его. Выполни задание по материалу. Если данных недостаточно, прямо скажи об этом. Не добавляй сведения, которых нет в тексте.",
            completion: { output, error in
                if let output { result = output }
                if let error { errorText = error }
            }
        )
    }
}
