import SwiftUI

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
    private let initialSourceID: String?

    init(recordings: [Rec], initialSourceID: String? = nil) {
        self.recordings = recordings
        self.initialSourceID = initialSourceID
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
    @State private var errorText: String?
    @State private var savedItemToDelete: StudyLabArtifact?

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

        return recordingSources + notebookSources
    }

    private var selectedSource: StudyLabSource? {
        sources.first { $0.id == selectedSourceID } ?? sources.first
    }

    private var kindTitle: String {
        switch selectedKind {
        case "explain": return "Объяснение"
        case "concepts": return "Ключевые понятия"
        case "cards": return "Карточки"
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

            NotebookMarkdownView(markdown: generatedMarkdown)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Button {
                    guard let source = selectedSource else { return }
                    let title = generatedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.save(StudyLabArtifact(
                        title: title.isEmpty ? "\(source.title) · \(kindTitle)" : title,
                        sourceTitle: generatedSourceTitle.isEmpty ? source.title : generatedSourceTitle,
                        kind: selectedKind,
                        markdown: generatedMarkdown,
                        sourceID: generatedSourceID
                    ))
                } label: {
                    Label("Сохранить в лаборатории", systemImage: "bookmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)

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

        let instruction: String
        switch selectedKind {
        case "explain":
            instruction = "Объясни материал простыми словами, как внимательный преподаватель. Сохрани точность терминов, добавь последовательные пояснения и один короткий пример только если он следует из материала. Не выдумывай факты. Если в источнике есть пробелы, прямо укажи на них."
        case "concepts":
            instruction = "Выдели ключевые понятия из исходного материала. Для каждого дай точное определение, затем кратко объясни, как понятия связаны. Не добавляй термины, которых нет в материале, если не помечаешь их как дополнительное пояснение."
        case "cards":
            instruction = "Создай 8–12 учебных карточек по исходному материалу. Строго используй формат Markdown: ### Карточка 1, **Вопрос:** ..., **Ответ:** .... От простых вопросов к более сложным. Один вопрос — одна проверяемая идея. Не добавляй сведения, которых нет в источнике."
        case "quiz":
            instruction = "Составь проверочный тест из 8 вопросов по исходному материалу. Используй нумерованный список и четыре варианта ответа А–Г для каждого вопроса. В конце создай отдельный раздел «Ответы и объяснения». Правильные ответы должны опираться только на источник. Не раскрывай ответ сразу после вопроса."
        default:
            instruction = "Создай ясный структурированный конспект по исходному материалу: заголовок, основные идеи, важные факты, определения и вывод. Убери повторы и лишние слова, но не теряй важные детали. Не выдумывай сведения. Используй Markdown."
        }

        aiHub.runNotebookTask(input: material, instruction: instruction) { result, error in
            if let result = result {
                generatedMarkdown = result
                generatedTitle = "\(source.title) · \(kindTitle)"
            }
            if let error = error {
                errorText = error
            }
        }
    }
}
