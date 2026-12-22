import SwiftUI
import WebKit

@MainActor
private final class BrowserTab: NSObject, ObservableObject, WKNavigationDelegate, WKDownloadDelegate, Identifiable {
    let id = UUID()
    let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    @Published var address = ""
    @Published var title = "Новая вкладка"
    @Published var loading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var message: String?
    @Published var downloadedPDF: URL?
    var visited: ((URL) -> Void)?
    private var downloads: [ObjectIdentifier: URL] = [:]

    override init() {
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func open(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let candidate = value.contains("://") ? value : "https://" + value
        if let url = URL(string: candidate), Self.isWebURL(url),
           !value.contains(where: { $0.isWhitespace }),
           value.contains("://") || url.host?.contains(".") == true {
            webView.load(URLRequest(url: url))
            return
        }
        var search = URLComponents(string: "https://duckduckgo.com/")
        search?.queryItems = [URLQueryItem(name: "q", value: value)]
        if let url = search?.url { webView.load(URLRequest(url: url)) }
    }

    private static func isWebURL(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, Self.isWebURL(url) else { return .cancel }
        if action.targetFrame == nil {
            webView.load(action.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, response.response.mimeType == "application/pdf",
           let url = response.response.url, Self.isWebURL(url) { return .download }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        loading = false
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard response.mimeType == "application/pdf" else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("Document.pdf")
            downloads[ObjectIdentifier(download)] = file
            return file
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        discardPDF()
        downloadedPDF = downloads.removeValue(forKey: ObjectIdentifier(download))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloads.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        message = error.localizedDescription
    }

    func discardPDF() {
        if let downloadedPDF {
            try? FileManager.default.removeItem(at: downloadedPDF.deletingLastPathComponent())
        }
        downloadedPDF = nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
        message = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        address = webView.url?.absoluteString ?? address
        title = webView.title ?? address
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if let url = webView.url { visited?(url) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading = false
        if (error as NSError).code != NSURLErrorCancelled { message = error.localizedDescription }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        message = "Страница остановлена. Перезагрузи её, чтобы продолжить."
    }
}

private struct BrowserSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct InAppBrowser: View {
    @AppStorage("browser.history") private var historyData = ""
    @AppStorage("browser.bookmarks") private var bookmarkData = ""
    @State private var tabs = [BrowserTab()]
    @State private var selectedIndex = 0
    @State private var full = false
    @State private var notebookID: UUID?
    @Environment(\.appMotion) private var motion

    private var current: BrowserTab { tabs[selectedIndex] }
    private var history: [String] { historyData.split(separator: "\n").map(String.init) }
    private var bookmarks: [String] { bookmarkData.split(separator: "\n").map(String.init) }

    var body: some View {
        GeometryReader { geometry in
            let historyStorage = $historyData
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if !full {
                        HStack {
                            Menu {
                                ForEach(tabs.indices, id: \.self) { index in
                                    Button(tabs[index].title) { selectedIndex = index }
                                }
                                Button("Новая вкладка", systemImage: "plus") {
                                    tabs.append(BrowserTab())
                                    selectedIndex = tabs.count - 1
                                }.disabled(tabs.count >= 8)
                                Button("Закрыть вкладку", systemImage: "xmark") {
                                    current.discardPDF()
                                    tabs.remove(at: selectedIndex)
                                    if tabs.isEmpty { tabs.append(BrowserTab()) }
                                    selectedIndex = min(selectedIndex, tabs.count - 1)
                                }
                            } label: { Label("\(tabs.count)", systemImage: "square.on.square") }

                            Menu {
                                Section("Закладки") {
                                    ForEach(bookmarks, id: \.self) { address in
                                        Button(address) { current.open(address) }
                                    }
                                }
                                Section("История") {
                                    ForEach(history.prefix(25), id: \.self) { address in
                                        Button(address) { current.open(address) }
                                    }
                                }
                                Button("Очистить историю и данные сайтов", role: .destructive) {
                                    historyData = ""
                                    let data = WKWebsiteDataStore.default()
                                    data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                    modifiedSince: .distantPast) {}
                                    tabs.forEach { $0.discardPDF() }
                                    tabs = [BrowserTab()]
                                    selectedIndex = 0
                                }
                            } label: { Label("История и закладки", systemImage: "clock") }
                                .labelStyle(.iconOnly)

                            if geometry.size.width >= 760 {
                                Button {
                                    notebookID = NotebookStore.shared.create(title: "Заметки к веб-странице")
                                } label: { Label("Конспект рядом", systemImage: "pencil.and.outline") }
                            }
                            Spacer()
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                    BrowserPage(tab: current, full: $full) { url in
                        let address = url.absoluteString
                        let previous = historyStorage.wrappedValue.split(separator: "\n").map(String.init)
                        historyStorage.wrappedValue = ([address] + previous.filter { $0 != address }).prefix(100).joined(separator: "\n")
                    } toggleBookmark: { url in
                        let address = url.absoluteString
                        let updated = bookmarks.contains(address) ? bookmarks.filter { $0 != address } : [address] + bookmarks
                        bookmarkData = updated.joined(separator: "\n")
                    }
                    .id(current.id)
                }
                if geometry.size.width >= 760, !full, let notebookID {
                    Divider()
                    NotebookEditorView(notebookID: notebookID, onClose: { self.notebookID = nil })
                        .frame(width: geometry.size.width * 0.42)
                }
            }
            .animation(motion.panel, value: full)
        }
        .background(Theme.bg)
    }
}

private struct BrowserPage: View {
    @ObservedObject var tab: BrowserTab
    @Binding var full: Bool
    var visit: (URL) -> Void
    var toggleBookmark: (URL) -> Void
    @ObservedObject private var ai = LocalAIHub.shared
    @State private var draft = ""
    @State private var extractedText = ""
    @State private var sourceURL: URL?
    @State private var answer = ""
    @State private var showReader = false
    @State private var requestID = "web-" + UUID().uuidString
    @State private var resultKind = "summary"
    @State private var resultID = UUID()

    var body: some View {
        VStack(spacing: 0) {
            if !full {
                HStack {
                    Button { tab.webView.goBack() } label: { Image(systemName: "chevron.left") }
                        .disabled(!tab.canGoBack).accessibilityLabel("Назад")
                    Button { tab.webView.goForward() } label: { Image(systemName: "chevron.right") }
                        .disabled(!tab.canGoForward).accessibilityLabel("Вперёд")
                    Button { tab.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Перезагрузить")
                    TextField("Адрес или поиск", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { tab.open(draft) }
                    Menu {
                        Button("Переключить закладку", systemImage: "bookmark") {
                            if let url = tab.webView.url { toggleBookmark(url) }
                        }
                        Button("Режим чтения", systemImage: "text.alignleft") { extract(selection: false) }
                        Button("Разобрать выделение", systemImage: "sparkles") { extract(selection: true) }
                        Button("На весь экран", systemImage: "arrow.up.left.and.arrow.down.right") { full = true }
                    } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Действия страницы")
                }.padding(10)
            }
            if tab.loading { ProgressView().frame(maxWidth: .infinity).padding(5) }
            if let message = tab.message {
                Text(message).font(.footnote).foregroundStyle(Theme.muted).padding(8)
            }
            if let pdf = tab.downloadedPDF {
                HStack {
                    Button("Импортировать PDF в книги") {
                        let library = BooksLibraryStore.shared
                        library.errorMessage = nil
                        library.importPDFs([pdf])
                        if let error = library.errorMessage { tab.message = error }
                        else { tab.discardPDF(); tab.message = "PDF добавлен в книги." }
                    }
                    Button("Отмена") { tab.discardPDF() }
                }.padding(8)
            }
            BrowserSurface(webView: tab.webView)
                .overlay(alignment: .bottomTrailing) {
                    if full {
                        Button("Вернуть панели", systemImage: "arrow.down.right.and.arrow.up.left") { full = false }
                            .buttonStyle(.borderedProminent).padding()
                    }
                }
        }
        .onAppear {
            draft = tab.address
            tab.visited = visit
        }
        .onChange(of: tab.address) { _, address in draft = address }
        .sheet(isPresented: $showReader, onDismiss: {
            if ai.activeRecID == requestID { ai.stop() }
        }) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let sourceURL { Text(sourceURL.absoluteString).font(.caption).textSelection(.enabled) }
                        Menu("Обработать локальным ИИ") {
                            Button("Объяснить") { generate("explain", "Объясни этот текст простыми словами.") }
                            Button("Конспект") { generate("summary", "Составь структурированный конспект.") }
                            Button("Перевод") { generate("explain", "Переведи на русский, а русский текст на английский.") }
                            Button("Карточки") {
                                generate("cards", #"Верни массив карточек JSON [{"question":"Вопрос","answer":"Ответ"}]."#)
                            }
                        }.disabled(ai.isGenerating)
                        if ai.activeRecID == requestID {
                            ProgressView("Генерация…")
                            Button("Отменить") { ai.stop() }
                        }
                        if !answer.isEmpty {
                            NotebookMarkdownView(markdown: answer)
                            Button("Сохранить в учебном центре", action: save)
                        }
                        Text(extractedText).textSelection(.enabled)
                    }.padding()
                }
                .navigationTitle("Текст страницы")
                .toolbar { Button("Готово") { showReader = false } }
                .alert("Браузер", isPresented: Binding(
                    get: { tab.message != nil }, set: { if !$0 { tab.message = nil } }
                )) { Button("ОК", role: .cancel) {} } message: { Text(tab.message ?? "") }
            }
        }
    }

    private func extract(selection: Bool) {
        guard let url = tab.webView.url else { return }
        tab.message = nil
        let script = selection
            ? "String(window.getSelection()).slice(0, 8000)"
            : "(document.querySelector('article, main') || document.body)?.innerText.slice(0, 16000) || ''"
        Task {
            do {
                let output = try await tab.webView.evaluateJavaScript(script) as? String ?? ""
                guard url == tab.webView.url else { return }
                guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    tab.message = selection ? "Сначала выдели текст на странице." : "На странице нет доступного текста."
                    return
                }
                sourceURL = url
                extractedText = output
                answer = ""
                showReader = true
            } catch {
                tab.message = error.localizedDescription
            }
        }
    }

    private func generate(_ kind: String, _ instruction: String) {
        ai.runNotebookTask(input: extractedText, instruction: instruction, requestID: requestID) { output, error in
            if let error { tab.message = error; return }
            guard let output else { return }
            if kind == "cards" {
                let cards = StudyReviewParser.parseGenerated(output)
                guard !cards.isEmpty else { tab.message = "Модель не вернула полные карточки."; return }
                answer = StudyReviewParser.markdown(for: cards)
            } else {
                answer = output
            }
            resultKind = kind
            resultID = UUID()
        }
    }

    private func save() {
        guard let sourceURL else { return }
        let item = StudyLabArtifact(id: resultID, title: tab.title, sourceTitle: sourceURL.absoluteString,
                                    kind: resultKind, markdown: answer, sourceID: sourceURL.absoluteString)
        tab.message = StudyLabStore.shared.save(item) ? "Материал сохранён." : "Не удалось сохранить материал."
    }
}
