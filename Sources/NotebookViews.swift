import SwiftUI
import PencilKit

// MARK: - Локальные рукописные конспекты

struct NotebookPage: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date = Date()
}

struct Notebook: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var paperStyle: String = "ruled"
    var pages: [NotebookPage] = [NotebookPage(title: "Страница 1")]
}

@MainActor
final class NotebookStore: ObservableObject {
    static let shared = NotebookStore()

    @Published private(set) var notebooks: [Notebook] = []
    @Published var lastError: String?

    private let fm = FileManager.default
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
            notebooks = urls
                .filter { $0.lastPathComponent.hasSuffix(".json") }
                .compactMap { try? Data(contentsOf: $0) }
                .compactMap { try? JSONDecoder().decode(Notebook.self, from: $0) }
                .sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            lastError = "Не удалось открыть библиотеку конспектов."
        }
    }

    func create(title: String = "Новый конспект") -> UUID? {
        let notebook = Notebook(title: title)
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

    func rename(_ id: UUID, title: String) {
        update(id) { $0.title = title }
    }

    func addPage(to id: UUID) -> UUID? {
        guard let index = notebooks.firstIndex(where: { $0.id == id }) else { return nil }
        let page = NotebookPage(title: "Страница \(notebooks[index].pages.count + 1)")
        notebooks[index].pages.append(page)
        notebooks[index].updatedAt = Date()
        do {
            try persist(notebooks[index])
            return page.id
        } catch {
            notebooks[index].pages.removeLast()
            lastError = "Не удалось добавить страницу."
            return nil
        }
    }

    func updatePaper(_ style: String, in id: UUID) {
        update(id) { $0.paperStyle = style }
    }

    func delete(_ id: UUID) {
        do {
            try fm.removeItem(at: folder(id))
            try fm.removeItem(at: metadataURL(id))
            notebooks.removeAll { $0.id == id }
        } catch {
            lastError = "Не удалось удалить конспект. Попробуйте ещё раз."
            reload()
        }
    }

    func drawing(notebookID: UUID, pageID: UUID) -> PKDrawing {
        let url = drawingURL(notebookID, pageID)
        guard let data = try? Data(contentsOf: url),
              let drawing = try? PKDrawing(data: data) else { return PKDrawing() }
        return drawing
    }

    func save(_ drawing: PKDrawing, notebookID: UUID, pageID: UUID) {
        do {
            let data = drawing.dataRepresentation()
            try data.write(to: drawingURL(notebookID, pageID), options: .atomic)
            update(notebookID) { _ in }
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
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = NotebookStore.shared
    @State private var openedNotebook: UUID?
    @State private var showCreate = false
    @State private var newTitle = ""

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 16)]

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
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(store.notebooks) { notebook in
                                Button { openedNotebook = notebook.id } label: {
                                    NotebookCard(notebook: notebook)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        newTitle = notebook.title
                                        openedNotebook = notebook.id
                                    } label: {
                                        Label("Переименовать", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        store.delete(notebook.id)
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
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Готово") { dismiss() }
                }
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
                                openedNotebook = id
                            }
                        }
                    }
                }
            }
        }
        .fullScreenCover(item: Binding(
            get: { openedNotebook.map(NotebookRoute.init(id:)) },
            set: { openedNotebook = $0?.id }
        )) { route in
            NotebookEditorView(notebookID: route.id)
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

private struct NotebookRoute: Identifiable {
    let id: UUID
}

private struct NotebookCard: View {
    let notebook: Notebook

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .secondarySystemBackground))
                Image(systemName: "doc.text")
                    .font(.system(size: 34, weight: .light))
                    .foregroundColor(Theme.accent)
            }
            .frame(height: 116)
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
    let notebookID: UUID
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = NotebookStore.shared
    @State private var selectedPageID: UUID?
    @State private var drawing = PKDrawing()
    @State private var title = ""
    @State private var showAssistantInfo = false
    @State private var paperStyle = "ruled"

    private var notebook: Notebook? { store.notebooks.first { $0.id == notebookID } }
    private var page: NotebookPage? { notebook?.pages.first { $0.id == selectedPageID } }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if let notebook = notebook {
                    HStack(spacing: 12) {
                        TextField("Название конспекта", text: $title)
                            .font(Theme.serif(21, .bold))
                            .onSubmit { store.rename(notebookID, title: title) }
                        Spacer()
                        Menu {
                            Button { setPaper("blank") } label: { Label("Чистый лист", systemImage: "doc") }
                            Button { setPaper("ruled") } label: { Label("В линейку", systemImage: "text.alignleft") }
                            Button { setPaper("grid") } label: { Label("В клетку", systemImage: "grid") }
                            Button { setPaper("dots") } label: { Label("В точку", systemImage: "circle.grid.3x3") }
                        } label: {
                            Image(systemName: "doc.text")
                                .font(.title3)
                        }
                        Button { showAssistantInfo = true } label: {
                            Image(systemName: "sparkles").font(.title3)
                        }
                        .accessibilityLabel("ИИ-помощник")
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)

                    HStack {
                        Menu {
                            ForEach(notebook.pages) { p in
                                Button(p.title) { selectPage(p.id) }
                            }
                        } label: {
                            Label(page?.title ?? "Страница", systemImage: "doc.plaintext")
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

                    PencilCanvas(drawing: $drawing)
                        .background(PaperBackground(style: paperStyle))
                        .padding(12)
                        .onChange(of: drawing) { value in
                            guard let pageID = selectedPageID else { return }
                            store.save(value, notebookID: notebookID, pageID: pageID)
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
                        store.rename(notebookID, title: title)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { drawing = PKDrawing() } label: {
                        Image(systemName: "eraser")
                    }
                    .accessibilityLabel("Очистить страницу")
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear {
            if let notebook = notebook {
                title = notebook.title
                paperStyle = notebook.paperStyle
                selectPage(notebook.pages.first?.id)
            }
        }
        .alert("ИИ-помощник", isPresented: $showAssistantInfo) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text("Панель ИИ-помощника появится в следующем этапе и будет подключена к локальной модели. Рукописные заметки уже можно создавать и сохранять.")
        }
    }

    private func selectPage(_ id: UUID?) {
        selectedPageID = id
        if let id = id {
            drawing = store.drawing(notebookID: notebookID, pageID: id)
        } else {
            drawing = PKDrawing()
        }
    }

    private func setPaper(_ style: String) {
        paperStyle = style
        store.updatePaper(style, in: notebookID)
    }
}

private struct PencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let view = PKCanvasView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.drawingPolicy = .pencilOnly
        view.tool = PKInkingTool(.pen, color: .label, width: 3)
        view.delegate = context.coordinator
        view.alwaysBounceVertical = true
        view.minimumZoomScale = 1
        view.maximumZoomScale = 1
        view.drawing = drawing

        let picker = PKToolPicker()
        picker.addObserver(view)
        picker.setVisible(true, forFirstResponder: view)
        context.coordinator.toolPicker = picker
        view.becomeFirstResponder()
        return view
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        if uiView.drawing != drawing { uiView.drawing = drawing }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PencilCanvas
        var toolPicker: PKToolPicker?
        init(_ parent: PencilCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent.drawing = canvasView.drawing
        }
    }
}

private struct PaperBackground: View {
    let style: String

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                let color = Color(uiColor: .separator).opacity(0.28)
                switch style {
                case "ruled":
                    stride(from: 28.0, through: size.height, by: 28.0).forEach { y in
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(path, with: .color(color), lineWidth: 0.6)
                    }
                case "grid":
                    stride(from: 24.0, through: size.width, by: 24.0).forEach { x in
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(path, with: .color(color), lineWidth: 0.45)
                    }
                    stride(from: 24.0, through: size.height, by: 24.0).forEach { y in
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(path, with: .color(color), lineWidth: 0.45)
                    }
                case "dots":
                    for x in stride(from: 12.0, through: size.width, by: 24.0) {
                        for y in stride(from: 12.0, through: size.height, by: 24.0) {
                            let rect = CGRect(x: x, y: y, width: 2, height: 2)
                            context.fill(Path(ellipseIn: rect), with: .color(color))
                        }
                    }
                default:
                    break
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
    }
}
