import SwiftUI
import AVFoundation
import UIKit
import UserNotifications
import whisper

@main
struct RecorderApp: App {
    init() {
        UITableView.appearance().backgroundColor = .clear
        UITableViewCell.appearance().backgroundColor = .clear
    }

    var body: some Scene {
        WindowGroup {
            RecorderView().preferredColorScheme(.dark)
        }
    }
}

// MARK: - Тема и форматы

enum Theme {
    static let bgTop = Color(red: 0.06, green: 0.07, blue: 0.16)
    static let bgBottom = Color(red: 0.16, green: 0.08, blue: 0.28)
    static let accent = Color(red: 0.62, green: 0.42, blue: 1.0)
    static let card = Color.white.opacity(0.07)
}

struct Background: View {
    var body: some View {
        LinearGradient(colors: [Theme.bgTop, Theme.bgBottom], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

enum Fmt {
    static let file: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f
    }()

    static let title: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM, HH:mm"
        return f
    }()

    static func duration(_ s: Int) -> String {
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Движок whisper.cpp (только процессор, без Metal)

enum EngineError: Error {
    case noModel
    case loadFailed
}

final class WhisperEngine {
    private var ctx: OpaquePointer?

    func load() throws {
        if ctx != nil { return }
        guard let path = Bundle.main.path(forResource: "ggml-base-q5_1", ofType: "bin") else {
            throw EngineError.noModel
        }
        var p = whisper_context_default_params()
        p.use_gpu = false
        guard let c = whisper_init_from_file_with_params(path, p) else {
            throw EngineError.loadFailed
        }
        ctx = c
    }

    func transcribe(samples: [Float]) -> String {
        guard let ctx = ctx else { return "" }
        var text = ""
        "ru".withCString { lang in
            var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            params.print_realtime = false
            params.print_progress = false
            params.print_timestamps = false
            params.print_special = false
            params.translate = false
            params.language = lang
            params.n_threads = 2
            params.no_context = true
            let rc = samples.withUnsafeBufferPointer { buf in
                whisper_full(ctx, params, buf.baseAddress, Int32(buf.count))
            }
            if rc == 0 {
                let n = whisper_full_n_segments(ctx)
                var i: Int32 = 0
                while i < n {
                    if let c = whisper_full_get_segment_text(ctx, i) {
                        text += String(cString: c)
                    }
                    i += 1
                }
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Модель записи

struct Rec: Identifiable {
    let id: String            // имя wav-файла
    let date: Date?
    let seconds: Int
    var text: String
    var done: Bool            // txt-файл существует

    var title: String {
        if let d = date { return Fmt.title.string(from: d) }
        return id
    }
}

// MARK: - Рекордер

final class Recorder: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isRecording = false
    @Published var busyID: String? = nil
    @Published var progress: Double = 0
    @Published var status = "Готов к записи"
    @Published var recs: [Rec] = []
    @Published var level: CGFloat = 0
    @Published var elapsed: Int = 0
    @Published var playingID: String? = nil
    @Published var phrase = ""

    private var rec: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var meterTimer: Timer?
    private var currentName = ""
    private var phraseShift = 0
    private let engine = WhisperEngine()

    var busy: Bool { busyID != nil }

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func url(_ name: String) -> URL { docs.appendingPathComponent(name) }

    func txtName(_ name: String) -> String {
        name.replacingOccurrences(of: ".wav", with: ".txt")
    }

    override init() {
        super.init()
        reload()
    }

    // Список записей

    func reload() {
        let fm = FileManager.default
        let all = (try? fm.contentsOfDirectory(atPath: docs.path)) ?? []
        let wavs = all.filter { $0.hasSuffix(".wav") }.sorted(by: >)
        recs = wavs.map { name in
            let attrs = try? fm.attributesOfItem(atPath: url(name).path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let tname = txtName(name)
            let hasTxt = all.contains(tname)
            let text = hasTxt ? ((try? String(contentsOf: url(tname), encoding: .utf8)) ?? "") : ""
            let date = Fmt.file.date(from: String(name.dropLast(4)))
            return Rec(id: name, date: date, seconds: max(0, (size - 44) / 32000), text: text, done: hasTxt)
        }
        updatePhrase()
    }

    // Фраза дня

    private func isToday(_ d: Date?) -> Bool {
        guard let d = d else { return false }
        return Calendar.current.isDateInToday(d)
    }

    func updatePhrase() {
        var pool: [String] = []
        for r in recs where isToday(r.date) {
            let parts = r.text.components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            for p in parts {
                let s = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.count >= 25 && s.count <= 140 && s.split(separator: " ").count >= 4 {
                    pool.append(s)
                }
            }
        }
        if pool.isEmpty {
            phrase = ""
            return
        }
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
        phrase = pool[(day * 7 + phraseShift) % pool.count]
    }

    func nextPhrase() {
        phraseShift += 1
        updatePhrase()
    }

    // Запись

    func toggle(auto: Bool) {
        if isRecording { stopRecording(auto: auto) } else { startRecording() }
    }

    private func startRecording() {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            DispatchQueue.main.async {
                if ok { self.beginRecording() } else { self.status = "Нет доступа к микрофону" }
            }
        }
    }

    private func beginRecording() {
        player?.stop()
        playingID = nil
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try s.setActive(true)
            let name = Fmt.file.string(from: Date()) + ".wav"
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            let r = try AVAudioRecorder(url: url(name), settings: settings)
            r.isMeteringEnabled = true
            r.record()
            rec = r
            currentName = name
            elapsed = 0
            level = 0
            isRecording = true
            status = "Идёт запись…"
            startMeter()
        } catch {
            status = "Ошибка записи: \(error.localizedDescription)"
        }
    }

    private func startMeter() {
        meterTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, let r = self.rec, r.isRecording else { return }
            r.updateMeters()
            let db = r.averagePower(forChannel: 0)
            self.level = CGFloat(max(0, min(1, (db + 55) / 55)))
            self.elapsed = Int(r.currentTime)
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }

    private func stopRecording(auto: Bool) {
        rec?.stop()
        meterTimer?.invalidate()
        meterTimer = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false)
        reload()
        if auto {
            transcribe(currentName)
        } else {
            status = "Запись сохранена"
        }
    }

    // Прослушивание

    func togglePlay(_ name: String) {
        if playingID == name {
            player?.stop()
            playingID = nil
            return
        }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback)
            try s.setActive(true)
            let p = try AVAudioPlayer(contentsOf: url(name))
            p.delegate = self
            p.play()
            player = p
            playingID = name
        } catch {
            status = "Не удалось воспроизвести"
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.playingID = nil }
    }

    // Удаление

    func delete(_ name: String) {
        if busyID == name { return }
        if playingID == name {
            player?.stop()
            playingID = nil
        }
        try? FileManager.default.removeItem(at: url(name))
        try? FileManager.default.removeItem(at: url(txtName(name)))
        status = "Запись удалена"
        reload()
    }

    // Расшифровка

    func transcribe(_ name: String) {
        if busy || isRecording { return }
        busyID = name
        progress = 0
        status = "Загрузка модели…"
        UIApplication.shared.isIdleTimerDisabled = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        let wav = url(name)
        let txt = url(txtName(name))

        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            var all = ""
            var failed: String? = nil
            do {
                try self.engine.load()
                let file = try AVAudioFile(forReading: wav)
                let fmt = file.processingFormat
                guard fmt.sampleRate == 16000 else {
                    throw NSError(domain: "rec", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Нужен звук 16 кГц"])
                }
                let chunkFrames = AVAudioFrameCount(16000 * 120)   // куски по 2 минуты
                var finished = false

                while !finished && file.framePosition < file.length {
                    try autoreleasepool {
                        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunkFrames) else {
                            finished = true
                            return
                        }
                        try file.read(into: buf)
                        if buf.frameLength == 0 {
                            finished = true
                            return
                        }
                        let samples = Array(UnsafeBufferPointer(start: buf.floatChannelData![0],
                                                                count: Int(buf.frameLength)))
                        let part = self.engine.transcribe(samples: samples)
                        if !part.isEmpty {
                            all += (all.isEmpty ? "" : "\n") + part
                        }
                        try? all.write(to: txt, atomically: true, encoding: .utf8)
                        let frac = Double(file.framePosition) / Double(max(1, file.length))
                        let snapshot = all
                        DispatchQueue.main.async {
                            self.progress = frac
                            self.status = "Расшифровка: \(Int(frac * 100))%"
                            if let i = self.recs.firstIndex(where: { $0.id == name }) {
                                self.recs[i].text = snapshot
                                self.recs[i].done = true
                            }
                        }
                    }
                }
            } catch {
                failed = error.localizedDescription
            }

            let sec = Int(Date().timeIntervalSince(started))
            DispatchQueue.main.async {
                if let f = failed {
                    self.status = "Ошибка: \(f)"
                } else {
                    self.status = "Готово за \(sec) с"
                    self.notifyDone(name)
                }
                self.busyID = nil
                self.progress = 0
                UIApplication.shared.isIdleTimerDisabled = false
                self.reload()
            }
        }
    }

    private func notifyDone(_ name: String) {
        let c = UNMutableNotificationContent()
        c.title = "Расшифровка готова"
        if let d = Fmt.file.date(from: String(name.dropLast(4))) {
            c.body = "Запись от \(Fmt.title.string(from: d))"
        }
        c.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: c,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        UNUserNotificationCenter.current().add(req)
    }
}

// MARK: - Мелкие элементы интерфейса

struct RecordButton: View {
    let isRecording: Bool
    let level: CGFloat
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill((isRecording ? Color.red : Theme.accent).opacity(0.22))
                    .frame(width: 156, height: 156)
                    .scaleEffect(isRecording ? 1 + level * 0.35 : 1)
                    .animation(.easeOut(duration: 0.12), value: level)
                Circle()
                    .fill(LinearGradient(colors: isRecording ? [Color.red, Color.orange] : [Theme.accent, Color.blue],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 112, height: 112)
                    .shadow(color: (isRecording ? Color.red : Theme.accent).opacity(0.6), radius: 18)
                Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundColor(.white)
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

struct ActionButton: View {
    let icon: String
    let title: String
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Capsule().fill(Theme.accent.opacity(disabled ? 0.12 : 0.35)))
            .foregroundColor(.white.opacity(disabled ? 0.4 : 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct RecRow: View {
    let item: Rec
    let busy: Bool
    let progress: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.title).font(.headline)
                Spacer()
                Text(Fmt.duration(item.seconds))
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            if busy {
                ProgressView(value: progress).tint(Theme.accent)
            }
            if !item.text.isEmpty {
                Text(item.text)
                    .font(.footnote)
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(2)
            } else {
                Text(busy ? "Расшифровка…" : "Ещё не расшифровано")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Главный экран

struct RecorderView: View {
    @StateObject private var r = Recorder()
    @AppStorage("autoTranscribe") private var auto = true
    @State private var query = ""
    @State private var toDelete: Rec? = nil

    private var filtered: [Rec] {
        if query.isEmpty { return r.recs }
        return r.recs.filter {
            $0.text.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationView {
            ZStack {
                Background()
                List {
                    header
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    Text("Записи · \(filtered.count)")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    if filtered.isEmpty {
                        Text(query.isEmpty ? "Пока нет записей" : "Ничего не найдено")
                            .foregroundColor(.secondary)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    ForEach(filtered) { item in
                        NavigationLink(destination: DetailView(r: r, id: item.id)) {
                            RecRow(item: item, busy: r.busyID == item.id, progress: r.progress)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                toDelete = item
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .searchable(text: $query, prompt: "Поиск по тексту")
            }
            .navigationTitle("Рекордер")
        }
        .navigationViewStyle(.stack)
        .alert("Удалить запись?", isPresented: Binding(
            get: { toDelete != nil },
            set: { if !$0 { toDelete = nil } }
        )) {
            Button("Удалить", role: .destructive) {
                if let t = toDelete { r.delete(t.id) }
                toDelete = nil
            }
            Button("Отмена", role: .cancel) { toDelete = nil }
        } message: {
            Text("Аудио и текст будут удалены насовсем.")
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            if !r.phrase.isEmpty { phraseCard }

            RecordButton(isRecording: r.isRecording, level: r.level, disabled: r.busy) {
                r.toggle(auto: auto)
            }

            if r.isRecording {
                Text(Fmt.duration(r.elapsed))
                    .font(Font.system(size: 34, weight: .light, design: .rounded).monospacedDigit())
            } else {
                Text(r.status)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            Toggle("Расшифровывать сразу после записи", isOn: $auto)
                .font(.footnote)
                .tint(Theme.accent)
        }
        .padding(.vertical, 6)
    }

    private var phraseCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("ФРАЗА ДНЯ", systemImage: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundColor(Theme.accent)
                Spacer()
                Button("ещё") { r.nextPhrase() }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
            }
            Text("«\(r.phrase)»")
                .font(.system(.body, design: .serif))
                .italic()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
    }
}

// MARK: - Экран записи

struct DetailView: View {
    @ObservedObject var r: Recorder
    let id: String
    @State private var showShare = false
    @State private var confirmDelete = false
    @Environment(\.presentationMode) private var presentation

    private var item: Rec? { r.recs.first(where: { $0.id == id }) }

    var body: some View {
        ZStack {
            Background()
            if let item = item {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        ActionButton(icon: r.playingID == id ? "stop.fill" : "play.fill",
                                     title: r.playingID == id ? "Стоп" : "Слушать") {
                            r.togglePlay(id)
                        }
                        ActionButton(icon: "waveform",
                                     title: item.done ? "Заново" : "Расшифровать",
                                     disabled: r.busy || r.isRecording) {
                            r.transcribe(id)
                        }
                    }
                    HStack(spacing: 10) {
                        ActionButton(icon: "doc.on.doc", title: "Копировать", disabled: item.text.isEmpty) {
                            UIPasteboard.general.string = item.text
                        }
                        ActionButton(icon: "square.and.arrow.up", title: "Поделиться", disabled: !item.done) {
                            showShare = true
                        }
                    }

                    if r.busyID == id {
                        ProgressView(value: r.progress).tint(Theme.accent)
                        Text(r.status).font(.footnote).foregroundColor(.secondary)
                    }

                    ScrollView {
                        Text(item.text.isEmpty ? "Текста пока нет. Нажми «Расшифровать»." : item.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
                }
                .padding()
            }
        }
        .navigationTitle(item?.title ?? "Запись")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(r.busyID == id)
            }
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: [r.url(r.txtName(id))])
        }
        .alert("Удалить запись?", isPresented: $confirmDelete) {
            Button("Удалить", role: .destructive) {
                r.delete(id)
                presentation.wrappedValue.dismiss()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Аудио и текст будут удалены насовсем.")
        }
    }
}
