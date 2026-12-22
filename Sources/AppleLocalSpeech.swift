import AVFoundation
import Foundation
import Speech

enum SpeechBackend: String {
    case automatic, apple, whisper

    static func selected() -> Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "speechBackend") ?? "") ?? .whisper
    }

    func resolve(language: String) throws -> Self {
        guard self != .whisper else { return .whisper }
        do {
            _ = try AppleLocalSpeech.recognizer(language: language)
            return .apple
        } catch {
            if self == .apple { throw error }
            return .whisper
        }
    }
}

enum AppleLocalSpeech {
    enum Failure: LocalizedError {
        case permission, unsupported, unavailable, audio, timeout

        var errorDescription: String? {
            switch self {
            case .permission: return "Разреши распознавание речи в системных настройках."
            case .unsupported: return "Локальное Apple Speech недоступно для этого языка. Выбери русский, English или Whisper."
            case .unavailable: return "Apple Speech сейчас недоступен. Повтори попытку или выбери Whisper."
            case .audio: return "Не удалось подготовить звук для Apple Speech."
            case .timeout: return "Apple Speech не завершил распознавание фрагмента."
            }
        }
    }

    private final class Reply: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var result: Result<String, Error>?

        func set(_ value: Result<String, Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard result == nil else { return }
            result = value
            ready.signal()
        }

        func get() throws -> String {
            lock.lock()
            defer { lock.unlock() }
            return try result?.get() ?? ""
        }
    }

    static func recognizer(language: String) throws -> SFSpeechRecognizer {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Failure.permission }
        let identifier: String
        switch language {
        case "ru": identifier = "ru-RU"
        case "en": identifier = "en-US"
        default: throw Failure.unsupported
        }
        let locale = Locale(identifier: identifier)
        guard SFSpeechRecognizer.supportedLocales().contains(locale),
              let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.supportsOnDeviceRecognition else { throw Failure.unsupported }
        guard recognizer.isAvailable else { throw Failure.unavailable }
        return recognizer
    }

    // Called on the serial transcription queue or the background file-processing queue.
    static func transcribe(_ samples: [Float], language: String, offset: Double,
                           cancelled: () -> Bool) throws -> [Seg] {
        if cancelled() { throw CancellationError() }
        guard !samples.isEmpty else { return [] }
        let recognizer = try recognizer(language: language)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                         channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw Failure.audio }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { values in
            if let data = values.baseAddress { channel.update(from: data, count: values.count) }
        }

        let reply = Reply()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        recognizer.queue = queue
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                reply.set(.success(result.bestTranscription.formattedString))
            } else if let error {
                reply.set(.failure(error))
            }
        }
        defer { task.cancel() }
        request.append(buffer)
        request.endAudio()
        let deadline = DispatchTime.now() + .seconds(60)
        while reply.ready.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
            if cancelled() { throw CancellationError() }
            if DispatchTime.now() >= deadline { throw Failure.timeout }
        }
        let text = try reply.get().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? [] : [Seg(t: offset, s: text)]
    }
}
