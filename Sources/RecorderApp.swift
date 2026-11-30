import SwiftUI
import AVFoundation
import UIKit
import UserNotifications
import LocalAuthentication
import whisper

// MARK: - Приложение

@main
struct RecorderApp: App {
    init() {
        UITableView.appearance().backgroundColor = .clear
        UITableViewCell.appearance().backgroundColor = .clear
    }

    var body: some Scene {
        WindowGroup {
            RootView().preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @Environment(\.scenePhase) private var phase
    @State private var locked = UserDefaults.standard.bool(forKey: "lock")
    @State private var authing = false

    var body: some View {
        ZStack {
            RecorderView()
            if locked { LockView(unlock: unlock) }
        }
        .onAppear { if locked { unlock() } }
        .onChange(of: phase) { p in
            if p == .background && UserDefaults.standard.bool(forKey: "lock") { locked = true }
            if p == .active && locked { unlock() }
        }
    }

    private func unlock() {
        if authing { return }
        authing = true
        Auth.run { ok in
            authing = false
            if ok { locked = false }
        }
    }
}

enum Auth {
    static func run(_ done: @escaping (Bool) -> Void) {
        let ctx = LAContext()
        var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Открыть записи") { ok, _ in
                DispatchQueue.main.async { done(ok) }
            }
        } else {
            done(true)
        }
    }
}

struct LockView: View {
    let unlock: () -> Void

    var body: some View {
        ZStack {
            Background()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.system(size: 44))
                Text("Рекордер заблокирован").font(.headline)
                Button("Разблокировать", action: unlock)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
            }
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

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

// MARK: - Данные записи

struct Seg: Codable {
    var t: Double
    var s: String
}

struct Meta: Codable {
    var title = ""
    var subject = ""
    var favorite = false
    var duration: Double = 0
    var marks: [Double] = []
    var segs: [Seg] = []
    var model = ""
    var proc = 0

    enum CodingKeys: String, CodingKey {
        case title, subject, favorite, duration, marks, segs, model, proc
    }

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        marks = try c.decodeIfPresent([Double].self, forKey: .marks) ?? []
        segs = try c.decodeIfPresent([Seg].self, forKey: .segs) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        proc = try c.decodeIfPresent(Int.self, forKey: .proc) ?? 0
    }
}

struct Rec: Identifiable {
    let id: String            // имя без расширения, например 2026-11-30_14-00-00
    let date: Date?
    var hasAudio: Bool
    var seconds: Int
    var bytes: Int
    var text: String
    var done: Bool            // txt-файл существует
    var meta: Meta

    var title: String {
        if !meta.title.isEmpty { return meta.title }
        if let d = date { return Fmt.title.string(from: d) }
        return id
    }
}

enum Store {
    static var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var metaDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Meta", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func wav(_ id: String) -> URL { docs.appendingPathComponent(id + ".wav") }
    static func txt(_ id: String) -> URL { docs.appendingPathComponent(id + ".txt") }
    static func json(_ id: String) -> URL { metaDir.appendingPathComponent(id + ".json") }

    static func loadMeta(_ id: String) -> Meta {
        guard let d = try? Data(contentsOf: json(id)),
              let m = try? JSONDecoder().decode(Meta.self, from: d) else { return Meta() }
        return m
    }

    static func saveMeta(_ id: String, _ m: Meta) {
        if let d = try? JSONEncoder().encode(m) {
            try? d.write(to: json(id), options: .atomic)
        }
    }
}

// MARK: - Модели Whisper

struct ModelInfo: Identifiable {
    let id: String
    let title: String
    let file: String
    let sizeMB: Int
    let note: String
    let bundled: Bool

    var url: URL {
        URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(file)")!
    }
}

enum Models {
    static let all: [ModelInfo] = [
        ModelInfo(id: "tiny", title: "Tiny", file: "ggml-tiny-q5_1.bin", sizeMB: 31,
                  note: "Самая быстрая, русский заметно хуже", bundled: false),
        ModelInfo(id: "base", title: "Base", file: "ggml-base-q5_1.bin", sizeMB: 57,
                  note: "Баланс скорости и качества (встроена)", bundled: true),
        ModelInfo(id: "small", title: "Small", file: "ggml-small-q5_1.bin", sizeMB: 181,
                  note: "Лучше качество, но медленнее и тяжелее для памяти", bundled: false)
    ]

    static func info(_ id: String) -> ModelInfo {
        all.first(where: { $0.id == id }) ?? all[1]
    }
}

final class ModelStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = ModelStore()

    @Published var installed: Set<String> = []
    @Published var downloadingID: String? = nil
    @Published var progress: Double = 0
    @Published var error: String? = nil

    private var session: URLSession!
    private var task: URLSessionDownloadTask?

    private var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        refresh()
    }

    func path(for id: String) -> String? {
        let m = Models.info(id)
        if m.bundled {
            let name = (m.file as NSString).deletingPathExtension
            return Bundle.main.path(forResource: name, ofType: "bin")
        }
        let p = dir.appendingPathComponent(m.file).path
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    func refresh() {
        installed = Set(Models.all.filter { path(for: $0.id) != nil }.map { $0.id })
    }

    func download(_ m: ModelInfo) {
        guard downloadingID == nil else { return }
        error = nil
        progress = 0
        downloadingID = m.id
        let t = session.downloadTask(with: m.url)
        task = t
        t.resume()
    }

    func cancel() {
        task?.cancel()
    }

    func remove(_ m: ModelInfo) {
        guard !m.bundled else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(m.file))
        if UserDefaults.standard.string(forKey: "modelID") == m.id {
            UserDefaults.standard.set("base", forKey: "modelID")
        }
        refresh()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let id = downloadingID else { return }
        let m = Models.info(id)
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let attrs = try? FileManager.default.attributesOfItem(atPath: location.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        guard code == 200, size > 10_000_000 else {
            error = "Не удалось скачать (код \(code))"
            return
        }
        let dest = dir.appendingPathComponent(m.file)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
        } catch {
            self.error = "Не удалось сохранить файл модели"
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
        if let e = err, (e as NSError).code != NSURLErrorCancelled {
            error = "Ошибка скачивания: \(e.localizedDescription)"
        }
        downloadingID = nil
        progress = 0
        self.task = nil
        refresh()
    }
}

// MARK: - Движок whisper.cpp (только процессор, без Metal)

enum EngineError: Error {
    case noModel
    case loadFailed
}

final class WhisperEngine {
    private var ctx: OpaquePointer?
    private var loadedPath: String?

    func load(path: String) throws {
        if ctx != nil && loadedPath == path { return }
        if let c = ctx {
            whisper_free(c)
            ctx = nil
            loadedPath = nil
        }
        var p = whisper_context_default_params()
        p.use_gpu = false
        guard let c = whisper_init_from_file_with_params(path, p) else {
            throw EngineError.loadFailed
        }
        ctx = c
        loadedPath = path
    }

    func transcribe(samples: [Float], language: String, offset: Double) -> [Seg] {
        guard let ctx = ctx else { return [] }
        var out: [Seg] = []
        language.withCString { lang in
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
                        let t = String(cString: c).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty {
                            let t0 = Double(whisper_full_get_segment_t0(ctx, i)) / 100.0
                            out.append(Seg(t: offset + t0, s: t))
                        }
                    }
                    i += 1
                }
            }
        }
        return out
    }
}

// MARK: - Главный объект: запись, очередь, воспроизведение

final class Recorder: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isRecording = false
    @Published var busyID: String? = nil
    @Published var progress: Double = 0
    @Published var status = "Готов к записи"
    @Published var recs: [Rec] = []
    @Published var level: CGFloat = 0
    @Published var elapsed = 0
    @Published var markCount = 0
    @Published var queueCount = 0
    @Published var playingID: String? = nil
    @Published var playPos: Double = 0
    @Published var speed: Float = 1
    @Published var phrase = ""
    @Published var saved: [String] = []
    @Published var audioBytes: Int64 = 0

    private var rec: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var meterTimer: Timer?
    private var playTimer: Timer?
    private var currentID = ""
    private var sessionIDs: [String] = []
    private var chunkMarks: [Double] = []
    private var baseElapsed = 0.0
    private var queue: [String] = []
    private var phraseShift = 0
    private let engine = WhisperEngine()

    // Настройки (те же ключи, что в экране настроек)
    private var ud: UserDefaults { UserDefaults.standard }
    var language: String { ud.string(forKey: "lang") ?? "ru" }
    var chunkMinutes: Int {
        let v = ud.integer(forKey: "chunk")
        return v == 0 ? 10 : v
    }
    var modelID: String { ud.string(forKey: "modelID") ?? "base" }
    var autoTranscribe: Bool { ud.object(forKey: "auto") as? Bool ?? true }
    var haptics: Bool { ud.object(forKey: "haptics") as? Bool ?? true }
    var tsInTxt: Bool { ud.bool(forKey: "tsInTxt") }

    var busy: Bool { busyID != nil }

    var subjects: [String] {
        Array(Set(recs.map { $0.meta.subject }.filter { !$0.isEmpty })).sorted()
    }

    override init() {
        super.init()
        saved = ud.stringArray(forKey: "savedPhrases") ?? []
        NotificationCenter.default.addObserver(self, selector: #selector(onInterruption(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
        reload()
    }

    private func tap(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        if haptics { UIImpactFeedbackGenerator(style: style).impactOccurred() }
    }

    // MARK: Список

    func reload() {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: Store.docs.path)) ?? []
        var ids = Set<String>()
        for f in all where f.hasSuffix(".wav") || f.hasSuffix(".txt") {
            ids.insert(String(f.dropLast(4)))
        }
        recs = ids.sorted(by: >).map { buildRec($0, all) }
        audioBytes = Int64(recs.reduce(0) { $0 + $1.bytes })
        updatePhrase()
    }

    private func buildRec(_ id: String, _ all: [String]) -> Rec {
        let hasAudio = all.contains(id + ".wav")
        let hasTxt = all.contains(id + ".txt")
        let meta = Store.loadMeta(id)
        var size = 0
        if hasAudio {
            let attrs = try? FileManager.default.attributesOfItem(atPath: Store.wav(id).path)
            size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        }
        var secs = Int(meta.duration)
        if secs == 0 && size > 44 { secs = (size - 44) / 32000 }
        var text = ""
        if !meta.segs.isEmpty {
            text = meta.segs.map { $0.s }.joined(separator: " ")
        } else if hasTxt {
            text = (try? String(contentsOf: Store.txt(id), encoding: .utf8)) ?? ""
        }
        return Rec(id: id, date: Fmt.file.date(from: id), hasAudio: hasAudio, seconds: secs,
                   bytes: size, text: text, done: hasTxt, meta: meta)
    }

    func updateMeta(_ id: String, _ f: (inout Meta) -> Void) {
        var m = Store.loadMeta(id)
        f(&m)
        Store.saveMeta(id, m)
        if let i = recs.firstIndex(where: { $0.id == id }) { recs[i].meta = m }
    }

    // MARK: Фраза дня

    private func isToday(_ d: Date?) -> Bool {
        guard let d = d else { return false }
        return Calendar.current.isDateInToday(d)
    }

    func updatePhrase() {
        var pool: [(String, Int)] = []
        for r in recs where isToday(r.date) {
            let parts = r.text.components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            for p in parts {
                let s = p.trimmingCharacters(in: .whitespacesAndNewlines)
                let words = s.split(separator: " ")
                if s.count >= 25 && s.count <= 140 && words.count >= 4 {
                    let long = words.filter { $0.count >= 6 }.count
                    let uniq = Set(words.map { $0.lowercased() }).count
                    pool.append((s, long + uniq))
                }
            }
        }
        if pool.isEmpty {
            phrase = ""
            return
        }
        let top = pool.sorted { $0.1 > $1.1 }.prefix(8).map { $0.0 }
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
        phrase = top[(day * 7 + phraseShift) % top.count]
    }

    func nextPhrase() {
        phraseShift += 1
        updatePhrase()
    }

    var phraseSaved: Bool { saved.contains(phrase) }

    func toggleSavePhrase() {
        guard !phrase.isEmpty else { return }
        if let i = saved.firstIndex(of: phrase) {
            saved.remove(at: i)
        } else {
            saved.insert(phrase, at: 0)
        }
        ud.set(saved, forKey: "savedPhrases")
    }

    func removeSaved(at offsets: IndexSet) {
        saved.remove(atOffsets: offsets)
        ud.set(saved, forKey: "savedPhrases")
    }

    // MARK: Запись

    func toggle() {
        if isRecording { stopSession() } else { requestStart() }
    }

    private func requestStart() {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            DispatchQueue.main.async {
                if ok { self.beginSession() } else { self.status = "Нет доступа к микрофону" }
            }
        }
    }

    private func beginSession() {
        stopPlay()
        sessionIDs = []
        baseElapsed = 0
        elapsed = 0
        markCount = 0
        level = 0
        if startChunk() {
            isRecording = true
            status = "Идёт запись…"
            tap(.heavy)
            startMeter()
        }
    }

    private func startChunk() -> Bool {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try s.setActive(true)
            let id = Fmt.file.string(from: Date())
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            let r = try AVAudioRecorder(url: Store.wav(id), settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else {
                status = "Не удалось начать запись"
                return false
            }
            rec = r
            currentID = id
            chunkMarks = []
            return true
        } catch {
            status = "Ошибка записи: \(error.localizedDescription)"
            return false
        }
    }

    private func finalizeChunk() {
        guard let r = rec else { return }
        let d = r.currentTime
        r.stop()
        rec = nil
        var m = Store.loadMeta(currentID)
        m.duration = d
        m.marks = chunkMarks
        Store.saveMeta(currentID, m)
        baseElapsed += d
        chunkMarks = []
        sessionIDs.append(currentID)
    }

    private func startMeter() {
        meterTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }

    private func tick() {
        guard let r = rec, r.isRecording else { return }
        r.updateMeters()
        let db = r.averagePower(forChannel: 0)
        level = CGFloat(max(0, min(1, (db + 55) / 55)))
        elapsed = Int(baseElapsed + r.currentTime)
        if r.currentTime >= Double(chunkMinutes * 60) { roll() }
    }

    // Автоматическая нарезка: закрываем файл и сразу открываем новый
    private func roll() {
        finalizeChunk()
        if !startChunk() { stopSession() }
        reload()
    }

    func addMark() {
        guard let r = rec else { return }
        chunkMarks.append(r.currentTime)
        markCount += 1
        tap(.light)
    }

    func stopSession() {
        finalizeChunk()
        meterTimer?.invalidate()
        meterTimer = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        tap(.medium)
        reload()
        if autoTranscribe {
            for id in sessionIDs { enqueueOnly(id) }
        }
        if queue.isEmpty {
            status = "Запись сохранена"
        } else {
            pump()
        }
    }

    @objc private func onInterruption(_ n: Notification) {
        guard let v = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: v) else { return }
        DispatchQueue.main.async {
            if type == .began {
                if self.isRecording && self.rec != nil {
                    self.finalizeChunk()
                    self.reload()
                    self.status = "Запись прервана (звонок или будильник)…"
                }
            } else if self.isRecording && self.rec == nil {
                if self.startChunk() {
                    self.status = "Запись продолжена"
                } else {
                    self.stopSession()
                }
            }
        }
    }

    // MARK: Очередь расшифровки

    private func enqueueOnly(_ id: String) {
        if !queue.contains(id) && busyID != id { queue.append(id) }
        queueCount = queue.count
    }

    func request(_ id: String) {
        enqueueOnly(id)
        pump()
    }

    func requestAllPending() {
        for r in recs where r.hasAudio && !r.done { enqueueOnly(r.id) }
        pump()
    }

    private func pump() {
        guard busyID == nil, !isRecording else { return }
        while !queue.isEmpty {
            let id = queue.removeFirst()
            queueCount = queue.count
            if FileManager.default.fileExists(atPath: Store.wav(id).path) {
                run(id)
                return
            }
        }
        queueCount = 0
    }

    private static func render(_ segs: [Seg], ts: Bool) -> String {
        if ts {
            return segs.map { "[\(Fmt.duration(Int($0.t)))] \($0.s)" }.joined(separator: "\n")
        }
        return segs.map { $0.s }.joined(separator: " ")
    }

    private func run(_ id: String) {
        busyID = id
        progress = 0
        status = "Загрузка модели…"
        UIApplication.shared.isIdleTimerDisabled = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        let mid = ModelStore.shared.path(for: modelID) != nil ? modelID : "base"
        let path = ModelStore.shared.path(for: mid)
        let lang = language
        let ts = tsInTxt
        let wav = Store.wav(id)
        let txt = Store.txt(id)

        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            var segs: [Seg] = []
            var failed: String? = nil
            do {
                guard let p = path else { throw EngineError.noModel }
                try self.engine.load(path: p)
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
                        let startFrame = file.framePosition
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
                        let part = self.engine.transcribe(samples: samples, language: lang,
                                                          offset: Double(startFrame) / 16000.0)
                        segs.append(contentsOf: part)

                        try? Recorder.render(segs, ts: ts).write(to: txt, atomically: true, encoding: .utf8)
                        var m = Store.loadMeta(id)
                        m.segs = segs
                        m.model = mid
                        Store.saveMeta(id, m)

                        let frac = Double(file.framePosition) / Double(max(1, file.length))
                        let snapMeta = m
                        let plain = segs.map { $0.s }.joined(separator: " ")
                        DispatchQueue.main.async {
                            self.progress = frac
                            self.status = "Расшифровка: \(Int(frac * 100))%"
                            if let i = self.recs.firstIndex(where: { $0.id == id }) {
                                self.recs[i].meta = snapMeta
                                self.recs[i].text = plain
                                self.recs[i].done = true
                            }
                        }
                    }
                }
            } catch {
                failed = error.localizedDescription
            }

            let sec = Int(Date().timeIntervalSince(started))
            if failed == nil {
                var m = Store.loadMeta(id)
                m.proc = sec
                Store.saveMeta(id, m)
            }
            DispatchQueue.main.async {
                if let f = failed {
                    self.status = "Ошибка: \(f)"
                } else {
                    self.status = "Готово за \(sec) с"
                    self.notifyDone(id)
                }
                self.busyID = nil
                self.progress = 0
                UIApplication.shared.isIdleTimerDisabled = false
                self.reload()
                self.pump()
            }
        }
    }

    private func notifyDone(_ id: String) {
        let c = UNMutableNotificationContent()
        c.title = "Расшифровка готова"
        if let d = Fmt.file.date(from: id) {
            c.body = "Запись от \(Fmt.title.string(from: d))"
        }
        c.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: c,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: Воспроизведение

    func togglePlay(_ id: String) {
        if playingID == id {
            stopPlay()
        } else {
            startPlay(id, at: 0)
        }
    }

    private func startPlay(_ id: String, at t: Double) {
        guard !isRecording else { return }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback)
            try s.setActive(true)
            let p = try AVAudioPlayer(contentsOf: Store.wav(id))
            p.delegate = self
            p.enableRate = true
            p.rate = speed
            p.currentTime = max(0, t)
            p.play()
            player = p
            playingID = id
            playPos = p.currentTime
            startPlayTimer()
        } catch {
            status = "Не удалось воспроизвести (аудио удалено?)"
        }
    }

    func playAt(_ id: String, _ t: Double) {
        if playingID == id, let p = player {
            p.currentTime = max(0, min(t, p.duration - 0.1))
            if !p.isPlaying { p.play() }
            playPos = p.currentTime
        } else {
            startPlay(id, at: t)
        }
    }

    func seek(to t: Double) {
        guard let p = player else { return }
        p.currentTime = max(0, min(t, p.duration - 0.1))
        playPos = p.currentTime
    }

    func skip(_ d: Double) {
        guard let p = player else { return }
        seek(to: p.currentTime + d)
    }

    func setSpeed(_ s: Float) {
        speed = s
        player?.rate = s
    }

    func stopPlay() {
        player?.stop()
        player = nil
        playingID = nil
        playPos = 0
        playTimer?.invalidate()
        playTimer = nil
    }

    private func startPlayTimer() {
        playTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, let p = self.player else { return }
            self.playPos = p.currentTime
        }
        RunLoop.main.add(t, forMode: .common)
        playTimer = t
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.stopPlay() }
    }

    // MARK: Удаление и экспорт

    func delete(_ id: String) {
        guard busyID != id else { return }
        if playingID == id { stopPlay() }
        queue.removeAll { $0 == id }
        queueCount = queue.count
        try? FileManager.default.removeItem(at: Store.wav(id))
        try? FileManager.default.removeItem(at: Store.txt(id))
        try? FileManager.default.removeItem(at: Store.json(id))
        status = "Запись удалена"
        reload()
    }

    func deleteAudio(_ id: String) {
        guard busyID != id else { return }
        if playingID == id { stopPlay() }
        try? FileManager.default.removeItem(at: Store.wav(id))
        status = "Аудио удалено, текст сохранён"
        reload()
    }

    func freeSpace() -> Int {
        var n = 0
        for r in recs where r.hasAudio && r.done && busyID != r.id {
            if playingID == r.id { stopPlay() }
            try? FileManager.default.removeItem(at: Store.wav(r.id))
            n += 1
        }
        reload()
        return n
    }

    func exportAll() -> URL? {
        var out = ""
        for r in recs.reversed() where !r.text.isEmpty {
            var head = "== \(r.title)"
            if let d = r.date, !r.meta.title.isEmpty { head += " (\(Fmt.title.string(from: d)))" }
            if !r.meta.subject.isEmpty { head += " · \(r.meta.subject)" }
            head += " ==\n"
            out += head + r.text + "\n\n"
        }
        if out.isEmpty { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Рекордер-все-записи.txt")
        do {
            try out.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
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
                if item.meta.favorite {
                    Image(systemName: "star.fill").foregroundColor(.yellow).font(.footnote)
                }
                Text(item.title).font(.headline).lineLimit(1)
                Spacer()
                if !item.hasAudio {
                    Image(systemName: "speaker.slash").font(.footnote).foregroundColor(.secondary)
                }
                Text(Fmt.duration(item.seconds))
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            if !item.meta.subject.isEmpty {
                Text(item.meta.subject)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.accent.opacity(0.3)))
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
    @AppStorage("auto") private var auto = true
    @State private var query = ""
    @State private var toDelete: Rec? = nil
    @State private var showSettings = false
    @State private var onlyFav = false
    @State private var subjectFilter = ""

    private var filtered: [Rec] {
        r.recs.filter { rec in
            if onlyFav && !rec.meta.favorite { return false }
            if !subjectFilter.isEmpty && rec.meta.subject != subjectFilter { return false }
            if query.isEmpty { return true }
            return rec.text.localizedCaseInsensitiveContains(query)
                || rec.title.localizedCaseInsensitiveContains(query)
                || rec.meta.subject.localizedCaseInsensitiveContains(query)
        }
    }

    private var todayRecs: [Rec] {
        r.recs.filter { rec in
            guard let d = rec.date else { return false }
            return Calendar.current.isDateInToday(d)
        }
    }

    private var pending: Int {
        r.recs.filter { $0.hasAudio && !$0.done }.count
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
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                r.updateMeta(item.id) { $0.favorite.toggle() }
                            } label: {
                                Label("Избранное", systemImage: "star")
                            }
                            .tint(.yellow)
                        }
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
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    filterMenu
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showSettings) {
            SettingsView(r: r)
        }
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

    private var filterMenu: some View {
        Menu {
            Button {
                onlyFav.toggle()
            } label: {
                Label("Только избранное", systemImage: onlyFav ? "checkmark" : "star")
            }
            Divider()
            Button("Все предметы") { subjectFilter = "" }
            ForEach(r.subjects, id: \.self) { s in
                Button(s) { subjectFilter = s }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            if !r.phrase.isEmpty { phraseCard }

            if !todayRecs.isEmpty && !r.isRecording {
                let mins = todayRecs.reduce(0) { $0 + $1.seconds } / 60
                Text("Сегодня: \(todayRecs.count) зап. · \(mins) мин")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            RecordButton(isRecording: r.isRecording, level: r.level, disabled: r.busy) {
                r.toggle()
            }

            recordInfo

            Toggle("Расшифровывать сразу после записи", isOn: $auto)
                .font(.footnote)
                .tint(Theme.accent)

            if pending > 0 && !r.busy && !r.isRecording {
                ActionButton(icon: "waveform", title: "Расшифровать все (\(pending))") {
                    r.requestAllPending()
                }
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var recordInfo: some View {
        if r.isRecording {
            VStack(spacing: 8) {
                Text(Fmt.duration(r.elapsed))
                    .font(Font.system(size: 34, weight: .light, design: .rounded).monospacedDigit())
                ActionButton(icon: "flag.fill",
                             title: r.markCount == 0 ? "Метка" : "Метка (\(r.markCount))") {
                    r.addMark()
                }
                .frame(width: 180)
            }
        } else {
            VStack(spacing: 4) {
                Text(r.status)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                if r.queueCount > 0 {
                    Text("В очереди: \(r.queueCount)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private var phraseCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("ФРАЗА ДНЯ", systemImage: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundColor(Theme.accent)
                Spacer()
                Button {
                    r.toggleSavePhrase()
                } label: {
                    Image(systemName: r.phraseSaved ? "star.fill" : "star")
                        .foregroundColor(r.phraseSaved ? .yellow : .secondary)
                }
                .buttonStyle(.plain)
                Button("ещё") { r.nextPhrase() }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .padding(.leading, 8)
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
    @State private var confirmAudio = false
    @State private var showRename = false
    @Environment(\.presentationMode) private var presentation

    private var item: Rec? { r.recs.first(where: { $0.id == id }) }

    var body: some View {
        ZStack {
            Background()
            if let item = item {
                VStack(spacing: 12) {
                    controls(item)
                    transcript(item)
                }
                .padding()
            }
        }
        .navigationTitle(item?.title ?? "Запись")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    r.updateMeta(id) { $0.favorite.toggle() }
                } label: {
                    Image(systemName: (item?.meta.favorite ?? false) ? "star.fill" : "star")
                }
                Menu {
                    Button {
                        showRename = true
                    } label: {
                        Label("Название и предмет", systemImage: "pencil")
                    }
                    Button {
                        confirmAudio = true
                    } label: {
                        Label("Удалить аудио, оставить текст", systemImage: "speaker.slash")
                    }
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("Удалить запись", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: [Store.txt(id)])
        }
        .sheet(isPresented: $showRename) {
            RenameSheet(title: item?.meta.title ?? "", subject: item?.meta.subject ?? "",
                        subjects: r.subjects) { t, s in
                r.updateMeta(id) {
                    $0.title = t
                    $0.subject = s
                }
            }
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
        .alert("Удалить только аудио?", isPresented: $confirmAudio) {
            Button("Удалить аудио", role: .destructive) { r.deleteAudio(id) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Текст останется, но послушать запись будет нельзя.")
        }
    }

    @ViewBuilder private func controls(_ item: Rec) -> some View {
        let playing = r.playingID == id
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ActionButton(icon: playing ? "stop.fill" : "play.fill",
                             title: playing ? "Стоп" : "Слушать",
                             disabled: !item.hasAudio) {
                    r.togglePlay(id)
                }
                ActionButton(icon: "waveform",
                             title: item.done ? "Заново" : "Расшифровать",
                             disabled: !item.hasAudio || r.busyID == id) {
                    r.request(id)
                }
            }

            if playing {
                VStack(spacing: 8) {
                    Slider(value: Binding(get: { r.playPos }, set: { r.seek(to: $0) }),
                           in: 0...Double(max(1, item.seconds)))
                        .accentColor(Theme.accent)
                    HStack {
                        Text(Fmt.duration(Int(r.playPos)))
                        Spacer()
                        Text(Fmt.duration(item.seconds))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        ActionButton(icon: "gobackward.10", title: "10 с") { r.skip(-10) }
                        ActionButton(icon: "goforward.10", title: "10 с") { r.skip(10) }
                        speedButton(1)
                        speedButton(1.5)
                        speedButton(2)
                    }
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

            if !item.meta.marks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(item.meta.marks.enumerated()), id: \.offset) { pair in
                            Button {
                                r.playAt(id, pair.element)
                            } label: {
                                Label(Fmt.duration(Int(pair.element)), systemImage: "flag.fill")
                                    .font(.footnote.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Color.orange.opacity(0.3)))
                            }
                            .buttonStyle(.plain)
                            .disabled(!item.hasAudio)
                        }
                    }
                }
            }

            if r.busyID == id {
                ProgressView(value: r.progress).tint(Theme.accent)
                Text(r.status).font(.footnote).foregroundColor(.secondary)
            }
        }
    }

    private func speedButton(_ s: Float) -> some View {
        Button {
            r.setSpeed(s)
        } label: {
            Text(s == 1 ? "1×" : (s == 1.5 ? "1.5×" : "2×"))
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Capsule().fill(Theme.accent.opacity(r.speed == s ? 0.6 : 0.2)))
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func transcript(_ item: Rec) -> some View {
        ScrollView {
            if item.meta.segs.isEmpty {
                Text(item.text.isEmpty ? "Текста пока нет. Нажми «Расшифровать»." : item.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            } else {
                let cur = r.playingID == id
                    ? (item.meta.segs.lastIndex(where: { $0.t <= r.playPos }) ?? -1)
                    : -1
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(item.meta.segs.enumerated()), id: \.offset) { pair in
                        Button {
                            r.playAt(id, pair.element.t)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text(Fmt.duration(Int(pair.element.t)))
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(Theme.accent)
                                    .frame(width: 46, alignment: .leading)
                                Text(pair.element.s)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .fill(pair.offset == cur ? Theme.accent.opacity(0.25) : Color.clear))
                        }
                        .buttonStyle(.plain)
                        .disabled(!item.hasAudio)
                    }
                    if !item.meta.model.isEmpty {
                        Text("Модель \(item.meta.model) · обработано за \(item.meta.proc) с")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(8)
                    }
                }
                .padding(6)
            }
        }
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
    }
}

struct RenameSheet: View {
    @Environment(\.presentationMode) private var presentation
    @State private var title: String
    @State private var subject: String
    let subjects: [String]
    let onSave: (String, String) -> Void

    init(title: String, subject: String, subjects: [String], onSave: @escaping (String, String) -> Void) {
        _title = State(initialValue: title)
        _subject = State(initialValue: subject)
        self.subjects = subjects
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Название")) {
                    TextField("Например: Лекция по физике", text: $title)
                }
                Section(header: Text("Предмет")) {
                    TextField("Например: Физика", text: $subject)
                    if !subjects.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(subjects, id: \.self) { s in
                                    Button(s) { subject = s }
                                        .buttonStyle(.borderless)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(Theme.accent.opacity(0.3)))
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Запись")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { presentation.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Сохранить") {
                        onSave(title.trimmingCharacters(in: .whitespaces),
                               subject.trimmingCharacters(in: .whitespaces))
                        presentation.wrappedValue.dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Настройки

struct SettingsView: View {
    @ObservedObject var r: Recorder
    @ObservedObject private var store = ModelStore.shared
    @Environment(\.presentationMode) private var presentation

    @AppStorage("modelID") private var modelID = "base"
    @AppStorage("lang") private var lang = "ru"
    @AppStorage("auto") private var auto = true
    @AppStorage("tsInTxt") private var tsInTxt = false
    @AppStorage("chunk") private var chunk = 10
    @AppStorage("haptics") private var haptics = true
    @AppStorage("lock") private var lock = false

    @State private var confirmFree = false
    @State private var exportURL: URL? = nil
    @State private var showExport = false

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        return "Бета \(v)"
    }

    var body: some View {
        NavigationView {
            Form {
                modelSection
                transcribeSection
                recordSection

                Section(header: Text("Приватность")) {
                    Toggle("Защита паролем или Touch ID", isOn: $lock)
                }

                Section(header: Text("Хранилище")) {
                    HStack {
                        Text("Аудио занимает")
                        Spacer()
                        Text(Fmt.bytes(r.audioBytes)).foregroundColor(.secondary)
                    }
                    Button("Удалить аудио у расшифрованных записей") { confirmFree = true }
                    Button("Экспортировать все тексты одним файлом") {
                        if let u = r.exportAll() {
                            exportURL = u
                            showExport = true
                        }
                    }
                }

                Section(header: Text("Фразы дня")) {
                    NavigationLink("Сохранённые фразы (\(r.saved.count))") {
                        SavedPhrasesView(r: r)
                    }
                }

                Section {
                    HStack {
                        Text("Версия")
                        Spacer()
                        Text(version).foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Готово") { presentation.wrappedValue.dismiss() }
                }
            }
            .sheet(isPresented: $showExport) {
                if let u = exportURL { ShareSheet(items: [u]) }
            }
            .alert("Удалить аудио?", isPresented: $confirmFree) {
                Button("Удалить", role: .destructive) { _ = r.freeSpace() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("У всех расшифрованных записей останется только текст.")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var modelSection: some View {
        Section(header: Text("Модель расшифровки"),
                footer: modelFooter) {
            ForEach(Models.all) { m in
                modelRow(m)
            }
        }
    }

    private var modelFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let e = store.error {
                Text(e).foregroundColor(.red)
            }
            Text("Нажми на скачанную модель, чтобы выбрать её. Во время скачивания держи приложение открытым. На iPhone 7 (2 ГБ памяти) модель Small может вылетать.")
        }
    }

    private func modelRow(_ m: ModelInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: modelID == m.id ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(m.title) · \(m.sizeMB) МБ").font(.headline)
                    Text(m.note).font(.footnote).foregroundColor(.secondary)
                }
                Spacer()
                modelAction(m)
            }
            if store.downloadingID == m.id {
                ProgressView(value: store.progress).tint(Theme.accent)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if store.installed.contains(m.id) { modelID = m.id }
        }
    }

    @ViewBuilder private func modelAction(_ m: ModelInfo) -> some View {
        if store.downloadingID == m.id {
            Button("Отмена") { store.cancel() }
                .buttonStyle(.borderless)
        } else if store.installed.contains(m.id) {
            if m.bundled {
                Text("встроена").font(.caption).foregroundColor(.secondary)
            } else {
                Button {
                    store.remove(m)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
        } else {
            Button("Скачать") { store.download(m) }
                .buttonStyle(.borderless)
                .disabled(store.downloadingID != nil)
        }
    }

    private var transcribeSection: some View {
        Section(header: Text("Расшифровка")) {
            Picker("Язык", selection: $lang) {
                Text("Русский").tag("ru")
                Text("English").tag("en")
                Text("Авто").tag("auto")
            }
            .pickerStyle(.segmented)
            Toggle("Расшифровывать сразу после записи", isOn: $auto)
            Toggle("Метки времени в .txt файле", isOn: $tsInTxt)
        }
    }

    private var recordSection: some View {
        Section(header: Text("Запись"),
                footer: Text("Длинная запись автоматически режется на части: если приложение закроется, потеряется не больше последней части.")) {
            Picker("Длина части", selection: $chunk) {
                ForEach([5, 10, 15, 30], id: \.self) { m in
                    Text("\(m) мин").tag(m)
                }
            }
            Toggle("Вибрация", isOn: $haptics)
        }
    }
}

struct SavedPhrasesView: View {
    @ObservedObject var r: Recorder

    var body: some View {
        List {
            if r.saved.isEmpty {
                Text("Пока пусто. Нажми ★ на карточке «Фраза дня».")
                    .foregroundColor(.secondary)
            }
            ForEach(r.saved, id: \.self) { p in
                Text("«\(p)»").font(.system(.body, design: .serif))
            }
            .onDelete { r.removeSaved(at: $0) }
        }
        .navigationTitle("Сохранённые фразы")
    }
}
