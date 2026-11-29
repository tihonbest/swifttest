import SwiftUI
import AVFoundation
import UIKit
import whisper

@main
struct RecorderApp: App {
    var body: some Scene {
        WindowGroup { RecorderView() }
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

// MARK: - Запись и расшифровка

struct Rec: Identifiable {
    let id: String          // имя wav-файла
    var hasText: Bool
}

final class Recorder: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var busy = false
    @Published var status = "Готов к записи"
    @Published var text = ""
    @Published var recs: [Rec] = []

    private var rec: AVAudioRecorder?
    private let engine = WhisperEngine()

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    override init() {
        super.init()
        reload()
    }

    func reload() {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? []
        let wavs = all.filter { $0.hasSuffix(".wav") }.sorted(by: >)
        recs = wavs.map { name in
            let txt = name.replacingOccurrences(of: ".wav", with: ".txt")
            return Rec(id: name, hasText: all.contains(txt))
        }
    }

    // Запись

    func toggle() { isRecording ? stopRecording() : startRecording() }

    private func startRecording() {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            DispatchQueue.main.async {
                if ok { self.beginRecording() } else { self.status = "Нет доступа к микрофону" }
            }
        }
    }

    private func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: Date())
    }

    private func beginRecording() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try s.setActive(true)
            let url = docs.appendingPathComponent(stamp() + ".wav")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            rec = try AVAudioRecorder(url: url, settings: settings)
            rec?.record()
            isRecording = true
            text = ""
            status = "Идёт запись…"
        } catch {
            status = "Ошибка записи: \(error.localizedDescription)"
        }
    }

    private func stopRecording() {
        rec?.stop()
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)
        status = "Запись сохранена. Нажми «Расшифровать»"
        reload()
    }

    // Показ готового текста

    func show(_ name: String) {
        let url = docs.appendingPathComponent(name.replacingOccurrences(of: ".wav", with: ".txt"))
        text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        status = name
    }

    // Расшифровка

    func transcribe(_ name: String) {
        if busy || isRecording { return }
        busy = true
        text = ""
        status = "Загрузка модели…"
        UIApplication.shared.isIdleTimerDisabled = true

        let wav = docs.appendingPathComponent(name)
        let txt = docs.appendingPathComponent(name.replacingOccurrences(of: ".wav", with: ".txt"))

        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            var all = ""
            do {
                try self.engine.load()
                let file = try AVAudioFile(forReading: wav)
                let fmt = file.processingFormat
                guard fmt.sampleRate == 16000 else {
                    throw NSError(domain: "rec", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Нужен звук 16 кГц"])
                }
                let total = Double(file.length) / 16000.0
                let chunkFrames = AVAudioFrameCount(16000 * 120)   // куски по 2 минуты

                while file.framePosition < file.length {
                    try autoreleasepool {
                        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunkFrames) else { return }
                        try file.read(into: buf)
                        if buf.frameLength == 0 { return }
                        let samples = Array(UnsafeBufferPointer(start: buf.floatChannelData![0],
                                                                count: Int(buf.frameLength)))
                        let part = self.engine.transcribe(samples: samples)
                        if !part.isEmpty {
                            all += (all.isEmpty ? "" : "\n") + part
                        }
                        try? all.write(to: txt, atomically: true, encoding: .utf8)
                        let done = Double(file.framePosition) / 16000.0
                        let snapshot = all
                        DispatchQueue.main.async {
                            self.text = snapshot
                            self.status = "Обработано \(Int(done)) из \(Int(total)) с"
                        }
                    }
                }
                let sec = Int(Date().timeIntervalSince(started))
                DispatchQueue.main.async {
                    self.status = "Готово за \(sec) с (запись \(Int(total)) с). Файл .txt сохранён"
                }
            } catch {
                DispatchQueue.main.async {
                    self.status = "Ошибка: \(error.localizedDescription)"
                }
            }
            DispatchQueue.main.async {
                self.busy = false
                UIApplication.shared.isIdleTimerDisabled = false
                self.reload()
            }
        }
    }
}

// MARK: - Экран

struct RecorderView: View {
    @StateObject private var r = Recorder()

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                Text(r.status)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button(action: { r.toggle() }) {
                    Text(r.isRecording ? "Стоп" : "Записать")
                        .font(.title3.bold())
                        .frame(width: 120, height: 120)
                        .background(r.isRecording ? Color.red : Color.blue)
                        .foregroundColor(.white)
                        .clipShape(Circle())
                }
                .disabled(r.busy)

                List(r.recs) { item in
                    HStack {
                        Text(item.id.replacingOccurrences(of: ".wav", with: ""))
                            .font(.footnote)
                        Spacer()
                        if item.hasText {
                            Button("Текст") { r.show(item.id) }
                                .buttonStyle(.bordered)
                        }
                        Button(item.hasText ? "Заново" : "Расшифровать") { r.transcribe(item.id) }
                            .buttonStyle(.borderedProminent)
                            .disabled(r.busy || r.isRecording)
                    }
                }
                .listStyle(.plain)
                .frame(maxHeight: 200)

                ScrollView {
                    Text(r.text.isEmpty ? "Здесь появится текст" : r.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)

                if !r.text.isEmpty {
                    Button("Копировать") { UIPasteboard.general.string = r.text }
                }
            }
            .padding()
            .navigationTitle("Рекордер")
        }
        .navigationViewStyle(.stack)
    }
}
