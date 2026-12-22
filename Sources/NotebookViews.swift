import SwiftUI
import PencilKit

// MARK: - Локальные рукописные конспекты

@MainActor
final class NotebookStore: ObservableObject {
    static let shared = NotebookStore()

    @Published private(set) var notebooks: [Notebook] = []
    @Published var lastError: String?

    private let fm = FileManager.default
    private var unreadableDrawings = Set<String>()
    private var root: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("LectureNotebooks", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private init() { reload() }

    func reload() {
        do {
            let urls = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            let metadataFiles = urls.filter { $0.lastPathComponent.hasSuffix(".json") }
            var loaded: [Notebook] = []
            var damagedCount = 0

            for url in metadataFiles {
                do {
                    let data = try Data(contentsOf: url)
                    loaded.append(try JSONDecoder().decode(Notebook.self, from: data))
                } catch {
                    damagedCount += 1
                }
            }

            notebooks = loaded.sorted { $0.updatedAt > $1.updatedAt }
            if damagedCount > 0 {
                lastError = "Не удалось прочитать \(damagedCount) файл(ов) конспектов. Повреждённые исходники оставлены на устройстве и не перезаписывались."
            }
        } catch {
            lastError = "Не удалось открыть библиотеку конспектов."
        }
    }

    func create(title: String = "Новый конспект") -> UUID? {
        let defaultPaper = UserDefaults.standard.string(forKey: "notebookDefaultPaperStyle") ?? "ruled"
        let firstPage = NotebookPage(title: "Страница 1", paperStyle: defaultPaper)
        let notebook = Notebook(title: title, paperStyle: defaultPaper, pages: [firstPage])
        do {
            try fm.createDirectory(at: folder(notebook.id), withIntermediateDirectories: true)
            try persist(notebook)
            notebooks.insert(notebook, at: 0)
            return notebook.id
        } catch {
            lastError = "Не удалось создать конспект."
            return nil
        }
    }

    func pageForBook(_ book: LibraryBook, index: Int) -> (UUID, UUID)? {
        let key = String(index)
        if let n = notebooks.first(where: { $0.sourceBook == book.id }) {
            if let id = n.sourcePages?[key], n.pages.contains(where: { $0.id == id }) {
                return (n.id, id)
            }
            let page = NotebookPage(title: "Книга · с. \(index + 1)", paperStyle: n.paperStyle)
            update(n.id) {
                $0.pages.append(page)
                var links = $0.sourcePages ?? [:]
                links[key] = page.id
                $0.sourcePages = links
            }
            guard notebooks.contains(where: { $0.id == n.id && $0.sourcePages?[key] == page.id }) else { return nil }
            return (n.id, page.id)
        }
        let style = UserDefaults.standard.string(forKey: "notebookDefaultPaperStyle") ?? "grid"
        let page = NotebookPage(title: "Книга · с. \(index + 1)", paperStyle: style)
        let n = Notebook(title: book.title, paperStyle: style, sourceBook: book.id,
                         sourcePages: [key: page.id], pages: [page])
        do {
            try fm.createDirectory(at: folder(n.id), withIntermediateDirectories: true)
            try persist(n)
            notebooks.insert(n, at: 0)
            return (n.id, page.id)
        } catch {
            lastError = "Не удалось создать конспект книги."
            return nil
        }
    }

    func rename(_ id: UUID, title: String) {
        update(id) { $0.title = title }
    }

    func addPage(to id: UUID) -> UUID? {
        guard let index = notebooks.firstIndex(where: { $0.id == id }) else { return nil }
        let page = NotebookPage(title: "Страница \(notebooks[index].pages.count + 1)", paperStyle: notebooks[index].paperStyle)
        var copy = notebooks[index]
        copy.pages.append(page)
        copy.updatedAt = Date()
        do {
            try persist(copy)
            notebooks[index] = copy
            notebooks.sort { $0.updatedAt > $1.updatedAt }
            return page.id
        } catch {
            lastError = "Не удалось добавить страницу."
            return nil
        }
    }

    func renamePage(_ pageID: UUID, in notebookID: UUID, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        update(notebookID) { notebook in
            guard let index = notebook.pages.firstIndex(where: { $0.id == pageID }) else { return }
            notebook.pages[index].title = clean
        }
    }

    func deletePage(_ pageID: UUID, in notebookID: UUID) -> UUID? {
        guard let index = notebooks.firstIndex(where: { $0.id == notebookID }) else { return nil }
        var copy = notebooks[index]
        guard let next = copy.removePage(pageID) else { return nil }
        copy.updatedAt = Date()
        do {
            // Commit the index first; a failed write must never remove the ink.
            try persist(copy)
            notebooks[index] = copy
            notebooks.sort { $0.updatedAt > $1.updatedAt }
        } catch {
            lastError = "Не удалось удалить страницу. Рукопись сохранена."
            return nil
        }
        let url = drawingURL(notebookID, pageID)
        if fm.fileExists(atPath: url.path) {
            do { try fm.removeItem(at: url) }
            catch { lastError = "Страница удалена, но её файл не удалось очистить." }
        }
        return next
    }

    func updatePaper(_ style: String, in id: UUID, pageID: UUID? = nil) {
        update(id) { notebook in
            if let pageID = pageID {
                guard let pageIndex = notebook.pages.firstIndex(where: { $0.id == pageID }) else { return }
                // A page-specific template must not silently change the default
                // template used when the user creates the next page.
                notebook.pages[pageIndex].paperStyle = style
            } else {
                notebook.paperStyle = style
            }
        }
    }

    func saveRecognizedText(_ text: String, in notebookID: UUID, pageID: UUID) {
        update(notebookID) { notebook in
            guard let index = notebook.pages.firstIndex(where: { $0.id == pageID }) else { return }
            notebook.pages[index].recognizedText = text
        }
    }

    func delete(_ id: UUID) {
        do {
            let metadataFile = metadataURL(id)
            if fm.fileExists(atPath: metadataFile.path) {
                try fm.removeItem(at: metadataFile)
            }
            notebooks.removeAll { $0.id == id }
        } catch {
            lastError = "Не удалось удалить конспект. Все страницы сохранены."
            return
        }
        let drawingFolder = folder(id)
        if fm.fileExists(atPath: drawingFolder.path) {
            do { try fm.removeItem(at: drawingFolder) }
            catch { lastError = "Конспект удалён, но его файлы не удалось очистить." }
        }
    }

    func drawing(notebookID: UUID, pageID: UUID) -> PKDrawing {
        let url = drawingURL(notebookID, pageID)
        let key = "\(notebookID.uuidString)/\(pageID.uuidString)"
        guard fm.fileExists(atPath: url.path) else {
            unreadableDrawings.remove(key)
            return PKDrawing()
        }

        do {
            let data = try Data(contentsOf: url)
            let drawing = try PKDrawing(data: data)
            unreadableDrawings.remove(key)
            return drawing
        } catch {
            unreadableDrawings.insert(key)
            lastError = "Не удалось прочитать рукописную страницу. Исходный файл сохранён; новые штрихи не будут записаны поверх повреждённых данных."
            return PKDrawing()
        }
    }

    func save(_ drawing: PKDrawing, notebookID: UUID, pageID: UUID) {
        guard notebooks.contains(where: { $0.id == notebookID && $0.pages.contains(where: { $0.id == pageID }) }) else { return }
        let key = "\(notebookID.uuidString)/\(pageID.uuidString)"
        guard !unreadableDrawings.contains(key) else {
            lastError = "Сохранение заблокировано: сначала восстановите исходный файл рукописной страницы."
            return
        }
        do {
            // Selecting another page also updates the SwiftUI binding. Avoid treating
            // that initial load as a real edit or clearing its saved OCR text.
            guard self.drawing(notebookID: notebookID, pageID: pageID) != drawing,
                  !unreadableDrawings.contains(key) else { return }

            let data = drawing.dataRepresentation()
            try data.write(to: drawingURL(notebookID, pageID), options: .atomic)
            unreadableDrawings.remove(key)
            // A genuine drawing edit invalidates the previous OCR result.
            if let notebook = notebooks.first(where: { $0.id == notebookID }),
               let page = notebook.pages.first(where: { $0.id == pageID }),
               !page.recognizedText.isEmpty || Date().timeIntervalSince(notebook.updatedAt) >= 10 {
                update(notebookID) { notebook in
                    guard let index = notebook.pages.firstIndex(where: { $0.id == pageID }) else { return }
                    notebook.pages[index].recognizedText = ""
                }
            }
        } catch {
            lastError = "Не удалось сохранить рукописную страницу."
        }
    }

    private func update(_ id: UUID, change: (inout Notebook) -> Void) {
        guard let index = notebooks.firstIndex(where: { $0.id == id }) else { return }
        var copy = notebooks[index]
        change(&copy)
        copy.updatedAt = Date()
        do {
            try persist(copy)
            notebooks[index] = copy
            notebooks.sort { $0.updatedAt > $1.updatedAt }
        } catch {
            lastError = "Не удалось сохранить изменения."
        }
    }

    private func persist(_ notebook: Notebook) throws {
        try JSONEncoder().encode(notebook).write(to: metadataURL(notebook.id), options: .atomic)
    }

    private func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func metadataURL(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString + ".json")
    }

    private func drawingURL(_ notebookID: UUID, _ pageID: UUID) -> URL {
        folder(notebookID).appendingPathComponent(pageID.uuidString + ".drawing")
    }
}

// MARK: - Библиотека конспектов (только iPad)

struct NotebookLibraryView: View {
    let selection: String
    let open: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = NotebookStore.shared
    @State private var renaming: Notebook?
    @State private var showCreate = false
    @State private var newTitle = ""
    @State private var notebookToDelete: Notebook?

    @State private var search = ""
    private var matches: [Notebook] {
        store.notebooks.filter { n in
            search.isEmpty || n.title.localizedCaseInsensitiveContains(search) ||
            n.pages.contains { $0.recognizedText.localizedCaseInsensitiveContains(search) }
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 16)]

    var body: some View {
        NavigationView {
            ZStack {
                Theme.bg.ignoresSafeArea()
                ScrollView {
                    if store.notebooks.isEmpty {
                        VStack(spacing: 14) {
                            Image(systemName: "book.closed")
                                .font(.system(size: 42))
                                .foregroundColor(Theme.accent)
                            Text("Твои конспекты")
                                .font(Theme.serif(24, .bold))
                                .foregroundColor(Theme.text)
                            Text("Создай первый блокнот. Рукописные страницы будут сохраняться прямо на устройстве.")
                                .font(.body)
                                .multilineTextAlignment(.center)
                                .foregroundColor(Theme.muted)
                                .frame(maxWidth: 420)
                            Button { showCreate = true } label: {
                                Label("Создать конспект", systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                        }
                        .frame(maxWidth: .infinity, minHeight: 420)
                        .padding()
                    } else {
                        if matches.isEmpty { Text("Ничего не найдено").foregroundColor(Theme.muted).padding() }
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(matches) { notebook in
                                Button { open(notebook.id) } label: {
                                    NotebookCard(notebook: notebook)
                                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(selection == notebook.id.uuidString ? Theme.accent : Color.clear))
                                }
                                .buttonStyle(ElasticPressStyle())
                                .contextMenu {
                                    Button {
                                        newTitle = notebook.title
                                        renaming = notebook
                                    } label: {
                                        Label("Переименовать", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        notebookToDelete = notebook
                                    } label: {
                                        Label("Удалить", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(20)
                    }
                }
            }
            .navigationTitle("Конспекты")
            .searchable(text: $search, prompt: "Название или распознанный текст")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { newTitle = ""; showCreate = true } label: {
                        Label("Новый конспект", systemImage: "plus")
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .sheet(isPresented: $showCreate) {
            NavigationView {
                Form {
                    Section("Название") {
                        TextField("Например, Физика", text: $newTitle)
                    }
                }
                .navigationTitle("Новый конспект")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { showCreate = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Создать") {
                            let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let id = store.create(title: title.isEmpty ? "Новый конспект" : title) {
                                showCreate = false
                                open(id)
                            }
                        }
                    }
                }
            }
        }
        .alert("Переименовать конспект", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { item in
            TextField("Название", text: $newTitle)
            Button("Сохранить") {
                let cleaned = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { store.rename(item.id, title: cleaned) }
            }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить конспект?", isPresented: Binding(
            get: { notebookToDelete != nil },
            set: { if !$0 { notebookToDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let notebook = notebookToDelete {
                    store.delete(notebook.id)
                }
                notebookToDelete = nil
            }
            Button("Отмена", role: .cancel) { notebookToDelete = nil }
        } message: {
            Text("Конспект и все его страницы будут удалены с устройства.")
        }
        .alert("Конспекты", isPresented: Binding(
            get: { store.lastError != nil },
            set: { if !$0 { store.lastError = nil } }
        )) {
            Button("ОК") { store.lastError = nil }
        } message: {
            Text(store.lastError ?? "")
        }
    }
}

private struct NotebookCard: View {
    let notebook: Notebook

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let first = notebook.pages.first {
                InkThumbnail(notebookID: notebook.id, page: first)
                    .frame(height: 114)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.line))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(notebook.title)
                    .font(.headline)
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text("\(notebook.pages.count) стр. · Изменён \(notebook.updatedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundColor(Theme.muted)
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line, lineWidth: 0.8))
    }
}

// MARK: - Редактор Apple Pencil

struct NotebookEditorView: View {
    @Environment(\.appMotion) private var motion
    let notebookID: UUID
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = NotebookStore.shared
    @ObservedObject private var aiHub = LocalAIHub.shared
    @State private var overview = false
    @State private var focus = false
    @State private var reloadInk = UUID()
    @State private var linkedBook: LibraryBook?
    @State private var selectedPageID: UUID?
    @State private var drawing = PKDrawing()
    @State private var title = ""
    @State private var showAssistantInfo = false
    @AppStorage("notebookAssistantTask") private var assistantTask = "summary"
    @AppStorage("notebookRecognitionMode") private var recognitionMode = "auto"
    @AppStorage("notebookAIDetail") private var aiDetail = "balanced"
    @AppStorage("notebookAIIncludeDefinitions") private var includeDefinitions = true
    @AppStorage("notebookAIIncludeExamples") private var includeExamples = true
    @State private var assistantDisplayMode = "formatted"
    @State private var assistantResult = ""
    @State private var assistantError: String?
    @State private var paperStyle = "ruled"
    @State private var recognizedText = ""
    @State private var showRecognizedText = false
    @State private var isRecognizing = false
    @State private var isExporting = false
    @State private var exportedPDF: ExportedNotebookPDF?
    @State private var exportError: String?

    private func saveTitle() {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let notebook, !clean.isEmpty, clean != notebook.title { store.rename(notebookID, title: clean) }
    }

    private var notebook: Notebook? { store.notebooks.first { $0.id == notebookID } }
    private var page: NotebookPage? { notebook?.pages.first { $0.id == selectedPageID } }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if let notebook = notebook {
                    if !focus {
                    ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        TextField("Название конспекта", text: $title)
                            .font(Theme.serif(21, .bold)).frame(minWidth: 170)
                            .onSubmit { saveTitle() }
                        Spacer()
                        Menu {
                            Button { setPaper("blank") } label: { Label("Чистый лист", systemImage: "doc") }
                            Button { setPaper("ruled") } label: { Label("В линейку", systemImage: "text.alignleft") }
                            Button { setPaper("grid") } label: { Label("В клетку", systemImage: "grid") }
                            Button { setPaper("dots") } label: { Label("В точку", systemImage: "circle.grid.3x3") }
                            Button { setPaper("millimeter") } label: { Label("Миллиметровка", systemImage: "square.grid.4x3.fill") }
                        } label: {
                            Image(systemName: "doc.text")
                                .font(.title3)
                        }
                        Menu {
                            Button("Автоопределение") { recognitionMode = "auto" }
                            Button("Русский") { recognitionMode = "ru" }
                            Button("English") { recognitionMode = "en" }
                            Button("Русский + English") { recognitionMode = "mixed" }
                        } label: {
                            Image(systemName: "character.book.closed").font(.title3)
                        }
                        .accessibilityLabel("Язык распознавания")
                        Button {
                            recognizeCurrentPage()
                        } label: {
                            if isRecognizing {
                                ProgressView()
                            } else {
                                Image(systemName: "text.viewfinder").font(.title3)
                            }
                        }
                        .disabled(isRecognizing || page == nil)
                        .accessibilityLabel("Распознать рукопись")
                        Button {
                            exportNotebookPDF()
                        } label: {
                            if isExporting {
                                ProgressView()
                            } else {
                                Image(systemName: "square.and.arrow.up").font(.title3)
                            }
                        }
                        .disabled(isExporting)
                        .accessibilityLabel("Экспортировать PDF")
                        Button { showAssistantInfo = true } label: {
                            Image(systemName: "sparkles").font(.title3)
                        }
                        .accessibilityLabel("ИИ-помощник")
                        .sheet(isPresented: $showAssistantInfo) {
                                    NavigationView {
                                        VStack(alignment: .leading, spacing: 14) {
                                            Picker("Задача", selection: $assistantTask) {
                                                Text("Краткий конспект").tag("summary")
                                                Text("Объяснить проще").tag("explain")
                                                Text("Ключевые понятия").tag("concepts")
                                                Text("Карточки для повторения").tag("cards")
                                                Text("Вопросы для проверки").tag("questions")
                                            }
                                            .pickerStyle(.menu)
                        
                                            if recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                Text("Сначала распознай рукопись на текущей странице — затем ИИ сможет работать с её текстом.")
                                                    .font(.subheadline)
                                                    .foregroundColor(Theme.muted)
                                            } else {
                                                Text("ИИ обработает распознанный текст текущей страницы. Модель работает локально на устройстве.")
                                                    .font(.caption)
                                                    .foregroundColor(Theme.muted)
                                            }
                        
                                            if aiHub.isGenerating {
                                                ProgressView("ИИ готовит результат…")
                                                    .tint(Theme.accent)
                                            }
                        
                                            Picker("Отображение", selection: $assistantDisplayMode) {
                                                Text("Просмотр").tag("formatted")
                                                Text("Markdown").tag("source")
                                            }
                                            .pickerStyle(.segmented)

                                            Group {
                                                if assistantDisplayMode == "formatted" {
                                                    ScrollView {
                                                        Group {
                                                            if aiHub.isGenerating {
                                                                NotebookMarkdownView(markdown: assistantResult)
                                                                    .font(.system(size: 16))
                                                                    .foregroundColor(Theme.text)
                                                                    .textSelection(.enabled)
                                                                    .fixedSize(horizontal: false, vertical: true)
                                                            } else {
                                                                NotebookMarkdownView(markdown: assistantResult)
                                                            }
                                                        }
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                        .padding(12)
                                                    }
                                                } else {
                                                    TextEditor(text: $assistantResult)
                                                        .font(.system(.body, design: .monospaced))
                                                        .padding(8)
                                                }
                                            }
                                            .frame(minHeight: 220, maxHeight: 360)
                                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                        
                                            if let assistantError = assistantError {
                                                Text(assistantError)
                                                    .font(.footnote)
                                                    .foregroundColor(.red)
                                            }
                        
                                            HStack(spacing: 12) {
                                                Button {
                                                    runNotebookAssistant()
                                                } label: {
                                                    Label("Создать", systemImage: "sparkles")
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .tint(Theme.accent)
                                                .disabled(aiHub.isGenerating || recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        
                                                Button {
                                                    UIPasteboard.general.string = assistantResult
                                                } label: {
                                                    Label("Копировать", systemImage: "doc.on.doc")
                                                }
                                                .disabled(assistantResult.isEmpty)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding()
                                        .navigationTitle("ИИ-помощник")
                                        .navigationBarTitleDisplayMode(.inline)
                                        .toolbar {
                                            ToolbarItem(placement: .navigationBarTrailing) {
                                                Button("Готово") {
                                                    if aiHub.activeRecID == "notebook" { aiHub.stop() }
                                                    showAssistantInfo = false
                                                }
                                            }
                                        }
                                        .onChange(of: aiHub.streamingText) { value in
                                            if aiHub.activeRecID == "notebook" { assistantResult = value }
                                        }
                                    }
                                }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    }
                    .transition(motion.entrance(from: .top))

                    HStack {
                        Button { overview = true } label: {
                            Label(page?.title ?? "Страницы", systemImage: "square.grid.2x2")
                        }.lineLimit(1)
                        .sheet(isPresented: $overview) {
                            NotebookOverview(notebookID: notebook.id, current: selectedPageID, select: selectPage)
                        }
                        Spacer()
                        Text("\(notebook.pages.firstIndex(where: { $0.id == selectedPageID }).map { $0 + 1 } ?? 1) из \(notebook.pages.count)")
                            .font(.caption)
                            .foregroundColor(Theme.muted)
                        Button {
                            if let id = store.addPage(to: notebookID) { selectPage(id) }
                        } label: {
                            Label("Новая страница", systemImage: "plus")
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Theme.surface)
                    .transition(motion.entrance(from: .top))

                    }
                    if let id = selectedPageID {
                        InkDesk(initial: drawing, paper: paperStyle) { value in
                            store.save(value, notebookID: notebookID, pageID: id)
                            if selectedPageID == id && drawing != value {
                                drawing = value
                                recognizedText = ""
                                assistantResult = ""
                            }
                        }.id(id.uuidString + reloadInk.uuidString)
                    }
                } else {
                    Text("Конспект не найден.")
                        .foregroundColor(Theme.muted)
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Готово") {
                        saveTitle()
                        if let onClose { onClose() } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { withAnimation(motion.panel) { focus.toggle() } } label: {
                        Image(systemName: focus ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }.accessibilityLabel(focus ? "Вернуть панели" : "Увеличить рабочую область")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let bookID = notebook?.sourceBook,
                       let book = BooksLibraryStore.shared.books.first(where: { $0.id == bookID }),
                       let link = notebook?.sourcePages?.first(where: { $0.value == selectedPageID }),
                       let number = Int(link.key) {
                        Button {
                            var copy = book
                            copy.lastPage = number
                            linkedBook = copy
                        } label: { Label("К странице книги", systemImage: "book") }
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear {
            if let notebook = notebook {
                title = notebook.title
                paperStyle = notebook.paperStyle
                let saved = UserDefaults.standard.string(forKey: "page." + notebookID.uuidString)
                selectPage(notebook.pages.first(where: { $0.id.uuidString == saved })?.id ?? notebook.pages.first?.id)
            }
        }
        .onDisappear { saveTitle() }
        .onChange(of: notebook?.title) { if let value = $0 { title = value } }
        .fullScreenCover(item: $linkedBook, onDismiss: { selectPage(selectedPageID); reloadInk = UUID() }) { book in
            BookReaderView(book: book)
        }
        .sheet(isPresented: $showRecognizedText) {
            NavigationView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Распознанный текст")
                        .font(.headline)
                    TextEditor(text: $recognizedText)
                        .font(.body)
                        .padding(8)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                    Text("Распознавание выполняется на устройстве. Результат можно исправить перед копированием.")
                        .font(.caption)
                        .foregroundColor(Theme.muted)
                }
                .padding()
                .navigationTitle("Текст страницы")
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Готово") {
                            if let pageID = selectedPageID {
                                store.saveRecognizedText(recognizedText, in: notebookID, pageID: pageID)
                            }
                            showRecognizedText = false
                        }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            UIPasteboard.general.string = recognizedText
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                    }
                }
            }
        }
        .sheet(item: $exportedPDF) { item in
            NotebookPDFShareSheet(url: item.url)
        }
        .alert("Конспекты", isPresented: Binding(
            get: { exportError != nil || store.lastError != nil },
            set: { if !$0 { exportError = nil; store.lastError = nil } }
        )) {
            Button("ОК") { exportError = nil }
        } message: {
            Text(exportError ?? store.lastError ?? "")
        }
    }

    private func selectPage(_ id: UUID?) {
        selectedPageID = id
        assistantResult = ""
        UserDefaults.standard.set(id?.uuidString, forKey: "page." + notebookID.uuidString)
        if let id = id {
            drawing = store.drawing(notebookID: notebookID, pageID: id)
            if let selected = notebook?.pages.first(where: { $0.id == id }) {
                paperStyle = selected.paperStyle
                recognizedText = selected.recognizedText
            }
        } else {
            drawing = PKDrawing()
            recognizedText = ""
        }
    }

    private func setPaper(_ style: String) {
        paperStyle = style
        store.updatePaper(style, in: notebookID, pageID: selectedPageID)
    }

    private var recognitionLanguages: [String] {
        switch recognitionMode {
        case "ru": return ["ru-RU"]
        case "en": return ["en-US"]
        case "mixed": return ["ru-RU", "en-US"]
        default:
            let preferred = Locale.preferredLanguages.first ?? "ru-RU"
            let first = preferred.lowercased().hasPrefix("en") ? "en-US" : "ru-RU"
            return [first, first == "ru-RU" ? "en-US" : "ru-RU"]
        }
    }

    private func recognizeCurrentPage() {
        guard let pageID = selectedPageID else { return }
        let snapshot = drawing
        isRecognizing = true
        Task {
            do {
                let text = try await NotebookHandwritingRecognizer.recognize(
                    snapshot,
                    languages: recognitionLanguages
                )
                await MainActor.run {
                    isRecognizing = false
                    guard store.drawing(notebookID: notebookID, pageID: pageID) == snapshot else { return }
                    store.saveRecognizedText(text, in: notebookID, pageID: pageID)
                    isRecognizing = false
                    // The user may have navigated while Vision was processing.
                    // Never display the previous page's result over a different page.
                    guard selectedPageID == pageID else { return }
                    recognizedText = text
                    showRecognizedText = true
                }
            } catch {
                await MainActor.run {
                    isRecognizing = false
                    exportError = "Не удалось распознать рукопись: \(error.localizedDescription)"
                }
            }
        }
    }

    private func runNotebookAssistant() {
        assistantError = nil
        assistantResult = ""

        var instruction: String
        switch assistantTask {
        case "explain":
            instruction = "Объясни материал простыми словами, сохранив важные термины и смысл."
        case "concepts":
            instruction = "Выдели ключевые понятия и дай каждому короткое точное определение."
        case "cards":
            instruction = "Создай карточки для повторения в формате «Вопрос — Ответ», от простых к сложным."
        case "questions":
            instruction = "Составь 8 вопросов для самопроверки по материалу, а в конце приведи ответы отдельным блоком."
        default:
            instruction = "Составь структурированный краткий конспект с заголовками и ключевыми тезисами."
        }

        if assistantTask == "summary" {
            let detail: String
            switch aiDetail {
            case "concise":
                detail = "Сделай конспект кратким: только основные идеи и необходимые факты."
            case "detailed":
                detail = "Сделай подробный конспект: раскрой важные связи, этапы и пояснения, не превращая его в дословную расшифровку."
            default:
                detail = "Соблюдай сбалансированную подробность: достаточно объяснений для понимания без второстепенных деталей."
            }
            instruction += "\n\nПОДРОБНОСТЬ: \(detail)"
            if includeDefinitions {
                instruction += "\nДобавляй точные определения ключевых терминов, если они присутствуют или объясняются в исходном материале."
            }
            if includeExamples {
                instruction += "\nВключай полезные примеры из исходного материала; не выдумывай новые примеры от имени преподавателя."
            }
        }

        aiHub.runNotebookTask(input: recognizedText, instruction: instruction) { result, error in
            if let result = result { assistantResult = result }
            if let error = error { assistantError = error }
        }
    }

    private func exportNotebookPDF() {
        guard let notebook = notebook else { return }
        isExporting = true
        Task {
            do {
                let url = try await NotebookPDFExporter.export(
                    notebook: notebook,
                    store: store,
                    languages: recognitionLanguages
                )
                await MainActor.run {
                    isExporting = false
                    exportedPDF = ExportedNotebookPDF(url: url)
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    exportError = "Не удалось создать PDF: \(error.localizedDescription)"
                }
            }
        }
    }
}
