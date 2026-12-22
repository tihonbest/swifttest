import SwiftUI
import PDFKit
import UniformTypeIdentifiers

// MARK: - Локальная библиотека книг (PDF)

@MainActor
final class BooksLibraryStore: ObservableObject {
    static let shared = BooksLibraryStore()

    @Published private(set) var books: [LibraryBook] = []
    @Published var errorMessage: String?

    private let fileManager = FileManager.default
    private let metadataName = "BooksLibrary.json"
    private var metadataLoadFailed = false

    private init() { load() }

    private var booksDirectory: URL {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Books", isDirectory: true)
    }

    private var metadataURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(metadataName)
    }

    func fileURL(for book: LibraryBook) -> URL {
        booksDirectory.appendingPathComponent(book.fileName)
    }

    func coverURL(for book: LibraryBook) -> URL? {
        guard let name = book.coverFileName else { return nil }
        return booksDirectory.appendingPathComponent(name)
    }

    func importPDFs(_ urls: [URL]) {
        do {
            try fileManager.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        for sourceURL in urls {
            let hasAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { sourceURL.stopAccessingSecurityScopedResource() }
            }

            do {
                guard let document = PDFDocument(url: sourceURL), document.pageCount > 0 else {
                    throw BooksError.invalidPDF(sourceURL.lastPathComponent)
                }

                let safeName = UUID().uuidString + "-" + sourceURL.lastPathComponent
                let destination = booksDirectory.appendingPathComponent(safeName)
                try fileManager.copyItem(at: sourceURL, to: destination)

                var coverName: String?
                if let firstPage = document.page(at: 0) {
                    let thumbnail = firstPage.thumbnail(of: CGSize(width: 240, height: 320), for: .cropBox)
                    if let imageData = thumbnail.jpegData(compressionQuality: 0.78) {
                        let name = UUID().uuidString + "-cover.jpg"
                        let coverURL = booksDirectory.appendingPathComponent(name)
                        do {
                            try imageData.write(to: coverURL, options: .atomic)
                            coverName = name
                        } catch {
                            // A missing thumbnail must not invalidate an otherwise valid PDF import.
                        }
                    }
                }

                let attributes = document.documentAttributes ?? [:]
                let rawTitle = attributes[PDFDocumentAttribute.titleAttribute] as? String
                let rawAuthor = attributes[PDFDocumentAttribute.authorAttribute] as? String
                let title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                let author = rawAuthor?.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedTitle = title.flatMap { $0.isEmpty ? nil : $0 }
                    ?? sourceURL.deletingPathExtension().lastPathComponent

                let book = LibraryBook(
                    id: UUID(),
                    fileName: safeName,
                    title: resolvedTitle,
                    author: author ?? "",
                    pageCount: document.pageCount,
                    lastPage: 0,
                    isFavorite: false,
                    bookmarks: [],
                    coverFileName: coverName,
                    addedAt: Date(),
                    lastOpenedAt: Date.distantPast
                )
                books.insert(book, at: 0)
                if !save() {
                    books.removeAll { $0.id == book.id }
                    try? fileManager.removeItem(at: destination)
                    if let coverName {
                        try? fileManager.removeItem(at: booksDirectory.appendingPathComponent(coverName))
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func updateProgress(_ id: UUID, page: Int, opened: Bool = false) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        let previous = books[index]
        let target = min(max(0, page), max(0, previous.pageCount - 1))
        guard opened || previous.lastPage != target else { return }
        books[index].lastPage = target
        books[index].lastOpenedAt = Date()
        if !save() { books[index] = previous }
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        let previous = books[index]
        books[index].isFavorite.toggle()
        if !save() { books[index] = previous }
    }

    func toggleBookmark(_ id: UUID, page: Int) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        let previous = books[index]
        if books[index].bookmarks.contains(page) {
            books[index].bookmarks.removeAll { $0 == page }
        } else {
            books[index].bookmarks.append(page)
            books[index].bookmarks.sort()
        }
        if !save() { books[index] = previous }
    }

    func delete(_ book: LibraryBook) {
        guard books.contains(where: { $0.id == book.id }) else { return }

        // Stage files first. The library index is committed before the staged
        // files are discarded, so a failed metadata write can be rolled back.
        let token = UUID().uuidString
        let originalPDF = fileURL(for: book)
        let stagedPDF = booksDirectory.appendingPathComponent(".deleting-\(token)-\(book.fileName)")
        let originalCover = coverURL(for: book)
        let stagedCover = originalCover.map {
            booksDirectory.appendingPathComponent(".deleting-\(token)-\($0.lastPathComponent)")
        }

        do {
            if fileManager.fileExists(atPath: originalPDF.path) {
                try fileManager.moveItem(at: originalPDF, to: stagedPDF)
            }
            if let originalCover, let stagedCover,
               fileManager.fileExists(atPath: originalCover.path) {
                try fileManager.moveItem(at: originalCover, to: stagedCover)
            }
        } catch {
            // Restore any file already staged before reporting failure.
            if fileManager.fileExists(atPath: stagedPDF.path) {
                try? fileManager.moveItem(at: stagedPDF, to: originalPDF)
            }
            if let originalCover, let stagedCover,
               fileManager.fileExists(atPath: stagedCover.path) {
                try? fileManager.moveItem(at: stagedCover, to: originalCover)
            }
            errorMessage = "Не удалось подготовить удаление книги: \(error.localizedDescription)"
            return
        }

        let previousBooks = books
        books.removeAll { $0.id == book.id }
        guard save() else {
            books = previousBooks
            if fileManager.fileExists(atPath: stagedPDF.path) {
                try? fileManager.moveItem(at: stagedPDF, to: originalPDF)
            }
            if let originalCover, let stagedCover,
               fileManager.fileExists(atPath: stagedCover.path) {
                try? fileManager.moveItem(at: stagedCover, to: originalCover)
            }
            return
        }

        // The index no longer references this book. Cleanup failures leave only
        // hidden orphan files and never make the library lose its saved entry.
        if fileManager.fileExists(atPath: stagedPDF.path) {
            do { try fileManager.removeItem(at: stagedPDF) }
            catch { errorMessage = "Книга удалена из библиотеки, но временный файл не удалось очистить." }
        }
        if let stagedCover, fileManager.fileExists(atPath: stagedCover.path) {
            do { try fileManager.removeItem(at: stagedCover) }
            catch { errorMessage = "Книга удалена из библиотеки, но временную обложку не удалось очистить." }
        }
        BookStudyStore.shared.removeAll(for: book.id)
    }

    private func load() {
        guard fileManager.fileExists(atPath: metadataURL.path) else {
            books = []
            return
        }

        do {
            let data = try Data(contentsOf: metadataURL)
            let decoded = try JSONDecoder().decode([LibraryBook].self, from: data)
            books = decoded
            metadataLoadFailed = false
            if decoded.contains(where: { !fileManager.fileExists(atPath: fileURL(for: $0).path) }) {
                errorMessage = "Для некоторых книг не найден PDF-файл. Записи каталога сохранены, чтобы не потерять названия и закладки."
            }
        } catch {
            // Never interpret a damaged index as an empty library: a later save
            // could otherwise overwrite the only remaining catalogue of books.
            metadataLoadFailed = true
            errorMessage = "Не удалось прочитать каталог книг. Исходный файл сохранён без изменений: \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard !metadataLoadFailed else {
            errorMessage = "Сохранение заблокировано: каталог книг повреждён. Исходные данные не перезаписывались."
            return false
        }
        do {
            let data = try JSONEncoder().encode(books)
            try data.write(to: metadataURL, options: .atomic)
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Не удалось сохранить библиотеку: \(error.localizedDescription)"
            return false
        }
    }
}

private enum BooksError: LocalizedError {
    case invalidPDF(String)

    var errorDescription: String? {
        switch self {
        case .invalidPDF(let name): return "Не удалось открыть PDF-файл «\(name)»."
        }
    }
}

// MARK: - Экран библиотеки

struct BooksLibraryView: View {
    let selection: String
    let open: (UUID) -> Void
    @Environment(\.appMotion) private var motion
    @Namespace private var shelfMotion
    @StateObject private var store = BooksLibraryStore.shared
    @State private var showImporter = false
    @State private var searchText = ""
    @State private var bookToDelete: LibraryBook?
    @State private var selectedShelf = 0

    private var visibleBooks: [LibraryBook] {
        let shelfBooks = store.books.filter { book in
            switch selectedShelf {
            case 1: return book.progress > 0 && book.progress < 1
            case 2: return book.progress >= 1
            case 3: return book.isFavorite
            default: return true
            }
        }
        let matches = shelfBooks.filter {
            searchText.isEmpty
                || $0.title.localizedCaseInsensitiveContains(searchText)
                || $0.author.localizedCaseInsensitiveContains(searchText)
        }
        if selectedShelf == 1 { return matches.sorted { $0.lastOpenedAt > $1.lastOpenedAt } }
        return matches.sorted { $0.addedAt > $1.addedAt }
    }

    var body: some View {
        NavigationView {
            ZStack {
                Background()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        shelfPicker

                        if visibleBooks.isEmpty {
                            emptyState
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(visibleBooks) { book in
                                    bookRow(book)
                                }
                            }
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Книги")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Добавить PDF")
                }
            }
            .searchable(text: $searchText, prompt: "Поиск по книгам")
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls): store.importPDFs(urls)
                case .failure(let error): store.errorMessage = error.localizedDescription
                }
            }
            .alert("Не удалось выполнить действие", isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )) {
                Button("Понятно", role: .cancel) { store.errorMessage = nil }
            } message: {
                Text(store.errorMessage ?? "")
            }
            .confirmationDialog(
                "Удалить книгу из библиотеки?",
                isPresented: Binding(
                    get: { bookToDelete != nil },
                    set: { if !$0 { bookToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Удалить книгу, текстовые заметки и цитаты", role: .destructive) {
                    if let book = bookToDelete { store.delete(book) }
                    bookToDelete = nil
                }
                Button("Отмена", role: .cancel) { bookToDelete = nil }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var shelfPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shelfButton("Все", value: 0)
                shelfButton("Читаю", value: 1)
                shelfButton("Прочитано", value: 2)
                shelfButton("Избранное", value: 3)
            }
            .animation(motion.panel, value: selectedShelf)
        }
    }

    private func shelfButton(_ title: String, value: Int) -> some View {
        Button {
            selectedShelf = value
        } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundColor(selectedShelf == value ? .white : Theme.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background {
                    ZStack {
                        Capsule().fill(Theme.surface)
                        if selectedShelf == value {
                            Capsule().fill(Theme.accent)
                                .matchedGeometryEffect(id: "selectedShelf", in: shelfMotion)
                        }
                    }
                }
                .overlay(Capsule().stroke(Theme.line, lineWidth: selectedShelf == value ? 0 : 1))
        }
        .buttonStyle(ElasticPressStyle())
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.system(size: 42, weight: .light))
                .foregroundColor(Theme.accent)
            Text(searchText.isEmpty ? "Здесь пока нет книг" : "Ничего не найдено")
                .font(Theme.serif(21, .bold))
                .foregroundColor(Theme.text)
            Text(searchText.isEmpty
                 ? "Добавь PDF-файл из приложения «Файлы» или iCloud Drive. Оригинал останется на своём месте."
                 : "Попробуй изменить поисковый запрос.")
                .font(Theme.serif(15))
                .foregroundColor(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            if searchText.isEmpty {
                Button("Выбрать книгу") { showImporter = true }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.accent)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 54)
    }

    private func bookRow(_ book: LibraryBook) -> some View {
        HStack(spacing: 14) {
            Button {
                open(book.id)
            } label: {
                HStack(spacing: 14) {
                    Group {
                        if let coverURL = store.coverURL(for: book),
                           let coverImage = UIImage(contentsOfFile: coverURL.path) {
                            Image(uiImage: coverImage)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(Theme.accentSoft)
                                Image(systemName: "doc.richtext")
                                    .font(.system(size: 28, weight: .light))
                                    .foregroundColor(Theme.accent)
                            }
                        }
                    }
                    .frame(width: 44, height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: 9))

                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.title)
                            .font(Theme.serif(17, .bold))
                            .foregroundColor(Theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if !book.author.isEmpty {
                            Text(book.author)
                                .font(.caption)
                                .foregroundColor(Theme.muted)
                                .lineLimit(1)
                        }
                        Text("\(book.pageCount) стр. · \(Int(book.progress * 100))% прочитано")
                            .font(.caption2)
                            .foregroundColor(Theme.muted)
                        ProgressView(value: book.progress)
                            .tint(Theme.accent)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(ElasticPressStyle())

            Button {
                store.toggleFavorite(book.id)
            } label: {
                Image(systemName: book.isFavorite ? "star.fill" : "star")
                    .foregroundColor(book.isFavorite ? Theme.accent : Theme.muted)
                    .padding(8)
            }
            .buttonStyle(ElasticPressStyle())
            .accessibilityLabel(book.isFavorite ? "Убрать из избранного" : "В избранное")
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selection == book.id.uuidString ? Theme.accent : Theme.line, lineWidth: 1))
        .contextMenu {
            Button(role: .destructive) {
                bookToDelete = book
            } label: {
                Label("Удалить из библиотеки", systemImage: "trash")
            }
        }
    }
}

// MARK: - Читалка PDF

struct BookReaderView: View {
    @Environment(\.appMotion) private var motion
    let book: LibraryBook
    @StateObject private var store = BooksLibraryStore.shared
    @Environment(\.presentationMode) private var presentation
    @AppStorage("booksReaderLayout") private var readerLayout = 0
    @State private var currentPage: Int
    @State private var writing = false
    @StateObject private var selection = ReadingSelection()
    @ObservedObject private var notes = BookStudyStore.shared
    @State private var quote: BookStudyEntry?
    @State private var readerError: String?
    @State private var chapters: [BookChapter] = []
    @AppStorage("booksReaderSurround") private var readerSurround = 0
    @State private var focus = false
    @State private var preview: Double?

    let onClose: (() -> Void)?
    let onFocus: ((Bool) -> Void)?
    init(book: LibraryBook, onClose: (() -> Void)? = nil, onFocus: ((Bool) -> Void)? = nil) {
        self.onFocus = onFocus
        self.onClose = onClose
        self.book = book
        _currentPage = State(initialValue: min(max(0, book.lastPage), max(0, book.pageCount - 1)))
    }
    @State private var showBookmarks = false
    @State private var showStudyPanel = false
    @State private var studyPage = 0

    private var isBookmarked: Bool { bookmarks.contains(currentPage) }
    private var bookmarks: [Int] {
        store.books.first(where: { $0.id == book.id })?.bookmarks ?? []
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let wide = proxy.size.width >= 720
                    let layout = wide ? AnyLayout(HStackLayout(spacing: 1)) : AnyLayout(VStackLayout(spacing: 1))
                    layout {
                        PDFBookView(url: store.fileURL(for: book), currentPage: $currentPage, layout: readerLayout,
                                    selection: selection, surround: readerSurround, annotations: notes.items(for: book.id).filter { $0.highlights != nil })
                            .id(readerLayout)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .frame(width: writing && wide ? proxy.size.width * 0.47 : nil,
                                   height: writing && !wide ? proxy.size.height * 0.43 : nil)
                            .clipped()
                        if showStudyPanel && wide && !focus {
                            studyPanel.frame(width: min(380, proxy.size.width * 0.43))
                                .transition(motion.entrance(from: .trailing))
                        } else if writing {
                            BookMargin(book: book, index: currentPage).id(currentPage)
                                .transition(motion.entrance(from: wide ? .trailing : .bottom))
                        }
                    }
                    .sheet(isPresented: Binding(
                        get: { showStudyPanel && !wide },
                        set: { if !$0 && !wide { showStudyPanel = false } }
                    )) { studyPanel }
                }
                if !focus { readerBar.transition(motion.entrance()) }
            }
            .background(Theme.bg)
            .overlay(alignment: .bottomTrailing) {
                if focus {
                    Button { withAnimation(motion.panel) { focus = false; onFocus?(false) } } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left").padding(14).background(.regularMaterial, in: Circle())
                    }.buttonStyle(ElasticPressStyle(prominent: true)).padding().accessibilityLabel("Вернуть панели")
                        .transition(motion.entrance())
                }
            }
            .toolbar(focus ? .hidden : .visible, for: .navigationBar)
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Закрыть") { if let onClose { onClose() } else { presentation.wrappedValue.dismiss() } }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        store.toggleBookmark(book.id, page: currentPage)
                    } label: {
                        Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                    }
                    .accessibilityLabel(isBookmarked ? "Удалить закладку" : "Добавить закладку")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        chapters = selection.chapters()
                        showBookmarks = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("Поиск, страницы и закладки")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        quote = selection.quote()
                        studyPage = quote?.page ?? currentPage
                        withAnimation(motion.panel) { showStudyPanel.toggle() }
                    } label: {
                        Label("ИИ", systemImage: "sparkles")
                    }
                    .accessibilityLabel("Заметки и ИИ по книге")
                }
            }
            .onAppear {
                store.updateProgress(book.id, page: currentPage, opened: true)
            }
            .onChange(of: currentPage) { page in
                store.updateProgress(book.id, page: page)
            }
            .alert("Выделение", isPresented: Binding(get: { readerError != nil }, set: { if !$0 { readerError = nil } })) {
                Button("Понятно") { readerError = nil }
            } message: { Text(readerError ?? "") }
            .sheet(isPresented: $showBookmarks) {
                BookNavigator(url: store.fileURL(for: book), count: book.pageCount, page: $currentPage, bookmarks: bookmarks, chapters: chapters)
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var studyPanel: some View {
        BookStudyPanel(book: book, page: studyPage, excerpt: quote?.body, close: {
            withAnimation(motion.panel) { showStudyPanel = false }
        }) { target in
            if target >= 0 && target < book.pageCount { currentPage = target }
        }
    }
    private var readerBar: some View {
        HStack(spacing: 12) {
            Menu {
                Button { withAnimation(motion.panel) { writing = false; showStudyPanel = false; focus = true; onFocus?(true) } } label: {
                    Label("Только книга", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Picker("Страницы", selection: $readerLayout) {
                    Text("Вертикальная лента").tag(0)
                    Text("Перелистывание").tag(1)
                    Text("Разворот").tag(2)
                }
                Picker("Фон вокруг страницы", selection: $readerSurround) {
                    Text("По теме").tag(0)
                    Text("Светлый").tag(1)
                    Text("Тёмный").tag(2)
                }
                ShareLink(item: store.fileURL(for: book)) { Label("Поделиться PDF", systemImage: "square.and.arrow.up") }
            } label: { Image(systemName: "book") }
            .accessibilityLabel("Вид и экспорт")
            Button {
                currentPage = max(0, currentPage - 1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
            }
            .disabled(currentPage <= 0)

            VStack(spacing: 3) {
                Text("\(Int(preview ?? Double(currentPage)) + 1) из \(book.pageCount)").font(.caption.monospacedDigit())
                if book.pageCount > 1 {
                    Slider(value: Binding(get: { preview ?? Double(currentPage) }, set: { preview = $0 }),
                           in: 0...Double(book.pageCount-1), step: 1, onEditingChanged: { editing in
                        if !editing, let target = preview {
                            currentPage = Int(target)
                            preview = nil
                        }
                    }).accessibilityLabel("Страница")
                }
            }

            Button {
                currentPage = min(max(0, book.pageCount - 1), currentPage + 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.headline)
            }
            .disabled(currentPage >= book.pageCount - 1)
            Button {
                guard let entry = selection.quote() else {
                    readerError = "Сначала выдели текст в пределах одной страницы PDF."
                    return
                }
                notes.add(entry, to: book.id)
                if let error = notes.storageError { readerError = error }
                else { selection.view?.clearSelection() }
            } label: { Image(systemName: "highlighter") }
            .accessibilityLabel("Выделить и сохранить цитату")
            Button { withAnimation(motion.panel) { writing.toggle() } } label: {
                Image(systemName: writing ? "pencil.circle.fill" : "pencil.circle").font(.title2)
            }.buttonStyle(ElasticPressStyle(prominent: true)).accessibilityLabel(writing ? "Скрыть конспект" : "Писать рядом с книгой")
        }
        .foregroundColor(Theme.accent)
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(Theme.surface)
        .overlay(alignment: .top) { Theme.line.frame(height: 0.8) }
    }
}

private struct PDFBookView: UIViewRepresentable {
    let url: URL
    @Binding var currentPage: Int
    let layout: Int
    let selection: ReadingSelection
    let surround: Int
    let annotations: [BookStudyEntry]

    func makeCoordinator() -> Coordinator {
        Coordinator(currentPage: $currentPage)
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        applySurround(to: view)
        view.document = PDFDocument(url: url)
        view.autoScales = true
        view.displayDirection = layout == 1 ? .horizontal : .vertical
        configure(view)
        if let page = view.document?.page(at: currentPage) {
            view.go(to: page)
        }
        selection.view = view
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        applySurround(to: view)
        context.coordinator.sync(annotations, in: view)
        context.coordinator.applyPageSelection(to: view)
    }

    private func applySurround(to view: PDFView) {
        switch surround {
        case 1: view.backgroundColor = .systemGray6.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        case 2: view.backgroundColor = .black
        default: view.backgroundColor = Theme.uiBg
        }
    }
    private func configure(_ view: PDFView) {
        switch layout {
        case 1:
            view.displayMode = .singlePage
            view.usePageViewController(true, withViewOptions: nil)
        case 2:
            view.usePageViewController(false, withViewOptions: nil)
            view.displayMode = .twoUpContinuous
        default:
            view.usePageViewController(false, withViewOptions: nil)
            view.displayMode = .singlePageContinuous
        }
    }

    final class Coordinator: NSObject {
        @Binding private var currentPage: Int
        private var observer: NSObjectProtocol?
        private var lastBoundPage: Int

        init(currentPage: Binding<Int>) {
            _currentPage = currentPage
            lastBoundPage = currentPage.wrappedValue
        }

        // PDF scrolling is authoritative until the user actually chooses a
        // new page in the bar or navigator. Unrelated SwiftUI updates must not
        // snap a continuously scrolling PDF back to its previous page.
        func applyPageSelection(to view: PDFView) {
            let target = currentPage
            guard target != lastBoundPage else { return }
            lastBoundPage = target
            if let page = view.document?.page(at: target), view.currentPage !== page {
                view.go(to: page)
            }
        }

        private var marks: [UUID: [PDFAnnotation]] = [:]

        func sync(_ entries: [BookStudyEntry], in view: PDFView) {
            guard let doc = view.document else { return }
            let active = Set(entries.map(\.id))
            for id in Array(marks.keys) where !active.contains(id) {
                for annotation in marks.removeValue(forKey: id) ?? [] {
                    annotation.page?.removeAnnotation(annotation)
                }
            }
            for entry in entries where marks[entry.id] == nil {
                guard entry.page >= 0, entry.page < doc.pageCount, let page = doc.page(at: entry.page) else { continue }
                marks[entry.id] = (entry.highlights ?? []).map { rect in
                    let bounds = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
                    let mark = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                    mark.color = UIColor.systemYellow.withAlphaComponent(0.45)
                    page.addAnnotation(mark)
                    return mark
                }
            }
        }

        func attach(to view: PDFView) {
            observer = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: view,
                queue: .main
            ) { [weak self, weak view] _ in
                guard let self, let view,
                      let page = view.currentPage,
                      let document = view.document else { return }
                let index = document.index(for: page)
                guard index >= 0, index < document.pageCount else { return }
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, view?.currentPage === page,
                          self.currentPage == self.lastBoundPage else { return }
                    self.lastBoundPage = index
                    if self.currentPage != index { self.currentPage = index }
                }
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
