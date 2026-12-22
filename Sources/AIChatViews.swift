import SwiftUI
import PhotosUI
import Vision
import AVFoundation
import UIKit


private struct AIChatCameraPicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.presentationMode) private var presentationMode

    func makeCoordinator() -> Coordinator {
        Coordinator(image: $image) {
            presentationMode.wrappedValue.dismiss()
        }
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        @Binding private var image: UIImage?
        private let dismiss: () -> Void

        init(image: Binding<UIImage?>, dismiss: @escaping () -> Void) {
            _image = image
            self.dismiss = dismiss
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let picked = info[.originalImage] as? UIImage {
                image = picked
            }
            dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}

// MARK: - Persistent local AI conversations

struct AIChatMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    var id: UUID = UUID()
    var role: Role
    var content: String
    var imageData: Data? = nil
    var imageOCRText: String? = nil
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
    @Published var storageError: String?

    var drafts: [UUID: String] = [:]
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
        drafts[chatID] = nil
        chats.removeAll { $0.id == chatID }
        persist()
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(chats)
            try data.write(to: storageURL, options: .atomic)
            storageError = nil
        } catch {
            // Keep the in-memory conversation available, but make the persistence failure visible.
            storageError = "Не удалось сохранить переписку. Проверь свободное место и доступ к хранилищу."
        }
    }
}

// MARK: - Chat list

struct AIChatListView: View {
    let selection: String
    let open: (UUID) -> Void
    @ObservedObject private var store = AIChatStore.shared
    @State private var search = ""
    @State private var chatToDelete: AIChat?
    private var matches: [AIChat] { store.chats.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.messages.contains { $0.content.localizedCaseInsensitiveContains(search) } } }

    var body: some View {
        ZStack {
            Background()

            List {
                ForEach(matches) { chat in
                    Button { open(chat.id) } label: {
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
                    .listRowBackground(selection == chat.id.uuidString ? Theme.accentSoft : Theme.surface)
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
            .alert("Не удалось сохранить переписку", isPresented: Binding(
                get: { store.storageError != nil },
                set: { if !$0 { store.storageError = nil } }
            )) {
                Button("Понятно", role: .cancel) { store.storageError = nil }
            } message: {
                Text(store.storageError ?? "")
            }
            .overlay {
                if !store.chats.isEmpty && matches.isEmpty { Text("Ничего не найдено").foregroundColor(Theme.muted) }
                else if store.chats.isEmpty {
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

        }
        .searchable(text: $search, prompt: "Поиск по перепискам")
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
                if let chat = chatToDelete {
                    if LocalAIHub.shared.activeRecID == "chat-" + chat.id.uuidString { LocalAIHub.shared.stop() }
                    store.delete(chat.id)
                }
                chatToDelete = nil
            }
            Button("Отмена", role: .cancel) { chatToDelete = nil }
        } message: {
            Text("Переписка будет удалена с устройства.")
        }
        .tint(Theme.accent)
    }

    private func openNewChat() {
        open(store.createChat())
    }
}

// MARK: - Conversation

struct AIChatConversationView: View {
    @Environment(\.appMotion) private var motion
    let chatID: UUID

    @ObservedObject private var store = AIChatStore.shared
    @ObservedObject private var aiHub = LocalAIHub.shared
    @State private var draft = ""
    @State private var errorText: String?
    @State private var selectedImage: UIImage?
    @State private var showCamera = false
    @State private var showPhotoPicker = false
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var isPreparingImage = false
    @AppStorage("aiChatResponseMode") private var responseMode = "normal"
    @AppStorage("aiChatHistoryCount") private var aiChatHistoryCount = 10
    @FocusState private var inputFocused: Bool

    private var chat: AIChat? {
        store.chats.first(where: { $0.id == chatID })
    }

    private var modelSupportsThinking: Bool {
        (aiHub.resolvedModelID ?? "").lowercased().hasPrefix("qwen3")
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
                            if chat.messages.isEmpty {
                                starterPrompts
                            }
                            ForEach(chat.messages) { message in
                                messageBubble(message)
                                    .id(message.id)
                            }
                        }

                        if aiHub.isGenerating && aiHub.activeRecID == "chat-" + chatID.uuidString {
                            HStack(alignment: .top, spacing: 10) {
                                ProgressView().tint(Theme.accent)
                                Group {
                                    if isPreparingImage || (modelSupportsThinking && responseMode == "think") {
                                        Text(isPreparingImage ? "Распознаю текст на изображении…" : "Провожу тщательный анализ…")
                                            .foregroundColor(Theme.muted)
                                    } else if aiHub.streamingText.isEmpty {
                                        Text("Думаю…").foregroundColor(Theme.muted)
                                    } else {
                                        NotebookMarkdownView(markdown: aiHub.streamingText)
                                            .font(.system(size: 16))
                                            .foregroundColor(Theme.text)
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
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
                    withAnimation(motion.panel) {
                        if let last = chat?.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onChange(of: aiHub.streamingText) { _ in
                    if aiHub.isGenerating {
                        // Avoid animating the entire scroll view for every streamed update.
                        proxy.scrollTo("streaming", anchor: .bottom)
                    }
                }
            }

            composer
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear { draft = store.drafts[chatID] ?? draft }
        .onChange(of: draft) { value in
            if chat != nil { store.drafts[chatID] = value.isEmpty ? nil : value }
        }
        .navigationTitle(chat?.title ?? "Чат")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: photoPickerItem) { item in
            guard let item else { return }
            Task {
                do {
                    if let data = try await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        selectedImage = optimizedImage(image)
                    }
                } catch {
                    errorText = "Не удалось открыть изображение из галереи."
                }
                photoPickerItem = nil
            }
        }
        .sheet(isPresented: $showCamera) {
            AIChatCameraPicker(image: $selectedImage)
                .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoPickerItem, matching: .images)
        .alert("Не удалось получить ответ", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("ОК") { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }


    private var timeBasedGreeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Доброе утро"
        case 12..<18: return "Добрый день"
        case 18..<23: return "Добрый вечер"
        default: return "Доброй ночи"
        }
    }

    private var starterPrompts: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 27, weight: .medium))
                    .foregroundColor(Theme.accent)
                    .padding(.bottom, 2)
                Text(timeBasedGreeting)
                    .font(Theme.serif(30, .bold))
                    .foregroundColor(Theme.text)
                Text("Я рядом, чтобы помочь разобраться в сложном, придумать идею или решить задачу. С чего начнём?")
                    .font(.subheadline)
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 8)

            Text("Попробуй спросить")
                .font(Theme.serif(20, .bold))
                .foregroundColor(Theme.text)

            ForEach(["Объясни тему простыми словами", "Помоги решить задачу по шагам", "Составь краткий конспект"], id: \.self) { prompt in
                Button {
                    draft = prompt
                    inputFocused = true
                } label: {
                    HStack {
                        Text(prompt)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "arrow.up.left")
                            .font(.caption)
                    }
                    .foregroundColor(Theme.text)
                    .padding(12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).stroke(Theme.line, lineWidth: 0.8))
                }
                .buttonStyle(ElasticPressStyle())
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(.top, 36)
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
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .foregroundColor(Theme.accent)
                        Text("Локальный ИИ")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(Theme.muted)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = message.content
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                                .foregroundColor(Theme.muted)
                        }
                        .accessibilityLabel("Скопировать ответ")
                    }
                    NotebookMarkdownView(markdown: message.content)
                }
                .padding(14)
                .frame(maxWidth: 620, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                Spacer(minLength: 28)
            } else {
                Spacer(minLength: 42)
                VStack(alignment: .leading, spacing: 8) {
                    if let data = message.imageData, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 280, maxHeight: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                    }
                    Text(message.content)
                        .font(.system(size: 16))
                    if let recognized = message.imageOCRText, !recognized.isEmpty {
                        Label("Текст на фото распознан", systemImage: "text.viewfinder")
                            .font(.caption2.weight(.medium))
                            .foregroundColor(.white.opacity(0.82))
                    }
                }
                .foregroundColor(.white)
                .padding(12)
                .frame(maxWidth: 620, alignment: .leading)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 9) {
            if let image = selectedImage {
                HStack(spacing: 10) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Изображение прикреплено")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Theme.text)
                        Text("Текст будет распознан на устройстве")
                            .font(.caption)
                            .foregroundColor(Theme.muted)
                    }
                    Spacer()
                    Button {
                        selectedImage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundColor(Theme.muted)
                    }
                    .accessibilityLabel("Убрать изображение")
                }
                .padding(9)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 13))
                .transition(motion.entrance())
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("Выбрать из галереи", systemImage: "photo")
                    }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button {
                            showCamera = true
                        } label: {
                            Label("Сделать фото", systemImage: "camera")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(Theme.accent)
                        .frame(width: 42, height: 44)
                        .background(Theme.surface, in: Circle())
                }
                .disabled(aiHub.isGenerating || isPreparingImage)
                .accessibilityLabel("Прикрепить изображение")

                TextField("Спроси что-нибудь…", text: $draft, axis: .vertical)
                    .font(.system(size: 16))
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.line, lineWidth: 0.8))
                    .disabled(aiHub.isGenerating || isPreparingImage)

                Menu {
                    Button { responseMode = "normal" } label: {
                        Label("Обычный ответ", systemImage: responseMode == "normal" ? "checkmark.circle.fill" : "text.alignleft")
                    }
                    Button { responseMode = "detailed" } label: {
                        Label("Подробно", systemImage: responseMode == "detailed" ? "checkmark.circle.fill" : "text.alignjustified")
                    }
                    Button { responseMode = "steps" } label: {
                        Label("По шагам", systemImage: responseMode == "steps" ? "checkmark.circle.fill" : "list.number")
                    }
                    if modelSupportsThinking {
                        Button { responseMode = "think" } label: {
                            Label("Тщательный анализ · Qwen3", systemImage: responseMode == "think" ? "checkmark.circle.fill" : "brain")
                        }
                    } else {
                        Button {} label: {
                            Label("Размышление доступно в Qwen3", systemImage: "brain")
                        }
                        .disabled(true)
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Theme.accent)
                        .frame(width: 38, height: 44)
                }
                .accessibilityLabel("Режим ответа")

                Button {
                    if aiHub.isGenerating {
                        aiHub.stop()
                    } else {
                        send()
                    }
                } label: {
                    Image(systemName: aiHub.isGenerating ? "stop.fill" : (isPreparingImage ? "ellipsis" : "arrow.up"))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Theme.accent, in: Circle())
                }
                .buttonStyle(ElasticPressStyle(prominent: true))
                .disabled(aiHub.isGenerating && aiHub.activeRecID != "chat-" + chatID.uuidString)
                .disabled(!aiHub.isGenerating && (isPreparingImage || (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedImage == nil)))
                .accessibilityLabel(aiHub.isGenerating ? "Остановить ответ" : "Отправить")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.bg)
        .animation(motion.panel, value: selectedImage != nil)
    }

    private func send() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!question.isEmpty || selectedImage != nil), !aiHub.isGenerating, !isPreparingImage else { return }
        guard aiHub.isAIEnabled else {
            errorText = "Локальный ИИ выключен. Включи его в Настройках."
            return
        }
        guard aiHub.hasInstalledModel else {
            errorText = "Сначала скачай модель локального ИИ в Настройки → Искусственный интеллект."
            return
        }

        let attachedImage = selectedImage
        let imageData = attachedImage.flatMap { optimizedImage($0).jpegData(compressionQuality: 0.68) }
        let visibleQuestion = question.isEmpty ? "Помоги решить задание на изображении." : question
        isPreparingImage = imageData != nil
        inputFocused = false

        Task {
            var recognizedText = ""
            if let imageData {
                do {
                    recognizedText = try await recognizeText(from: imageData)
                } catch {
                    isPreparingImage = false
                    errorText = "Не удалось распознать текст на изображении. Попробуй сделать более чёткое фото."
                    return
                }
                guard !recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    isPreparingImage = false
                    errorText = "На фото не удалось найти текст. Попробуй приблизить задание и сделать снимок при хорошем освещении."
                    return
                }
            }

            guard !aiHub.isGenerating, chat != nil else { isPreparingImage = false; return }
            let userMessage = AIChatMessage(
                role: .user,
                content: visibleQuestion,
                imageData: imageData,
                imageOCRText: recognizedText.isEmpty ? nil : recognizedText
            )
            store.append(userMessage, to: chatID)
            selectedImage = nil
            store.drafts[chatID] = nil
            draft = ""

            let history = (store.chats.first(where: { $0.id == chatID })?.messages ?? [])
                .dropLast()
                .suffix(aiChatHistoryCount)
                .map { message in
                    let role = message.role == .user ? "Пользователь" : "Ассистент"
                    let imageText = message.imageOCRText.map { "\nРаспознанный текст с изображения:\n\($0)" } ?? ""
                    return "\(role): \(message.content)\(imageText)"
                }
                .joined(separator: "\n\n")

            let activeMode = modelSupportsThinking ? responseMode : (responseMode == "think" ? "detailed" : responseMode)
            let thinkingDirective = modelSupportsThinking ? (activeMode == "think" ? "/think" : "/no_think") : ""
            let imageContext = recognizedText.isEmpty ? "" : """

            ТЕКСТ, РАСПОЗНАННЫЙ НА ФОТОГРАФИИ (Apple Vision, локально):
            \(recognizedText)

            Используй этот текст как условие задания. Если в условии есть формулы или символы, которые распознаны неоднозначно, предупреди об этом и попроси уточнить. В текущем режиме доступен именно распознанный текст, а не визуальное понимание рисунков и графиков.
            """
            let prompt = """
            ИСТОРИЯ ДИАЛОГА:
            \(history.isEmpty ? "Это начало разговора." : history)

            НОВОЕ СООБЩЕНИЕ ПОЛЬЗОВАТЕЛЯ:
            \(visibleQuestion)
            \(imageContext)

            Ответь именно на последнее сообщение. Учитывай историю диалога, сохраняй контекст и не повторяй предыдущие ответы.
            \(thinkingDirective)
            """
            let system = """
            Ты — локальный ИИ-помощник. Отвечай на русском, если не попросили другой язык.

            ГЛАВНОЕ ПРАВИЛО: не повторяй, не цитируй и не пересказывай сообщение пользователя вместо ответа. Определи, чего от тебя хотят, и сразу выполни просьбу или ответь на вопрос. Не начинай с переформулировки запроса. Если вопрос непонятен — задай один конкретный уточняющий вопрос. Если данных недостаточно — честно скажи об этом.

            Используй историю только для понимания контекста. Последнее сообщение пользователя — главная задача текущего ответа. Не продолжай старый ответ, если пользователь задал новую тему.

            Пиши содержательно и естественно в Markdown: короткие абзацы, списки для последовательностей и **выделение** важных выводов. Не добавляй заголовки к коротким ответам и не выдумывай факты.
            """
            let modeInstructions: String
            switch activeMode {
            case "detailed":
                modeInstructions = "РЕЖИМ: ПОДРОБНО. Дай развёрнутое объяснение, важные нюансы и уместные примеры, но избегай повторов."
            case "steps":
                modeInstructions = "РЕЖИМ: ПО ШАГАМ. Разбей решение на последовательные этапы, поясни каждый шаг и отдельно выдели итог."
            case "think":
                modeInstructions = "РЕЖИМ: ТЩАТЕЛЬНЫЙ АНАЛИЗ QWEN3. Внимательно проверь логику, вычисления и возможные ошибки. Покажи пользователю понятное обоснование и ключевые шаги, но не выводи внутренние черновые рассуждения."
            default:
                modeInstructions = "РЕЖИМ: ОБЫЧНЫЙ. Отвечай естественно, достаточно кратко и по существу."
            }
            let configuredSystem = system + "\n\n" + modeInstructions

            // OCR is complete; the generation phase must not keep showing the
            // image-recognition status for text-only prompts or completed OCR.
            isPreparingImage = false
            aiHub.runChat(chatID: chatID, systemPrompt: configuredSystem, userPrompt: prompt) { result, error in
                isPreparingImage = false
                if let result = result, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let cleaned = result
                        .replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    store.append(AIChatMessage(role: .assistant, content: cleaned.isEmpty ? result : cleaned), to: chatID)
                } else if let error = error {
                    errorText = error
                }
            }
        }
    }

    private func optimizedImage(_ image: UIImage) -> UIImage {
        let maxSide: CGFloat = 1600
        let largestSide = max(image.size.width, image.size.height)
        guard largestSide > maxSide, largestSide > 0 else { return image }
        let scale = maxSide / largestSide
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        UIGraphicsBeginImageContextWithOptions(size, true, 1)
        image.draw(in: CGRect(origin: .zero, size: size))
        let resized = UIGraphicsGetImageFromCurrentImageContext() ?? image
        UIGraphicsEndImageContext()
        return resized
    }

    private func recognizeText(from data: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true

            // Vision otherwise tends to prefer the device's default OCR language.
            // Put the current language first, but keep the other app language available.
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "ru"
            request.recognitionLanguages = preferred.hasPrefix("en")
                ? ["en-US", "ru-RU"]
                : ["ru-RU", "en-US"]

            let handler = VNImageRequestHandler(data: data, options: [:])
            try handler.perform([request])
            let observations = (request.results ?? []).sorted {
                if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.018 {
                    return $0.boundingBox.midY > $1.boundingBox.midY
                }
                return $0.boundingBox.minX < $1.boundingBox.minX
            }
            return observations
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
        }.value
    }
}
