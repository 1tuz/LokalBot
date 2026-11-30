import AVFoundation
import Foundation

struct SpeechRuntimeEngine: TranscriptionEngine {
    static let defaultModelID = "parakeet-ultra"
    static let shared = SpeechRuntimeEngine()

    struct RuntimeModel: Decodable, Equatable, Identifiable, Sendable {
        struct Capabilities: Decodable, Equatable, Sendable {
            let batchTranscription: Bool?
            let streamingSessions: Bool?
            let interimResults: Bool?
            let wordTimestamps: Bool?
            let diarization: Bool?

            enum CodingKeys: String, CodingKey {
                case batchTranscription = "batch_transcription"
                case streamingSessions = "streaming_sessions"
                case interimResults = "interim_results"
                case wordTimestamps = "word_timestamps"
                case diarization
            }
        }

        let model: String
        let loaded: Bool?
        let loading: Bool?
        let languages: [String]?
        let capabilities: Capabilities?

        var id: String { model }
        var supportsBatchTranscription: Bool { capabilities?.batchTranscription == true }
    }

    enum Priority: String, Sendable {
        case interactive
        case batch
    }

    struct Status: Sendable, Equatable {
        let connected: Bool
        let modelReady: Bool
        let message: String
    }

    struct AudioChunk: Equatable {
        let start: TimeInterval
        let end: TimeInterval
    }

    struct RuntimeToken: Decodable, Sendable {
        let text: String
        let startMilliseconds: Int

        enum CodingKeys: String, CodingKey {
            case text
            case startMilliseconds = "start_ms"
        }
    }

    private struct TranscriptionResponse: Decodable {
        let text: String
        let tokens: [RuntimeToken]?
        let audioMilliseconds: Int?

        enum CodingKeys: String, CodingKey {
            case text
            case tokens
            case audioMilliseconds = "audio_ms"
        }
    }

    private struct ModelsResponse: Decodable {
        let models: [RuntimeModel]
    }

    private struct ErrorResponse: Decodable {
        let error: String?
    }

    private struct PostprocessResponse: Decodable {
        let text: String
    }

    private let baseURL: URL
    private let tokenURL: URL
    private let session: URLSession
    private let decoder = JSONDecoder()
    let modelID: String

    var displayName: String { "Speech Runtime — \(modelID)" }
    var supportsStreaming: Bool { false }
    var checkpointIdentity: String { get throws { "speech-runtime:\(modelID)" } }

    init() {
        self.init(modelID: "")
    }

    init(modelID: String) {
        self.init(
            baseURL: URL(string: "http://127.0.0.1:8477")!,
            tokenURL: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/SpeechRuntime/token"),
            protocolClasses: nil,
            modelID: modelID)
    }

    init(baseURL: URL, tokenURL: URL, protocolClasses: [AnyClass]?, modelID: String = "") {
        self.baseURL = baseURL
        self.tokenURL = tokenURL
        self.modelID = modelID
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        configuration.urlCache = nil
        configuration.protocolClasses = protocolClasses
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func catalog() async throws -> [RuntimeModel] {
        let data = try await request("GET", "/v1/models", timeout: 5)
        return try decoder.decode(ModelsResponse.self, from: data).models
    }

    func status() async -> Status {
        do {
            _ = try await request("GET", "/health", timeout: 5)
            let models = try await catalog()
            guard let model = models.first(where: { $0.model == modelID }) else {
                return Status(connected: true, modelReady: false,
                              message: "Speech Runtime is connected; model \(modelID) is unavailable.")
            }
            guard model.supportsBatchTranscription else {
                return Status(connected: true, modelReady: false,
                              message: "Speech Runtime model \(modelID) does not support batch transcription.")
            }
            let ready = model.loaded == true
            return Status(connected: true, modelReady: ready,
                          message: ready ? "Speech Runtime model \(modelID) is ready."
                            : "Speech Runtime model \(modelID) is not loaded.")
        } catch {
            return Status(connected: false, modelReady: false, message: error.localizedDescription)
        }
    }

    func prepare(progress: ModelPreparationProgressHandler? = nil) async throws {
        reportProgress(.init(fractionCompleted: nil, status: "Checking Speech Runtime…"), to: progress)
        try Task.checkCancellation()
        let models = try await catalog()
        guard let model = models.first(where: { $0.model == modelID }) else {
            throw SpeechRuntimeError.modelUnavailable(modelID)
        }
        guard model.supportsBatchTranscription else {
            throw SpeechRuntimeError.unsupportedOperation(modelID)
        }
        if model.loaded != true {
            reportProgress(.init(fractionCompleted: nil, status: "Loading \(modelID)…"), to: progress)
            let body = try JSONSerialization.data(withJSONObject: ["model": modelID])
            _ = try await request("POST", "/v1/models/load", body: body,
                                  contentType: "application/json", timeout: 180)
        }
        try Task.checkCancellation()
        reportProgress(.init(fractionCompleted: 1, status: "Ready"), to: progress)
    }

    private func reportProgress(_ update: ModelPreparationUpdate, to handler: ModelPreparationProgressHandler?) {
        guard let handler else { return }
        Task { @MainActor in handler(update) }
    }

    func transcribe(audio: URL, language: String?) async throws -> Transcript {
        try await transcribe(audio: audio, language: language, prompt: nil, priority: .batch)
    }

    func transcribe(audio: URL, language: String?, prompt: String?) async throws -> Transcript {
        try await transcribe(audio: audio, language: language, prompt: prompt, priority: .batch)
    }

    func transcribeForWordAttribution(audio: URL, language: String?, prompt: String?) async throws -> WordTimedTranscript {
        let transcript = try await transcribe(audio: audio, language: language, prompt: prompt, priority: .batch)
        return WordTimedTranscript(segments: transcript.segments.map { .init(segment: $0) },
                                  engine: transcript.engine, trackLanguage: language,
                                  allowsForcedAlignment: false)
    }

    func transcribe(audio: URL, language: String?, prompt: String?, priority: Priority) async throws -> Transcript {
        try Task.checkCancellation()
        try TranscriptionModelChoice.speechRuntime.validateLanguage(language)
        let reader = try SpanAudioReader(url: audio)
        guard reader.duration > 0 else { throw SpeechRuntimeError.emptyAudio }
        var segments: [Transcript.Segment] = []
        for chunk in Self.audioChunks(duration: reader.duration) {
            try Task.checkCancellation()
            let samples = try reader.samples(from: chunk.start, to: chunk.end)
            guard !samples.isEmpty else { throw SpeechRuntimeError.emptyAudio }
            let wavURL = try Self.makeWAV(samples: samples)
            defer { try? FileManager.default.removeItem(at: wavURL) }
            var components = URLComponents(url: baseURL.appendingPathComponent("v1/audio/transcriptions"),
                                           resolvingAgainstBaseURL: false)!
            components.queryItems = Self.queryItems(modelID: modelID, priority: priority)
            let data = try await request("POST", "/v1/audio/transcriptions",
                                         contentType: "audio/wav", timeout: 600,
                                         url: components.url, uploadFile: wavURL)
            try Task.checkCancellation()
            let response = try decoder.decode(TranscriptionResponse.self, from: data)
            let cleanupData = try JSONSerialization.data(withJSONObject: ["text": response.text,
                                                                           "cleanup": true,
                                                                           "rules": [[String: String]]()])
            let processed = try await request("POST", "/v1/text/postprocess", body: cleanupData,
                                              contentType: "application/json", timeout: 30)
            try Task.checkCancellation()
            let cleanedText = try decoder.decode(PostprocessResponse.self, from: processed).text
            let chunkDuration = chunk.end - chunk.start
            let duration = min(response.audioMilliseconds.map { Double($0) / 1_000 } ?? chunkDuration, chunkDuration)
            segments += Self.segments(text: cleanedText, tokens: response.tokens ?? [], duration: duration,
                                      offset: chunk.start)
        }
        return Transcript(segments: segments, engine: "\(modelID) (Speech Runtime)")
    }

    static func segments(text: String, tokens: [RuntimeToken], duration: TimeInterval,
                         offset: TimeInterval = 0) -> [Transcript.Segment] {
        let normalized = Transcript.normalizedText(text)
        guard !normalized.isEmpty else { return [] }
        return [Transcript.Segment(start: max(offset, 0), end: max(offset, 0) + max(duration, 0), speaker: "speaker",
                                   text: normalized, confidence: nil, timingPrecision: .coarse)]
    }

    static func audioChunks(duration: TimeInterval, maximumChunkDuration: TimeInterval = 120) -> [AudioChunk] {
        guard duration > 0, maximumChunkDuration > 0 else { return [] }
        var chunks: [AudioChunk] = []
        var start: TimeInterval = 0
        while start < duration {
            let end = min(start + maximumChunkDuration, duration)
            chunks.append(AudioChunk(start: start, end: end))
            start = end
        }
        return chunks
    }

    static func queryItems(modelID: String, priority: Priority) -> [URLQueryItem] {
        [URLQueryItem(name: "model", value: modelID),
         URLQueryItem(name: "priority", value: priority.rawValue)]
    }

    private func request(_ method: String, _ path: String, body: Data? = nil,
                         contentType: String? = nil, timeout: TimeInterval,
                         url overrideURL: URL? = nil, uploadFile: URL? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard let token = try? String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            throw SpeechRuntimeError.tokenUnavailable
        }
        var request = URLRequest(url: overrideURL ?? baseURL.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = body }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        do {
            let (data, response): (Data, URLResponse)
            if let uploadFile {
                (data, response) = try await session.upload(for: request, fromFile: uploadFile)
            } else {
                (data, response) = try await session.data(for: request)
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw SpeechRuntimeError.invalidResponse }
            guard (200..<300).contains(http.statusCode) else {
                let detail = (try? decoder.decode(ErrorResponse.self, from: data).error) ?? "HTTP \(http.statusCode)"
                throw SpeechRuntimeError.server(detail)
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as SpeechRuntimeError {
            throw error
        } catch {
            throw SpeechRuntimeError.unavailable(error.localizedDescription)
        }
    }

    private static func makeWAV(samples: [Float]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("speech-runtime-\(UUID().uuidString).wav")
        guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw SpeechRuntimeError.unavailable("Could not create temporary audio file.")
        }
        var handle: FileHandle?
        do {
            let output = try FileHandle(forWritingTo: url)
            handle = output
            output.write(Data(repeating: 0, count: 44))
            try Task.checkCancellation()
            var pcm = Data(capacity: samples.count * 2)
            for sample in samples {
                let clipped = max(-1, min(1, sample))
                var value = Int16((clipped * Float(Int16.max)).rounded()).littleEndian
                withUnsafeBytes(of: &value) { pcm.append(contentsOf: $0) }
            }
            output.write(pcm)
            let pcmBytes = try output.offset()
            guard pcmBytes > 44, pcmBytes - 8 <= UInt64(UInt32.max) else {
                throw SpeechRuntimeError.audioTooLarge
            }
            try output.seek(toOffset: 0)
            var header = Data("RIFF".utf8)
            header.appendLE(UInt32(pcmBytes - 8))
            header.append(Data("WAVEfmt ".utf8))
            header.appendLE(UInt32(16))
            header.appendLE(UInt16(1))
            header.appendLE(UInt16(1))
            header.appendLE(UInt32(16_000))
            header.appendLE(UInt32(32_000))
            header.appendLE(UInt16(2))
            header.appendLE(UInt16(16))
            header.append(Data("data".utf8))
            header.appendLE(UInt32(pcmBytes - 44))
            output.write(header)
            try output.close()
            handle = nil
            return url
        } catch {
            try? handle?.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum SpeechRuntimeError: LocalizedError {
    case tokenUnavailable
    case unavailable(String)
    case invalidResponse
    case server(String)
    case modelUnavailable(String)
    case unsupportedOperation(String)
    case emptyAudio
    case audioTooLarge

    var errorDescription: String? {
        switch self {
        case .tokenUnavailable: "Speech Runtime token was not found. Start Speech Runtime.app first."
        case .unavailable(let reason): "Cannot reach Speech Runtime at 127.0.0.1:8477: \(reason)"
        case .invalidResponse: "Speech Runtime returned an invalid HTTP response."
        case .server(let message): "Speech Runtime: \(message)"
        case .modelUnavailable(let model): "Speech Runtime does not provide model \(model)."
        case .unsupportedOperation(let model): "Speech Runtime model \(model) does not support batch transcription."
        case .emptyAudio: "Audio file is empty."
        case .audioTooLarge: "Audio exceeds the WAV size limit supported by Speech Runtime."
        }
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}
