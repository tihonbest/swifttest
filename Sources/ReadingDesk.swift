import SwiftUI
import PDFKit
import PencilKit

struct BookMargin: View {
    let book: LibraryBook
    let index: Int
    @ObservedObject private var store = NotebookStore.shared
    @State private var initial = PKDrawing()
    @State private var pageID: UUID?
    @State private var notebookID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            if let n = notebookID, let p = pageID,
               let notebook = store.notebooks.first(where: { $0.id == n }),
               let page = notebook.pages.first(where: { $0.id == p }) {
                HStack {
                    Text("Конспект · с. \(index + 1)").font(.headline)
                    Spacer()
                    Menu {
                        ForEach(["grid", "ruled", "dots", "millimeter", "blank"], id: \.self) { style in
                            Button(["grid":"Клетка","ruled":"Линейка","dots":"Точки","millimeter":"Миллиметровка","blank":"Без разметки"][style] ?? style) {
                                store.updatePaper(style, in: n, pageID: p)
                            }
                        }
                    } label: { Label("Бумага", systemImage: "square.grid.3x3") }
                }.padding(10)
                InkDesk(initial: initial, paper: page.paperStyle) { value in
                    store.save(value, notebookID: n, pageID: p)
                }.id(p)
            } else {
                Spacer()
                Button {
                    if let pair = store.pageForBook(book, index: index) { open(pair.0, pair.1) }
                } label: {
                    Label("Начать конспект · с. \(index + 1)", systemImage: "pencil.and.outline")
                }.buttonStyle(.borderedProminent)
                Text("Лист сохранится в «Конспектах» под названием книги.")
                    .font(.caption).foregroundColor(Theme.muted).multilineTextAlignment(.center).padding()
                Spacer()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if let n = store.notebooks.first(where: { $0.sourceBook == book.id }),
               let p = n.sourcePages?[String(index)] { open(n.id, p) }
        }
        .alert("Конспект", isPresented: Binding(get: { store.lastError != nil }, set: { if !$0 { store.lastError = nil } })) {
            Button("Закрыть") { store.lastError = nil }
        } message: { Text(store.lastError ?? "") }
    }

    private func open(_ n: UUID, _ p: UUID) {
        initial = store.drawing(notebookID: n, pageID: p)
        notebookID = n
        pageID = p
        UserDefaults.standard.set(p.uuidString, forKey: "page." + n.uuidString)
    }
}

private struct PageHit: Identifiable, Sendable {
    let id: Int
    let excerpt: String
}

private enum BookIndex {
    static func search(_ url: URL, query: String) async -> [PageHit] {
        guard let pdf = PDFDocument(url: url) else { return [] }
        var hits: [PageHit] = []
        for i in 0..<pdf.pageCount {
            if Task.isCancelled { return [] }
            autoreleasepool {
                guard let text = pdf.page(at: i)?.string,
                      let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return }
                let before = text[..<match.lowerBound].suffix(48)
                let after = text[match.lowerBound...].prefix(96)
                hits.append(PageHit(id: i, excerpt: (String(before) + String(after)).replacingOccurrences(of: "\n", with: " ")))
            }
        }
        return hits
    }
}

struct BookNavigator: View {
    let url: URL
    let count: Int
    @Binding var page: Int
    let bookmarks: [Int]
    let chapters: [BookChapter]
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var number = ""
    @State private var hits: [PageHit] = []
    @State private var busy = false
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    TextField("Страница 1–\(count)", text: $number).keyboardType(.numberPad)
                    Button("Перейти") { if let n = Int(number) { jump(n - 1) } }
                        .disabled((Int(number) ?? 0) < 1 || (Int(number) ?? 0) > count)
                }
                if term.isEmpty {
                    if !chapters.isEmpty {
                        Section("Оглавление") {
                            ForEach(chapters) { chapter in
                                Button { jump(chapter.page) } label: {
                                    HStack {
                                        Text(chapter.title).multilineTextAlignment(.leading)
                                        Spacer()
                                        Text(String(chapter.page + 1)).foregroundColor(.secondary)
                                    }.padding(.leading, CGFloat(min(chapter.depth, 4)) * 12)
                                }
                            }
                        }
                    }
                    Section("Закладки") {
                        if bookmarks.isEmpty { Text("Добавь закладку в панели чтения.").foregroundColor(.secondary) }
                        ForEach(bookmarks.sorted(), id: \.self) { i in
                            Button("Страница \(i+1)") { jump(i) }
                        }
                    }
                } else if busy {
                    ProgressView("Ищу в книге…")
                } else if hits.isEmpty {
                    Text("Совпадений нет. Для поиска в сканах нужен текстовый слой PDF.")
                } else {
                    Section("Найдено страниц · \(hits.count)") {
                        ForEach(hits) { hit in
                            Button { jump(hit.id) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Страница \(hit.id+1)").font(.headline)
                                    Text(hit.excerpt).foregroundColor(.primary).font(.subheadline)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("По книге")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
            .searchable(text: $query, prompt: "Поиск по тексту PDF")
            .task(id: term) {
                let key = term
                hits = []
                busy = !key.isEmpty
                guard !key.isEmpty else { return }
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                let found = await BookIndex.search(url, query: key)
                guard !Task.isCancelled else { return }
                hits = found
                busy = false
            }
        }
    }

    private func jump(_ index: Int) {
        guard index >= 0, index < count else { return }
        page = index
        dismiss()
    }
}

@MainActor
final class ReadingSelection: ObservableObject {
    weak var view: PDFView?

    func quote() -> BookStudyEntry? {
        guard let selection = view?.currentSelection, selection.pages.count == 1,
              let page = selection.pages.first, let doc = view?.document,
              let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        let index = doc.index(for: page)
        guard index >= 0, index < doc.pageCount else { return nil }
        let lines = selection.selectionsByLine().map { $0.bounds(for: page) }
            .filter { !$0.isNull && !$0.isEmpty && !$0.isInfinite }
        guard !lines.isEmpty else { return nil }
        return BookStudyEntry(page: index, title: "Цитата · с. \(index + 1)", body: text, kind: "quote", highlights: lines.map { HighlightBox(x: Double($0.minX), y: Double($0.minY), width: Double($0.width), height: Double($0.height)) })
    }

    func chapters() -> [BookChapter] {
        guard let doc = view?.document, let root = doc.outlineRoot else { return [] }
        var result: [BookChapter] = []
        var visited = Set<ObjectIdentifier>()
        func visit(_ node: PDFOutline, depth: Int) {
            guard depth < 10, visited.count < 1500, visited.insert(ObjectIdentifier(node)).inserted else { return }
            if let page = (node.destination ?? (node.action as? PDFActionGoTo)?.destination)?.page,
               let title = node.label, !title.isEmpty {
                let index = doc.index(for: page)
                if index >= 0 && index < doc.pageCount {
                    result.append(BookChapter(title: title, page: index, depth: max(0, depth - 1)))
                }
            }
            for i in 0..<min(1500, node.numberOfChildren) {
                if let child = node.child(at: i) { visit(child, depth: depth + 1) }
            }
        }
        visit(root, depth: 0)
        return result
    }
}

struct BookChapter: Identifiable {
    let id = UUID()
    let title: String
    let page: Int
    let depth: Int
}
