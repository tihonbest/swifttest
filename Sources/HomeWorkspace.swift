import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct HomeWorkspace: View {
    @ObservedObject var recorder: Recorder
    @State private var picking = false
    @State private var syncing = false
    @State private var message = ""
    @State private var page: URL?
    @AppStorage("home.panel") private var address = ""
    @AppStorage("recorder.folder") private var bookmark = Data()
    @AppStorage("recorder.lastSync") private var lastSync = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Мой дом") {
                    TextField("Адрес панели", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Открыть панель", systemImage: "house") {
                        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
                              let host = url.host, url.user == nil, url.password == nil,
                              url.scheme == "https" || (url.scheme == "http" && host == "192.168.31.214" && url.port == 8765)
                        else { message = "Введите адрес HTTPS или адрес домашней панели."; return }
                        page = url
                    }
                }
                Section {
                    Button(bookmark.isEmpty ? "Выбрать папку iCloud Drive" : "Сменить папку", systemImage: "folder") { picking = true }
                    Button("Синхронизировать записи", systemImage: "arrow.triangle.2.circlepath") { sync() }
                        .disabled(bookmark.isEmpty || recorder.isRecording || recorder.finishing || recorder.busy)
                    if syncing { ProgressView("Сверяю записи…") }
                    if !lastSync.isEmpty { Text(lastSync).font(.footnote) }
                    if !bookmark.isEmpty {
                        Button("Отключить папку", role: .destructive) { bookmark = Data(); lastSync = ""; message = "" }
                    }
                } header: { Text("iPhone и iPad") } footer: {
                    Text("Выберите одну личную папку на обоих устройствах. Запускайте обмен по очереди. В папку попадут все завершённые записи, их текст и метки. Удаление остаётся локальным. Файлы в папке доступны через «Файлы».")
                }.disabled(syncing)
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle("Дом")
            .navigationDestination(isPresented: Binding(get: { page != nil }, set: { if !$0 { page = nil } })) {
                if let page { HomePanel(url: page).navigationTitle("Мой дом").navigationBarTitleDisplayMode(.inline) }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                do {
                    let folder = try result.get()
                    guard folder.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
                    defer { folder.stopAccessingSecurityScopedResource() }
                    bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                    lastSync = ""
                    message = folder.lastPathComponent
                } catch { message = error.localizedDescription }
            }
        }
    }

    private func sync() {
        syncing = true
        message = ""
        let data = bookmark
        let ids = recorder.recs.map(\.id)
        Task { @MainActor in
            defer { syncing = false; recorder.reload() }
            do {
                let report = try await RecordingExchange.shared.run(data, ids: ids)
                lastSync = Date.now.formatted(date: .abbreviated, time: .shortened) + " · " + report
            } catch { message = "Обмен прерван. Проверьте доступ к папке и повторите. " + error.localizedDescription }
        }
    }
}

private struct HomePanel: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
