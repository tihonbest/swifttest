import SwiftUI

// MARK: - Persistent local AI conversations

struct AIChatMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    var id: UUID = UUID()
    var role: Role
    var content: String
    var createdAt: Date = Date()
}

struct AIChat: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String = "Новый чат"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var messages: [AIChatMessage] = []

    var preview: String {
        messages.last?.content ?? "Начни новый разговор"
    }
}

@MainActor
final class AIChatStore: ObservableObject {
    static let shared = AIChatStore()

    @Published private(set) var chats: [AIChat] = []

    private let fileManager = FileManager.default
    private var storageURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("AIChats", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("chats.json")
    }

    private init() { reload() }

    func reload() {
        guard let data = try? Data(contentsOf: storageURL),
              let saved = try? JSONDecoder().decode([AIChat].self, from: data) else {
            chats = []
            return
        }
        chats = saved.sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    func createChat() -> UUID {
        let chat = AIChat()
        chats.insert(chat, at: 0)
        persist()
        return chat.id
    }

    func append(_ message: AIChatMessage, to chatID: UUID) {
        guard let index = chats.firstIndex(where: { $0.id == chatID }) else { return }
        chats[index].messages.append(message)
        chats[index].updatedAt = Date()

        if message.role == .user && chats[index].title == "Новый чат" {
            let firstLine = message.content
                .components(separatedBy: .newlines)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let words = firstLine.split(whereSeparator: { $0.isWhitespace })
            let title = words.prefix(7).joined(separator: " ")
            if !title.isEmpty {
                chats[index].title = String(title.prefix(48))
            }
        }

        persist()
    }

    func delete(_ chatID: UUID) {
        chats.removeAll { $0.id == chatID }
        persist()
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(chats)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // Keep the in-memory conversation available if storage is temporarily unavailable.
        }
    }
}

// MARK: - Chat list

struct AIChatListView: View {
    @ObservedObject private var store = AIChatStore.shared
    @State private var activeChatID: UUID?
    @State private var chatToDelete: AIChat?

    var body: some View {
        ZStack {
            Background()

            // Keep the List mounted even when it is empty. Replacing the root
            // content while a NavigationLink is active can reset the navigation
            // stack on iPad, especially when a chat receives its first message.
            List {
                ForEach(store.chats) { chat in
                    NavigationLink(destination: AIChatConversationView(chatID: chat.id)) {
                        HStack(spacing: 12) {
                            Image(systemName: "bubble.left")
                                .font(.title3)
                                .foregroundColor(Theme.accent)
                                .frame(width: 38, height: 38)
                                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 11))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chat.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(Theme.text)
                                    .lineLimit(1)
                                Text(chat.preview)
                                    .font(.caption)
                                    .foregroundColor(Theme.muted)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            Text(chat.updatedAt, style: .relative)
                                .font(.caption2)
                                .foregroundColor(Theme.muted)
                        }
                        .padding(.vertical, 5)
                    }
                    .listRowBackground(Theme.surface)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            chatToDelete = chat
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if store.chats.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 38, weight: .light))
                            .foregroundColor(Theme.accent)
                        Text("Твои разговоры с ИИ")
                            .font(Theme.serif(21, .bold))
                            .foregroundColor(Theme.text)
                        Text("Создай чат и общайся с локальной нейросетью. История останется на устройстве.")
                            .font(.subheadline)
                            .foregroundColor(Theme.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 340)
                        Button(action: openNewChat) {
                            Label("Новый чат", systemImage: "plus")
                                .font(.headline)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 11)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .padding(.top, 5)
                    }
                    .padding(28)
                }
            }

            NavigationLink(
                destination: Group {
                    if let id = activeChatID {
                        AIChatConversationView(chatID: id)
                    } else {
                        EmptyView()
                    }
                },
                isActive: Binding(
                    get: { activeChatID != nil },
                    set: { if !$0 { activeChatID = nil } }
                )
            ) {
                EmptyView()
            }
            .hidden()
        }
        .navigationTitle("ИИ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: openNewChat) {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("Новый чат")
            }
        }
        .alert("Удалить чат?", isPresented: Binding(
            get: { chatToDelete != nil },
            set: { if !$0 { chatToDelete = nil } }
        )) {
            Button("Удалить", role: .destructive) {
                if let chat = chatToDelete { store.delete(chat.id) }
                chatToDelete = nil
            }
            Button("Отмена", role: .cancel) { chatToDelete = nil }
        } message: {
            Text("Переписка будет удалена с устройства.")
        }
        .tint(Theme.accent)
    }

    private func openNewChat() {
        activeChatID = store.createChat()
    }
}

// MARK: - Conversation

private struct AIChatConversationView: View {
    let chatID: UUID

    @ObservedObject private var store = AIChatStore.shared
    @ObservedObject private var aiHub = LocalAIHub.shared
    @State private var draft = ""
    @State private var errorText: String?
    @FocusState private var inputFocused: Bool

    private var chat: AIChat? {
        store.chats.first(where: { $0.id == chatID })
    }

    var body: some View {
        VStack(spacing: 0) {
            if !aiHub.isAIEnabled || !aiHub.hasInstalledModel {
                modelNotice
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if let chat = chat {
                            ForEach(chat.messages) { message in
                                messageBubble(message)
                                    .id(message.id)
                            }
                        }

                        if aiHub.isGenerating && aiHub.activeRecID == "chat" {
                            HStack(alignment: .top, spacing: 10) {
                                ProgressView().tint(Theme.accent)
                                Group {
                                    if aiHub.streamingText.isEmpty {
                                        Text("Думаю…").foregroundColor(Theme.muted)
                                    } else {
                                        NotebookMarkdownView(markdown: aiHub.streamingText)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                            .id("streaming")
                        }
                    }
                    .padding(16)
                }
                .onChange(of: chat?.messages.count ?? 0) { _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        if let last = chat?.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onChange(of: aiHub.streamingText) { _ in
                    if aiHub.isGenerating {
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo("streaming", anchor: .bottom) }
                    }
                }
            }

            composer
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle(chat?.title ?? "Чат")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Не удалось получить ответ", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("ОК") { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }

    private var modelNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundColor(Theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(aiHub.isAIEnabled ? "Нужна модель ИИ" : "Локальный ИИ выключен")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.text)
                Text(aiHub.isAIEnabled
                     ? "Скачай модель в Настройки → Искусственный интеллект, чтобы начать общение."
                     : "Включи локальный ИИ в Настройках.")
                    .font(.caption)
                    .foregroundColor(Theme.muted)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accentSoft)
    }

    private func messageBubble(_ message: AIChatMessage) -> some View {
        HStack {
            if message.role == .assistant {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .foregroundColor(Theme.accent)
                        Text("Локальный ИИ")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(Theme.muted)
                    }
                    NotebookMarkdownView(markdown: message.content)
                }
                .padding(14)
                .frame(maxWidth: 620, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                Spacer(minLength: 28)
            } else {
                Spacer(minLength: 42)
                Text(message.content)
                    .font(.system(size: 16))
                    .foregroundColor(.white)
                    .padding(14)
                    .frame(maxWidth: 620, alignment: .leading)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Спроси что-нибудь…", text: $draft, axis: .vertical)
                .font(.system(size: 16))
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.line, lineWidth: 0.8))
                .disabled(aiHub.isGenerating)

            Button {
                if aiHub.isGenerating {
                    aiHub.stop()
                } else {
                    send()
                }
            } label: {
                Image(systemName: aiHub.isGenerating ? "stop.fill" : "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .background(Theme.accent, in: Circle())
            }
            .disabled(!aiHub.isGenerating && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(aiHub.isGenerating ? "Остановить ответ" : "Отправить")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.bg)
    }

    private func send() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !aiHub.isGenerating else { return }
        guard aiHub.isAIEnabled else {
            errorText = "Локальный ИИ выключен. Включи его в Настройках."
            return
        }
        guard aiHub.hasInstalledModel else {
            errorText = "Сначала скачай модель локального ИИ в Настройки → Искусственный интеллект."
            return
        }

        store.append(AIChatMessage(role: .user, content: question), to: chatID)
        draft = ""
        inputFocused = false

        let history = (store.chats.first(where: { $0.id == chatID })?.messages ?? [])
            .dropLast()
            .suffix(10)
            .map { message in
                "\(message.role == .user ? "Пользователь" : "Ассистент"): \(message.content)"
            }
            .joined(separator: "\n\n")

        let prompt = """
        ИСТОРИЯ ДИАЛОГА:
        \(history.isEmpty ? "Это начало разговора." : history)

        НОВОЕ СООБЩЕНИЕ ПОЛЬЗОВАТЕЛЯ:
        \(question)

        Ответь именно на последнее сообщение. Учитывай историю диалога, сохраняй контекст и не повторяй предыдущие ответы.
        """
        let system = """
        Ты — универсальный локальный ИИ-помощник внутри приложения. Отвечай на русском языке, если пользователь не попросил другой язык.
        Давай прямые, точные и полезные ответы. Всегда оформляй ответ в читаемом Markdown, а не сплошным длинным текстом.

        ПРАВИЛА СТРУКТУРЫ:
        - Начинай с прямого ответа на вопрос.
        - Если ответ состоит из нескольких смысловых частей, используй короткие заголовки второго уровня (##) и при необходимости подзаголовки (###).
        - Перечисления и варианты оформляй маркированными списками; последовательность действий — нумерованным списком.
        - Важные термины, выводы и значения выделяй **полужирным**.
        - Для сравнений используй Markdown-таблицу, только если она действительно делает сравнение понятнее.
        - Примеры программного кода оформляй fenced code blocks с указанием языка.
        - Разбивай текст на короткие абзацы по 2–4 предложения.
        - Не добавляй заголовки ради заголовков: для простого короткого ответа достаточно одного-двух аккуратных абзацев.
        - Не оборачивай весь ответ в блок кода. Используй стандартный Markdown без HTML.

        Учитывай историю разговора и связывай новые вопросы с предыдущим контекстом. Если не знаешь ответа или данных недостаточно, честно скажи об этом. Не выдумывай факты и источники.
        """
        aiHub.runChat(systemPrompt: system, userPrompt: prompt) { result, error in
            if let result = result, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store.append(AIChatMessage(role: .assistant, content: result), to: chatID)
            } else if let error = error {
                errorText = error
            }
        }
    }
}
