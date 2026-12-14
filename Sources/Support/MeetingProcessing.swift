import Foundation
import AVFoundation

enum MeetingProcessing {
    enum Engine: String, CaseIterable {
        case spokenly
        case giga = "gigaam-v4"
        case multilingual = "gigaam-multilingual-v2"

        var title: String {
            switch self {
            case .spokenly: return "Модель из Spokenly"
            case .giga: return "GigaAM v4"
            case .multilingual: return "GigaAM Multilingual v2"
            }
        }

        func cache(_ file: URL) -> URL {
            let base = file.deletingPathExtension()
            return (self == .spokenly ? base : base.appendingPathExtension(rawValue)).appendingPathExtension("json")
        }
    }

    struct WavoOutput: Decodable {
        struct Token: Decodable {
            let piece: String
            let start_ms: Int
        }
        let text: String
        let tokens: [Token]

        func words(duration: Double) throws -> [MeetingWord] {
            let invalid = MeetingIssue("Wavo вернул текст без пригодных таймкодов. Проверь версию Wavo и выбранную модель.")
            var result = [MeetingWord]()
            var start = 0.0, last = 0.0, word = ""
            func flush(until next: Double) {
                guard !word.isEmpty else { return }
                // Wavo timestamps the start of each piece. Do not stretch the
                // last syllable across silence, which would mask other voices.
                let end = min(duration, max(start + 0.01, min(next, last + 0.24)))
                result.append(MeetingWord(start: start, end: end, text: word))
                word = ""
            }
            for token in tokens {
                let time = Double(token.start_ms) / 1000
                guard time >= last, time < duration else { throw invalid }
                for ch in token.piece {
                    if ch == "▁" || ch.isWhitespace {
                        flush(until: time)
                    } else {
                        if word.isEmpty { start = time }
                        word.append(ch)
                    }
                }
                last = time
            }
            flush(until: duration)
            guard result.map(\.text) == text.split(whereSeparator: \.isWhitespace).map(String.init) else { throw invalid }
            return result
        }
    }

    static func runWavo(_ file: URL, engine: Engine) throws -> Recognition {
        let executable = URL(fileURLWithPath: "/opt/homebrew/bin/wavo")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw MeetingIssue("Для GigaAM нужен Wavo в /opt/homebrew/bin. Установи его или выбери модель из Spokenly.")
        }
        let audio = try AVAudioFile(forReading: file)
        let process = Process(), pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["run", engine.rawValue, file.path, "--vad", "--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 7200, execute: timeout)
        defer { timeout.cancel() }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw MeetingIssue("Не удалось запустить \(engine.title). Установи модели командой wavo pull \(engine.rawValue) gigaam-vad или выбери Spokenly.")
        }
        guard let output = try? JSONDecoder().decode(WavoOutput.self, from: bytes) else {
            throw MeetingIssue("Не удалось прочитать текст и таймкоды Wavo. Аудиодорожки сохранены.")
        }
        let segments = try output.words(duration: Double(audio.length) / audio.processingFormat.sampleRate)
        return Recognition(modelId: engine.rawValue, segments: segments)
    }

    struct Recognition: Codable {
        let modelId: String?
        let segments: [MeetingWord]
    }

    static func lacksTurnTiming(_ segments: [MeetingWord]) -> Bool {
        guard segments.count == 1, let segment = segments.first else { return false }
        return segment.end - segment.start >= 60 && !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // A participant may join while Zoom is minimized. Validate OCR against
    // the entire recording, including the roster after the window reopens.
    static func confirmMiniCaptions(_ samples: [ZoomSample]) -> [ZoomSample] {
        guard samples.contains(where: { $0.status == "mini-caption" }) else { return samples }
        let roster = Set(samples.flatMap { $0.roster ?? [] })
        return samples.enumerated().map { i, sample in
            guard sample.status == "mini-caption", sample.names.count == 1 else { return sample }
            let matches = roster.filter { $0.caseInsensitiveCompare(sample.names[0]) == .orderedSame }
            if matches.count == 1, let name = matches.first {
                return ZoomSample(time: sample.time, names: [name], status: "mini-window", windows: sample.windows,
                                  nodes: sample.nodes, roster: sample.roster)
            }
            // A meeting recorded entirely in mini mode may never expose a roster.
            if roster.isEmpty, [i - 1, i + 1].contains(where: { j in
                guard samples.indices.contains(j) else { return false }
                let other = samples[j], gap = abs(other.time.timeIntervalSince(sample.time))
                return other.status == "mini-caption" && other.names == sample.names && gap > 0 && gap < 2.5
            }) { return sample }
            return ZoomSample(time: sample.time, names: [], status: "mini-unconfirmed", windows: sample.windows,
                              nodes: sample.nodes, roster: sample.roster)
        }
    }

    static func recognize(_ file: URL, engine: Engine) async throws -> [MeetingWord] {
        let cache = engine.cache(file)
        if let saved = try? JSONDecoder().decode(Recognition.self, from: Data(contentsOf: cache)) { return saved.segments }
        if engine != .spokenly {
            let result = try runWavo(file, engine: engine)
            try JSONEncoder().encode(result).write(to: cache, options: .atomic)
            return result.segments
        }
        let url = URL(string: "http://127.0.0.1:51089")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 7200
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // speakers=true in Spokenly 2.35.16 invokes its hosted model even when a
        // local file model is selected. Diarization is done by our local helper.
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "transcribe_file", "arguments": [
                "file_path": file.path, "format": "json", "speakers": false, "separate_channels": false]]])
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 10800
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, _) = try await session.data(for: request)
        let rpc = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let result = rpc?["result"] as? [String: Any]
        let content = (result?["content"] as? [[String: Any]])?.first?["text"] as? String
        guard result?["isError"] as? Bool != true, let content else {
            let reason = (rpc?["error"] as? [String: Any])?["message"] as? String ?? content ?? "нет результата"
            throw MeetingIssue("Spokenly: " + reason)
        }
        let raw = Data(content.utf8)
        guard let parsed = try? JSONDecoder().decode(Recognition.self, from: raw) else {
            throw MeetingIssue("Не удалось прочитать текст и таймкоды из ответа Spokenly. Аудиодорожка сохранена.")
        }
        try raw.write(to: cache, options: .atomic)
        return parsed.segments
    }

    static func diarize(_ directory: URL, engine: Engine, minimum: Int, samples: [ZoomSample], mic: [MeetingWord],
                        micStart: Date, systemStart: Date, saved: [String: [[Float]]],
                        enrollment: (([String: [VoiceExample]]) -> Void)?) throws -> [MeetingVoice] {
        let output = engine.cache(directory.appending(path: "voices.json"))
        if !FileManager.default.fileExists(atPath: output.path) {
            guard let helper = Bundle.main.url(forAuxiliaryExecutable: "MeetingVoices") else {
                throw MeetingIssue("В сборке отсутствует модуль разделения голосов.")
            }
            // Cache only turn boundaries and matched names with the meeting.
            // Raw embedding vectors live in a private, per-run temporary folder.
            let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: scratch) }
            let rawTurns = scratch.appending(path: "turns.json"), embeddings = scratch.appending(path: "embeddings.json")
            let matchVoices = !saved.isEmpty || enrollment != nil || Set(samples.filter { $0.names.count == 1 && $0.peer == nil }.flatMap(\.names)).count >= 2
            let p = Process()
            p.executableURL = helper
            p.arguments = [directory.appending(path: "system.wav").path, rawTurns.path, String(minimum)]
            if matchVoices { p.arguments?.append(embeddings.path) }
            p.standardOutput = FileHandle.nullDevice
            let log = directory.appending(path: "voices.log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
            p.standardError = handle
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw MeetingIssue("Локальная модель голосов не завершила обработку. Подробности в voices.log.") }
            var turns = try JSONDecoder().decode([MeetingVoice].self, from: Data(contentsOf: rawTurns))
            if matchVoices, let data = try? Data(contentsOf: embeddings),
               let windows = try? JSONDecoder().decode([MeetingVoiceMatching.Window].self, from: data) {
                turns = MeetingVoiceMatching.annotate(turns, windows: windows, samples: samples, mic: mic,
                                                     micStart: micStart, systemStart: systemStart, saved: saved, enrollment: enrollment)
            }
            try JSONEncoder().encode(turns).write(to: output, options: .atomic)
            return turns
        }
        return try JSONDecoder().decode([MeetingVoice].self, from: Data(contentsOf: output))
    }

    static func waitForClosedAudio(_ directory: URL) async throws {
        let files = ["mic.wav", "system.wav"].map { directory.appending(path: $0) }
        var previous: [Int] = [], stable = 0
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds: 500_000_000)
            let sizes = try files.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
            stable = sizes == previous ? stable + 1 : 0
            previous = sizes
            if stable >= 4, sizes.allSatisfy({ $0 > 44 }),
               files.allSatisfy({ ((try? AVAudioFile(forReading: $0).length) ?? 0) > 0 }) { return }
        }
        throw MeetingIssue("Аудиофайлы ещё записываются или пусты. Останови запись в Spokenly и повтори обработку.")
    }

    static func readTranscript(_ directory: URL) throws -> String {
        let text = try String(contentsOf: directory.appending(path: "meeting.txt"), encoding: .utf8)
        // Older recordings included the Zoom diagnostics after the meeting chat.
        let footer = "\n\nНаблюдения Salary Flow в Zoom\nZoom: "
        guard let range = text.range(of: footer, options: .backwards) else { return text }
        return String(text[..<range.lowerBound])
    }

    static func process(_ directory: URL, engine: Engine = .spokenly, saved: [String: [[Float]]] = [:], prepareProfiles: Bool = false)
        async throws -> (String, [String: [VoiceExample]], Bool) {
        try await waitForClosedAudio(directory)
        let micFile = directory.appending(path: "mic.wav"), sysFile = directory.appending(path: "system.wav")
        let mic = try await recognize(micFile, engine: engine)
        let system = try await recognize(sysFile, engine: engine)
        let limitedTiming = engine == .spokenly && (lacksTurnTiming(system) || lacksTurnTiming(mic))
        let data = try Data(contentsOf: directory.appending(path: "zoom.jsonl"))
        let rawSamples = try data.split(separator: 10).map { try JSONDecoder().decode(ZoomSample.self, from: Data($0)) }
        let samples = confirmMiniCaptions(rawSamples)
        guard let micDate = try micFile.resourceValues(forKeys: [.creationDateKey]).creationDate,
              let sysDate = try sysFile.resourceValues(forKeys: [.creationDateKey]).creationDate else {
            throw MeetingIssue("Не удалось прочитать время начала аудиодорожек.")
        }
        let minimum = MeetingTranscript.minimumVoices(mic: mic, system: system, samples: samples,
                                                     micStart: micDate, systemStart: sysDate)
        var warning = ""
        var examples: [String: [VoiceExample]] = [:]
        let enrollment: (([String: [VoiceExample]]) -> Void)? = prepareProfiles ? { examples = $0 } : nil
        let turns: [MeetingVoice]
        do { turns = try diarize(directory, engine: engine, minimum: minimum, samples: samples, mic: mic, micStart: micDate, systemStart: sysDate, saved: saved, enrollment: enrollment) } catch {
            turns = []
            warning = "Разделение голосов недоступно. " + error.localizedDescription
        }
        var attributed = [AttributedWord]()
        let transcript = MeetingTranscript.render(mic: mic, system: system, turns: turns, samples: samples,
                                                  micStart: micDate, systemStart: sysDate, collectWords: { attributed = $0 })
        guard !transcript.isEmpty else { throw MeetingIssue("На аудиодорожках не удалось распознать речь.") }
        let names = Set(samples.flatMap(\.names)).sorted()
        var summary = "Zoom: \(samples.filter { !$0.names.isEmpty }.count) из \(samples.count) наблюдений с именем" +
            (names.isEmpty ? "." : " (\(names.joined(separator: ", "))).")
        let pairCount = samples.filter { $0.peer != nil }.count
        let matchedTurns = turns.filter { $0.matches?.isEmpty == false }.count
        summary += " Состав один на один подтверждён в \(pairCount) наблюдениях. Голосовые совпадения найдены в \(matchedTurns) интервалах."
        let count = attributed.filter(\.named).count
        if limitedTiming {
            summary += " Spokenly вернул длинную дорожку одним фрагментом. Без таймкодов реплик нельзя надёжно сопоставить их с именами Zoom."
        }
        if !attributed.isEmpty && !lacksTurnTiming(system) {
            summary += String(format: " Именами подписано %d из %d слов удалённой дорожки (%.1f%%).",
                              count, attributed.count, 100 * Double(count) / Double(attributed.count))
        }
        try JSONEncoder().encode(attributed).write(to: directory.appending(path: "speaker-words.json"), options: .atomic)
        try (summary + "\n" + warning).write(to: directory.appending(path: "summary.txt"), atomically: true, encoding: .utf8)
        try transcript.write(to: directory.appending(path: "transcript.txt"), atomically: true, encoding: .utf8)
        let chat = try MeetingChat.load(directory)
        let combined = transcript + MeetingChat.section(chat)
        try combined.write(to: directory.appending(path: "meeting.txt"), atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: directory.appending(path: "error.txt"))
        return (combined, examples, limitedTiming)
    }
}
