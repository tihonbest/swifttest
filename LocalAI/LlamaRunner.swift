import Foundation
#if canImport(llama)
import llama
#elseif canImport(LlamaFramework)
import LlamaFramework
#endif

// Тонкая обёртка над llama.cpp (сборка b5046) в отдельном фреймворке LocalAI,
// чтобы не смешиваться с whisper.cpp v1.6.0: у них разные версии ggml.

public enum LocalAIError: LocalizedError {
    case loadFailed
    case contextFailed
    case tokenizeFailed
    case promptTooLong(tokens: Int, maxAllowed: Int)
    case emptyInput

    public var errorDescription: String? {
        switch self {
        case .loadFailed:
            return "Не удалось загрузить файл модели ИИ в память."
        case .contextFailed:
            return "Недостаточно памяти для запуска контекста ИИ. Попробуйте режим «Лёгкий»."
        case .tokenizeFailed:
            return "Ошибка подготовки текста для модели."
        case .promptTooLong(let tokens, let maxAllowed):
            return "Запрос слишком большой: после безопасного сокращения осталось \(tokens) токенов при лимите \(maxAllowed). Сократи историю или раздели запрос на части."
        case .emptyInput:
            return "Нет текста для обработки."
        }
    }
}

public enum AIPerformanceMode: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case lite = "lite"
    case balanced = "balanced"
    case full = "full"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Авто (под телефон)"
        case .lite: return "Лёгкий (старый iPhone)"
        case .balanced: return "Сбалансированный"
        case .full: return "Максимум"
        }
    }

    public var subtitle: String {
        switch self {
        case .auto: return "Сам подбирает окно контекста и потоки под объём ОЗУ"
        case .lite: return "Контекст 1024, 2 потока CPU, минимум памяти — работает даже на 2–3 ГБ ОЗУ"
        case .balanced: return "Контекст 2048, 4 потока CPU, оптимально для 3–4 ГБ ОЗУ"
        case .full: return "Контекст 4096, до 6 потоков, длинные ответы"
        }
    }
}

public struct AIExecutionConfig: Equatable, Sendable {
    public let resolvedMode: AIPerformanceMode
    public let contextSize: UInt32
    public let batchSize: UInt32
    public let maxTokens: Int
    public let threads: Int
    public let maxInputChars: Int
    public let deviceRAMGB: Double
    public let isWeakDevice: Bool
    public let temperature: Double
    public let topP: Double
    public let repetitionPenalty: Double

    public static func resolve(preferred: AIPerformanceMode) -> AIExecutionConfig {
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        let temperature = min(1.2, max(0.2, UserDefaults.standard.object(forKey: "aiTemperature") as? Double ?? 0.7))
        let topP = min(0.98, max(0.5, UserDefaults.standard.object(forKey: "aiTopP") as? Double ?? 0.8))
        let repetitionPenalty = min(1.3, max(1.0, UserDefaults.standard.object(forKey: "aiRepetitionPenalty") as? Double ?? 1.05))
        let responseLength = min(2, max(0, UserDefaults.standard.object(forKey: "aiResponseLength") as? Int ?? 1))
        let responseMultiplier = [0.72, 1.0, 1.25][responseLength]
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let isWeak = ramGB < 3.6 || cores <= 4

        let effective: AIPerformanceMode
        if preferred == .auto {
            if ramGB < 3.5 {
                effective = .lite
            } else if ramGB < 5.5 || cores <= 5 {
                // Five-core iPads can have enough RAM for the full profile,
                // but sustained full-profile inference can monopolize their CPU.
                effective = .balanced
            } else {
                effective = .full
            }
        } else {
            effective = preferred
        }

        switch effective {
        case .lite, .auto:
            return AIExecutionConfig(
                resolvedMode: .lite,
                contextSize: 1024,
                batchSize: 128,
                maxTokens: Int(Double(220) * responseMultiplier),
                threads: max(1, min(2, cores - 1)),
                maxInputChars: 2200,
                deviceRAMGB: ramGB,
                isWeakDevice: isWeak,
                temperature: temperature,
                topP: topP,
                repetitionPenalty: repetitionPenalty
            )
        case .balanced:
            return AIExecutionConfig(
                resolvedMode: .balanced,
                contextSize: 2048,
                batchSize: 256,
                maxTokens: Int(Double(420) * responseMultiplier),
                threads: max(2, min(cores <= 5 ? 3 : 4, cores - 1)),
                maxInputChars: 4800,
                deviceRAMGB: ramGB,
                isWeakDevice: isWeak,
                temperature: temperature,
                topP: topP,
                repetitionPenalty: repetitionPenalty
            )
        case .full:
            return AIExecutionConfig(
                resolvedMode: .full,
                contextSize: 4096,
                batchSize: 512,
                maxTokens: Int(Double(768) * responseMultiplier),
                threads: max(2, min(6, cores - 1)),
                maxInputChars: 10000,
                deviceRAMGB: ramGB,
                isWeakDevice: isWeak,
                temperature: temperature,
                topP: topP,
                repetitionPenalty: repetitionPenalty
            )
        }
    }
}

public final class LlamaRunner {
    private var model: OpaquePointer?
    private var loadedPath: String?
    private var loadedGPU = false
    private let engineLock = NSRecursiveLock()
    private static var backendReady = false

    public init() {}

    deinit {
        unload()
    }

    public func unload() {
        engineLock.lock()
        defer { engineLock.unlock() }
        if let m = model {
            llama_model_free(m)
        }
        model = nil
        loadedPath = nil
    }

    public func load(path: String, gpu: Bool = false) throws {
        engineLock.lock()
        defer { engineLock.unlock() }
        if model != nil && loadedPath == path && loadedGPU == gpu { return }
        unload()
        if !LlamaRunner.backendReady {
            llama_backend_init()
            LlamaRunner.backendReady = true
        }
        var mp = llama_model_default_params()
        mp.n_gpu_layers = gpu ? 99 : 0
        // mmap помогает старым iPhone не держать всю модель в dirty RAM одновременно
        mp.use_mmap = true
        mp.use_mlock = false
        guard let m = llama_model_load_from_file(path, mp) else {
            throw LocalAIError.loadFailed
        }
        model = m
        loadedPath = path
        loadedGPU = gpu
    }

    /// Loads the requested model and generates a response as one atomic engine operation.
    /// The recursive lock prevents another task from replacing or unloading the model mid-generation.
    public func generate(
        path: String,
        gpu: Bool,
        system: String,
        user: String,
        config: AIExecutionConfig,
        shouldStop: @escaping () -> Bool,
        onText: @escaping (String) -> Void
    ) throws -> String {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !shouldStop() else { return "" }
        try load(path: path, gpu: gpu)
        guard !shouldStop() else { return "" }
        return try generate(
            system: system,
            user: user,
            config: config,
            shouldStop: shouldStop,
            onText: onText
        )
    }

    public func generate(
        system: String,
        user: String,
        config: AIExecutionConfig,
        shouldStop: @escaping () -> Bool,
        onText: @escaping (String) -> Void
    ) throws -> String {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard let model = model else { throw LocalAIError.loadFailed }
        guard let vocab = llama_model_get_vocab(model) else { throw LocalAIError.loadFailed }

        // Preserve the newest user text. The previous prefix + token splice could
        // discard the actual question on the Lite profile while retaining stale context.
        let maxPromptTokens = max(256, Int(config.contextSize) - config.maxTokens - 32)
        var systemLimit = min(system.count, 1_600)
        var userLimit = min(user.count, config.maxInputChars)

        func tokenizePrompt(systemText: String, userText: String) throws -> [llama_token] {
            let prompt = "<|im_start|>system\n\(systemText)<|im_end|>\n<|im_start|>user\n\(userText)<|im_end|>\n<|im_start|>assistant\n"
            let byteCount = prompt.utf8.count
            var buffer = [llama_token](repeating: 0, count: byteCount + 16)
            var count = llama_tokenize(vocab, prompt, Int32(byteCount), &buffer, Int32(buffer.count), false, true)
            if count < 0 {
                buffer = [llama_token](repeating: 0, count: Int(-count) + 16)
                count = llama_tokenize(vocab, prompt, Int32(byteCount), &buffer, Int32(buffer.count), false, true)
            }
            guard count > 0 else { throw LocalAIError.tokenizeFailed }
            return Array(buffer.prefix(Int(count)))
        }

        var safeSystem = String(system.prefix(systemLimit))
        var safeUser = String(user.suffix(userLimit))
        var tokens = try tokenizePrompt(systemText: safeSystem, userText: safeUser)

        // Trim older instructions first, then older conversation history. Keep the
        // end of the user prompt, where the newest question normally appears.
        while tokens.count > maxPromptTokens && systemLimit > 320 {
            systemLimit = max(320, systemLimit - 160)
            safeSystem = String(system.prefix(systemLimit))
            tokens = try tokenizePrompt(systemText: safeSystem, userText: safeUser)
        }
        while tokens.count > maxPromptTokens && userLimit > 320 {
            userLimit = max(320, userLimit - 160)
            safeUser = String(user.suffix(userLimit))
            tokens = try tokenizePrompt(systemText: safeSystem, userText: safeUser)
        }
        guard tokens.count <= maxPromptTokens else {
            throw LocalAIError.promptTooLong(tokens: tokens.count, maxAllowed: maxPromptTokens)
        }

        var cp = llama_context_default_params()
        cp.n_ctx = config.contextSize
        cp.n_batch = config.batchSize
        cp.n_threads = Int32(config.threads)
        cp.n_threads_batch = Int32(config.threads)

        guard let ctx = llama_init_from_model(model, cp) else {
            throw LocalAIError.contextFailed
        }
        defer { llama_free(ctx) }

        let smpl = llama_sampler_chain_init(llama_sampler_chain_default_params())
        defer { llama_sampler_free(smpl) }
        llama_sampler_chain_add(smpl, llama_sampler_init_top_k(20))
        llama_sampler_chain_add(smpl, llama_sampler_init_top_p(Float(config.topP), 1))
        // Apply repetition penalty after top-k/top-p to keep sampling efficient.
        llama_sampler_chain_add(smpl, llama_sampler_init_penalties(64, Float(config.repetitionPenalty), 0.0, 0.0))
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(Float(config.temperature)))
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))

        let step = max(1, Int(config.batchSize))
        var pos = 0
        while pos < tokens.count {
            if shouldStop() { return "" }
            let end = min(tokens.count, pos + step)
            var slice = Array(tokens[pos..<end])
            let rc = slice.withUnsafeMutableBufferPointer { buf -> Int32 in
                llama_decode(ctx, llama_batch_get_one(buf.baseAddress, Int32(buf.count)))
            }
            if rc != 0 { throw LocalAIError.contextFailed }
            pos = end
        }

        var out = ""
        var bytes: [UInt8] = []
        var pendingStreamText = ""
        var generated = 0
        while generated < config.maxTokens {
            if shouldStop() { break }
            var tok = llama_sampler_sample(smpl, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }

            var piece = [CChar](repeating: 0, count: 64)
            let len = llama_token_to_piece(vocab, tok, &piece, 64, 0, true)
            if len > 0 {
                bytes.append(contentsOf: piece[0..<Int(len)].map { UInt8(bitPattern: $0) })
                if let s = String(bytes: bytes, encoding: .utf8) {
                    out += s
                    pendingStreamText += s
                    bytes.removeAll()
                } else if bytes.count > 8 {
                    bytes.removeAll()
                }
            }
            generated += 1

            // Publish several decoded tokens together instead of scheduling a main-thread
            // update for every tiny token fragment.
            if generated % 4 == 0 || pendingStreamText.utf8.count >= 32 {
                if !pendingStreamText.isEmpty {
                    onText(pendingStreamText)
                    pendingStreamText.removeAll(keepingCapacity: true)
                }
            }

            // A small local model can occasionally enter a paragraph-level repetition loop.
            // Stop only when a substantial trailing block is duplicated verbatim.
            if generated % 16 == 0, let duplicateStart = repeatedSuffixStart(in: out) {
                out = (out as NSString).substring(to: duplicateStart)
                break
            }

            let rc = withUnsafeMutablePointer(to: &tok) { p -> Int32 in
                llama_decode(ctx, llama_batch_get_one(p, 1))
            }
            if rc != 0 { break }
        }
        if !pendingStreamText.isEmpty {
            onText(pendingStreamText)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the UTF-16 offset where the second copy of a repeated trailing block begins.
    /// The minimum block length avoids stopping on ordinary repeated words or short phrases.
    private func repeatedSuffixStart(in text: String) -> Int? {
        let value = text as NSString
        guard value.length >= 240 else { return nil }

        let largestCandidate = min(700, value.length / 2)
        guard largestCandidate >= 120 else { return nil }

        for length in stride(from: largestCandidate, through: 120, by: -1) {
            let firstRange = NSRange(location: value.length - (length * 2), length: length)
            let secondRange = NSRange(location: value.length - length, length: length)
            let first = value.substring(with: firstRange)
            let second = value.substring(with: secondRange)

            guard first == second else { continue }
            guard first.contains("\\n") || first.contains(".") || first.contains("!") || first.contains("?") else {
                continue
            }
            return secondRange.location
        }
        return nil
    }
}
