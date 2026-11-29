import SwiftUI
import AVFoundation
import Speech

@main
struct RecorderApp: App {
    var body: some Scene {
        WindowGroup { RecorderView() }
    }
}

final class Recorder: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var status = "Готов к записи"
    @Published var text = ""
    @Published var onDeviceRU = false
    @Published var files: [String] = []

    private var rec: AVAudioRecorder?
    private var currentURL: URL?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    override init() {
        super.init()
        onDeviceRU = recognizer?.supportsOnDeviceRecognition ?? false
        reload()
    }

    func reload() {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? []
        files = all.filter { $0.hasSuffix(".txt") }.sorted(by: >)
    }

    func toggle() { isRecording ? stop() : start() }

    private func start() {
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
            let url = docs.appendingPathComponent(stamp() + ".m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            rec = try AVAudioRecorder(url: url, settings: settings)
            rec?.record()
            currentURL = url
            text = ""
            isRecording = true
            status = "Идёт запись…"
        } catch {
            status = "Ошибка записи: \(error.localizedDescription)"
        }
    }

    private func stop() {
        rec?.stop()
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)
        if let url = currentURL { transcribe(url) }
    }

    private func transcribe(_ url: URL) {
        SFSpeechRecognizer.requestAuthorization { auth in
            DispatchQueue.main.async {
                guard auth == .authorized else {
                    self.status = "Нет доступа к распознаванию речи"
                    return
                }
                guard let r = self.recognizer, r.isAvailable else {
                    self.status = "Распознавание сейчас недоступно"
                    return
                }
                guard r.supportsOnDeviceRecognition else {
                    self.status = "Русский офлайн на этом телефоне не поддерживается"
                    return
                }
                let req = SFSpeechURLRecognitionRequest(url: url)
                req.requiresOnDeviceRecognition = true
                req.shouldReportPartialResults = false
                self.status = "Расшифровка…"
                let started = Date()
                self.task = r.recognitionTask(with: req) { result, error in
                    DispatchQueue.main.async {
                        if let result = result, result.isFinal {
                            let t = result.bestTranscription.formattedString
                            self.text = t
                            let txt = url.deletingPathExtension().appendingPathExtension("txt")
                            try? t.write(to: txt, atomically: true, encoding: .utf8)
                            let sec = Int(Date().timeIntervalSince(started))
                            self.status = "Готово за \(sec) с. Файл сохранён"
                            self.reload()
                        } else if result == nil, let error = error {
                            self.status = "Ошибка: \(error.localizedDescription)"
                        }
                    }
                }
            }
        }
    }
}

struct RecorderView: View {
    @StateObject private var rec = Recorder()

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                Text("Русский офлайн: \(rec.onDeviceRU ? "поддерживается" : "НЕ поддерживается")")
                    .font(.footnote)
                    .foregroundColor(rec.onDeviceRU ? .green : .red)

                Text(rec.status)
                    .foregroundColor(.secondary)

                Button(action: { rec.toggle() }) {
                    Text(rec.isRecording ? "Стоп" : "Записать")
                        .font(.title2.bold())
                        .frame(width: 160, height: 160)
                        .background(rec.isRecording ? Color.red : Color.blue)
                        .foregroundColor(.white)
                        .clipShape(Circle())
                }

                ScrollView {
                    Text(rec.text.isEmpty ? "Здесь появится текст" : rec.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)

                if !rec.text.isEmpty {
                    Button("Копировать") { UIPasteboard.general.string = rec.text }
                }

                Text("Сохранено файлов: \(rec.files.count) (Файлы → На iPhone → Рекордер)")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            .padding()
            .navigationTitle("Рекордер")
        }
        .navigationViewStyle(.stack)
    }
}
