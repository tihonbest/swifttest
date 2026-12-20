import SwiftUI

// MARK: - Study Library metadata

struct StudyLibraryMetadata: Codable {
    var subject: String
    var topic: String
    var updatedAt: Date = Date()
}

@MainActor
final class StudyLibraryStore: ObservableObject {
    static let shared = StudyLibraryStore()

    @Published private(set) var annotations: [String: StudyLibraryMetadata] = [:]

    private let fileManager = FileManager.default

    private var storageURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("StudyLibrary", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("index.json")
    }

    private init() { reload() }

    func reload() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([String: StudyLibraryMetadata].self, from: data) else {
            annotations = [:]
            return
        }
        annotations = decoded
    }

    func metadata(for id: String, fallbackSubject: String = "") -> StudyLibraryMetadata {
        annotations[id] ?? StudyLibraryMetadata(subject: fallbackSubject, topic: "")
    }

    func update(id: String, subject: String, topic: String) {
        let cleanSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        annotations[id] = StudyLibraryMetadata(
            subject: cleanSubject.isEmpty ? "Без предмета" : cleanSubject,
            topic: cleanTopic,
            updatedAt: Date()
        )
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(annotations) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}

private struct StudyLibraryItem: Identifiable {
    let id: String
    let title: String
    let kind: String
    let subtitle: String
    let content: String
    let date: Date
    let fallbackSubject: String
    let sourceID: String?

    var icon: String {
        switch kind {
        case "Запись": return "waveform"
        case "Конспект": return "pencil.and.outline"
        case "Карточки": return "rectangle.on.rectangle"
        case "Тест": return "checkmark.seal"
        case "Объяснение": return "lightbulb"
        default: return "doc.text"
        }
    }
}

private struct StudyLibraryRelatedLink: Identifiable {
    let item: StudyLibraryItem
    let metadata: StudyLibraryMetadata
    var id: String { item.id }
}

private struct StudyLibraryGroup: Identifiable {
    let subject: String
    let items: [StudyLibraryItem]
    var id: String { subject }
}

private struct StudyLibraryEditRoute: Identifiable {
    let item: StudyLibraryItem
    var id: String { item.id }
}

struct StudyLibraryView: View {
    let recordings: [Rec]

    @ObservedObject private var notebooks = NotebookStore.shared
    @ObservedObject private var artifacts = StudyLabStore.shared
    @ObservedObject private var library = StudyLibraryStore.shared

    @State private var query = ""
    @State private var selectedSubject = "Все"
    @State private var editing: StudyLibraryEditRoute?

    private var items: [StudyLibraryItem] {
        let recordItems = recordings.compactMap { record -> StudyLibraryItem? in
            let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || record.hasAudio || record.done else { return nil }
            let subtitle = text.isEmpty
                ? "Аудиозапись · \(Fmt.duration(record.seconds))"
                : "Расшифровка · \(Fmt.duration(record.seconds))"
            return StudyLibraryItem(
                id: "record-\(record.id)",
                title: record.title,
                kind: "Запись",
                subtitle: subtitle,
                content: text,
                date: record.date ?? Date.distantPast,
                fallbackSubject: record.meta.subject,
                sourceID: "record-\(record.id)"
            )
        }

        let notebookItems = notebooks.notebooks.map { notebook in
            let text = notebook.pages
                .map { $0.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            return StudyLibraryItem(
                id: "notebook-\(notebook.id.uuidString)",
                title: notebook.title,
                kind: "Конспект",
                subtitle: "\(notebook.pages.count) стр. · Рукописный блокнот",
                content: text,
                date: notebook.updatedAt,
                fallbackSubject: "",
                sourceID: "notebook-\(notebook.id.uuidString)"
            )
        }

        let artifactItems = artifacts.items.map { artifact in
            StudyLibraryItem(
                id: "artifact-\(artifact.id.uuidString)",
                title: artifact.title,
                kind: artifact.kind == "cards" ? "Карточки" :
                    (artifact.kind == "quiz" ? "Тест" :
                    (artifact.kind == "explain" ? "Объяснение" : "Материал ИИ")),
                subtitle: "StudyLab · \(artifact.sourceTitle)",
                content: artifact.markdown,
                date: artifact.createdAt,
                fallbackSubject: "",
                sourceID: artifact.sourceID
            )
        }

        return (recordItems + notebookItems + artifactItems).sorted { $0.date > $1.date }
    }

    private func metadata(for item: StudyLibraryItem) -> StudyLibraryMetadata {
        let linkedSource = item.sourceID.flatMap { sourceID in
            items.first { $0.id == sourceID }
        }
        return library.metadata(
            for: item.sourceID ?? item.id,
            fallbackSubject: linkedSource?.fallbackSubject ?? item.fallbackSubject
        )
    }

    private func relatedLinks(for item: StudyLibraryItem) -> [StudyLibraryRelatedLink] {
        guard item.sourceID == nil || item.sourceID == item.id else { return [] }
        let sourceID = item.sourceID ?? item.id
        return items
            .filter { $0.id != item.id && $0.sourceID == sourceID }
            .map { StudyLibraryRelatedLink(item: $0, metadata: metadata(for: $0)) }
    }

    private func sourceLink(for item: StudyLibraryItem) -> StudyLibraryRelatedLink? {
        guard let sourceID = item.sourceID,
              sourceID != item.id,
              let source = items.first(where: { $0.id == sourceID }) else { return nil }
        return StudyLibraryRelatedLink(item: source, metadata: metadata(for: source))
    }

    private var subjects: [String] {
        let values = items.map { item in
            let value = metadata(for: item).subject
            return value.isEmpty ? "Без предмета" : value
        }
        return ["Все"] + Array(Set(values)).sorted()
    }

    private var filteredItems: [StudyLibraryItem] {
        items.filter { item in
            let meta = metadata(for: item)
            let subject = meta.subject.isEmpty ? "Без предмета" : meta.subject
            let matchesSubject = selectedSubject == "Все" || subject == selectedSubject
            let matchesQuery = query.isEmpty
                || item.title.localizedCaseInsensitiveContains(query)
                || item.content.localizedCaseInsensitiveContains(query)
                || subject.localizedCaseInsensitiveContains(query)
                || meta.topic.localizedCaseInsensitiveContains(query)
            return matchesSubject && matchesQuery
        }
    }

    private var groupedItems: [StudyLibraryGroup] {
        let groups = Dictionary(grouping: filteredItems) { item in
            let subject = metadata(for: item).subject
            return subject.isEmpty ? "Без предмета" : subject
        }
        return groups.keys.sorted().map { key in
            StudyLibraryGroup(subject: key, items: groups[key] ?? [])
        }
    }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    introduction
                    overview
                    searchField
                    subjectPicker

                    if filteredItems.isEmpty {
                        emptyState
                    } else {
                        ForEach(groupedItems) { group in
                            subjectSection(group.subject, items: group.items)
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Study Library")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            notebooks.reload()
            artifacts.reload()
            library.reload()
        }
        .sheet(item: $editing) { route in
            StudyLibraryMetadataEditor(
                title: route.item.title,
                initialSubject: metadata(for: route.item).subject,
                initialTopic: metadata(for: route.item).topic
            ) { subject, topic in
                library.update(id: route.item.sourceID ?? route.item.id, subject: subject, topic: topic)
            }
        }
        .tint(Theme.accent)
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 27, weight: .medium))
                .foregroundColor(Theme.accent)

            Text("Твоя библиотека знаний.")
                .font(Theme.serif(29, .bold))
                .foregroundColor(Theme.text)

            Text("Записи, рукописные конспекты и материалы ИИ собраны в одном месте. Назначай предметы и темы — библиотека будет постепенно связывать их.")
                .font(.subheadline)
                .foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var overview: some View {
        HStack(spacing: 0) {
            metric(value: "\(items.count)", title: "Материалов", icon: "doc.on.doc")
            Divider().frame(height: 42)
            metric(value: "\(subjects.count - 1)", title: "Предметов", icon: "books.vertical")
            Divider().frame(height: 42)
            metric(value: "\(items.filter { $0.kind == "Запись" }.count)", title: "Записей", icon: "waveform")
        }
        .padding(.vertical, 15)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 17))
    }

    private func metric(value: String, title: String, icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 14)).foregroundColor(Theme.accent)
            Text(value).font(Theme.serif(23, .bold)).foregroundColor(Theme.text)
            Text(title).font(.caption2).foregroundColor(Theme.muted)
        }
        .frame(maxWidth: .infinity)
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundColor(Theme.muted)
            TextField("Поиск по библиотеке", text: $query)
                .font(.subheadline)
                .foregroundColor(Theme.text)
        }
        .padding(13)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 13))
    }

    private var subjectPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(subjects, id: \.self) { subject in
                    Button {
                        selectedSubject = subject
                    } label: {
                        Text(subject)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(selectedSubject == subject ? Theme.bg : Theme.muted)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(selectedSubject == subject ? Theme.accent : Theme.surface,
                                        in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func subjectSection(_ subject: String, items: [StudyLibraryItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(subject)
                    .font(Theme.serif(20, .bold))
                    .foregroundColor(Theme.text)
                Spacer()
                Text("\(items.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.muted)
            }

            ForEach(items) { item in
                NavigationLink(destination: StudyLibraryDetailView(
                    item: item,
                    metadata: metadata(for: item),
                    relatedItems: relatedLinks(for: item),
                    sourceItem: sourceLink(for: item),
                    recordings: recordings
                )) {
                    itemRow(item)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        editing = StudyLibraryEditRoute(item: item)
                    } label: {
                        Label("Изменить предмет и тему", systemImage: "tag")
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button {
                        editing = StudyLibraryEditRoute(item: item)
                    } label: {
                        Label("Категория", systemImage: "tag")
                    }
                    .tint(Theme.accent)
                }
            }
        }
    }

    private func itemRow(_ item: StudyLibraryItem) -> some View {
        let meta = metadata(for: item)
        return HStack(spacing: 12) {
            Image(systemName: item.icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(Theme.accent)
                .frame(width: 42, height: 42)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(Theme.serif(16, .bold))
                    .foregroundColor(Theme.text)
                    .lineLimit(2)
                Text(item.subtitle)
                    .font(.caption)
                    .foregroundColor(Theme.muted)
                    .lineLimit(1)
                if !meta.topic.isEmpty {
                    Text(meta.topic)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(Theme.accent)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundColor(Theme.muted.opacity(0.7))
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical")
                .font(.system(size: 34))
                .foregroundColor(Theme.accent)
            Text(query.isEmpty ? "Библиотека пока пуста" : "Ничего не найдено")
                .font(Theme.serif(20, .bold))
                .foregroundColor(Theme.text)
            Text(query.isEmpty
                 ? "Расшифруй запись, создай конспект или сохрани результат StudyLab — материалы появятся здесь автоматически."
                 : "Попробуй изменить поисковый запрос или выбранный предмет.")
                .font(.subheadline)
                .foregroundColor(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }
}

private struct StudyLibraryDetailView: View {
    let item: StudyLibraryItem
    let metadata: StudyLibraryMetadata
    let relatedItems: [StudyLibraryRelatedLink]
    let sourceItem: StudyLibraryRelatedLink?
    let recordings: [Rec]

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        Label(item.kind, systemImage: item.icon)
                        if !metadata.subject.isEmpty {
                            Text("·")
                            Text(metadata.subject)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.accent)

                    Text(item.title)
                        .font(Theme.serif(27, .bold))
                        .foregroundColor(Theme.text)

                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundColor(Theme.muted)

                    Text(item.date.formatted(date: .long, time: .shortened))
                        .font(.caption2)
                        .foregroundColor(Theme.muted)

                    Divider().overlay(Theme.line)

                    if let sourceItem = sourceItem {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("ИСХОДНЫЙ МАТЕРИАЛ")
                                .font(.caption.weight(.semibold))
                                .tracking(0.8)
                                .foregroundColor(Theme.muted)
                            NavigationLink(destination: StudyLibraryDetailView(
                                item: sourceItem.item,
                                metadata: sourceItem.metadata,
                                relatedItems: [],
                                sourceItem: nil,
                                recordings: recordings
                            )) {
                                relatedRow(sourceItem)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !relatedItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("СОЗДАНО ИЗ ЭТОГО МАТЕРИАЛА")
                                .font(.caption.weight(.semibold))
                                .tracking(0.8)
                                .foregroundColor(Theme.muted)
                            ForEach(relatedItems) { link in
                                NavigationLink(destination: StudyLibraryDetailView(
                                    item: link.item,
                                    metadata: link.metadata,
                                    relatedItems: [],
                                    sourceItem: nil,
                                    recordings: recordings
                                )) {
                                    relatedRow(link)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if (item.kind == "Запись" || item.kind == "Конспект")
                        && !item.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        NavigationLink(destination: StudyLabView(
                            recordings: recordings,
                            initialSourceID: item.id
                        )) {
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .foregroundColor(Theme.bg)
                                Text("Изучить материал в StudyLab")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(Theme.bg)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .foregroundColor(Theme.bg.opacity(0.8))
                            }
                            .padding(14)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 13))
                        }
                        .buttonStyle(.plain)
                    }

                    if item.content.isEmpty {
                        Text(item.kind == "Запись"
                             ? "Для этой записи пока нет расшифровки."
                             : (item.kind == "Конспект"
                                ? "На страницах пока нет распознанного текста."
                                : "В этом материале пока нет текста."))
                            .foregroundColor(Theme.muted)
                    } else {
                        Text(.init(item.content))
                            .font(.body)
                            .foregroundColor(Theme.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Материал")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func relatedRow(_ link: StudyLibraryRelatedLink) -> some View {
        HStack(spacing: 10) {
            Image(systemName: link.item.icon)
                .foregroundColor(Theme.accent)
                .frame(width: 34, height: 34)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(link.item.title)
                    .font(Theme.serif(15, .bold))
                    .foregroundColor(Theme.text)
                    .lineLimit(2)
                Text(link.item.kind)
                    .font(.caption)
                    .foregroundColor(Theme.muted)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundColor(Theme.muted)
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

}

private struct StudyLibraryMetadataEditor: View {
    let title: String
    let initialSubject: String
    let initialTopic: String
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var subject: String
    @State private var topic: String

    init(title: String, initialSubject: String, initialTopic: String,
         onSave: @escaping (String, String) -> Void) {
        self.title = title
        self.initialSubject = initialSubject
        self.initialTopic = initialTopic
        self.onSave = onSave
        _subject = State(initialValue: initialSubject)
        _topic = State(initialValue: initialTopic)
    }

    var body: some View {
        NavigationView {
            Form {
                Section("Материал") {
                    Text(title)
                        .foregroundColor(Theme.muted)
                }
                Section("Организация") {
                    TextField("Предмет, например Физика", text: $subject)
                    TextField("Тема, например Кинематика", text: $topic)
                }
                Section {
                    Text("Эти категории сохраняются отдельно от исходного материала. Запись или конспект не изменяются.")
                        .font(.footnote)
                        .foregroundColor(Theme.muted)
                }
            }
            .navigationTitle("Категории")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        onSave(subject, topic)
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .tint(Theme.accent)
    }
}
