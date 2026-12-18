import AppKit
import AVFoundation
import Foundation

@MainActor final class MeetingRecorder: ObservableObject {
    static let shared = MeetingRecorder(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "SalaryFlow/Meetings"),
        restoreSessions: Bundle.main.bundleIdentifier == "io.github.paulpeef.salaryflow"
    )
    @Published var useSavedVoices = UserDefaults.standard.bool(forKey: "meetings.savedVoices") {
        didSet {
            UserDefaults.standard.set(useSavedVoices, forKey: "meetings.savedVoices")
            if !useSavedVoices { voiceExamples = [:]; stopPreview() }
        }
    }
    @Published private(set) var voiceExamples = [String: [VoiceExample]]()
    @Published private(set) var savedVoices = [String: [[Float]]]()
    @Published var toolsStatus = ""
    private var examplesDirectory: URL?
    private var player: AVAudioPlayer?
    private var stopPlayback: Task<Void, Never>?
    private var profilesFile: URL { directory.deletingLastPathComponent().appending(path: "zoom-voice-profiles-v1.json") }

    private func stopPreview() {
        stopPlayback?.cancel()
        player?.stop()
        player = nil
    }

    func preview(_ name: String, index: Int) {
        guard let clips = voiceExamples[name], clips.indices.contains(index), let examplesDirectory else { return }
        stopPreview()
        let clip = clips[index]
        do {
            let audio = try AVAudioPlayer(contentsOf: examplesDirectory.appending(path: "system.wav"))
            player = audio
            audio.currentTime = clip.start
            guard audio.play() else { throw MeetingIssue("Проверь устройство воспроизведения.") }
            stopPlayback = Task {
                try? await Task.sleep(nanoseconds: UInt64(min(8, clip.end - clip.start) * 1e9))
                if !Task.isCancelled { audio.stop() }
            }
        } catch { toolsStatus = "Ошибка воспроизведения. " + error.localizedDescription }
    }

    func saveProfile(_ name: String) {
        guard useSavedVoices, let clips = voiceExamples[name], clips.count >= 2 else { return }
        var updated = savedVoices
        updated[name] = clips.map(\.vector)
        if writeProfiles(updated) { voiceExamples.removeValue(forKey: name); toolsStatus = "Голос сохранён на этом Mac." }
    }

    func removeProfile(_ name: String) {
        var updated = savedVoices
        updated.removeValue(forKey: name)
        if writeProfiles(updated) { toolsStatus = "Голосовой профиль удалён." }
    }

    private func writeProfiles(_ profiles: [String: [[Float]]]) -> Bool {
        do {
            // Atomic replacement inherits the private permissions of this staging file.
            let folder = profilesFile.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let temp = folder.appending(path: UUID().uuidString)
            defer { try? fm.removeItem(at: temp) }
            guard fm.createFile(atPath: temp.path, contents: try JSONEncoder().encode(profiles),
                                attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
            if fm.fileExists(atPath: profilesFile.path) { _ = try fm.replaceItemAt(profilesFile, withItemAt: temp, options: .usingNewMetadataOnly) }
            else { try fm.moveItem(at: temp, to: profilesFile) }
            savedVoices = profiles
            return true
        } catch { toolsStatus = error.localizedDescription; return false }
    }

    private let directory: URL
    private let restoreSessions: Bool
    private let recordings = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Spokenly/MeetingRecordings")
    @Published private(set) var enabled = UserDefaults.standard.object(forKey: "meetings.enabled") as? Bool ?? true
    @Published var engine = MeetingProcessing.Engine(rawValue: UserDefaults.standard.string(forKey: "meetings.engine") ?? "") ?? .spokenly {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: "meetings.engine") }
    }
    @Published var showInPanel = UserDefaults.standard.object(forKey: "meetings.showInPanel") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showInPanel, forKey: "meetings.showInPanel") }
    }
    @Published var minimizeSpokenly = UserDefaults.standard.object(forKey: "meetings.minimizeSpokenly") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(minimizeSpokenly, forKey: "meetings.minimizeSpokenly")
            if !minimizeSpokenly { stopWindowTask?.cancel() }
        }
    }
    private var stopWindowTask: Task<Void, Never>?
    @Published private(set) var screenGranted = CGPreflightScreenCaptureAccess()
    @Published var myZoomName = UserDefaults.standard.string(forKey: "meetings.myZoomName") ?? "" {
        didSet { UserDefaults.standard.set(myZoomName, forKey: "meetings.myZoomName") }
    }
    func requestScreenAccess() {
        screenGranted = CGRequestScreenCaptureAccess()
        if !screenGranted, let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(settings)
        }
    }

    @Published private(set) var controlGranted = AXIsProcessTrusted()
    @Published private(set) var recording = false
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var zoomStatus = ""
    @Published private(set) var lastFolder: URL?
    @Published var useBanner = UserDefaults.standard.bool(forKey: "meetings.zoomBanner") {
        didSet {
            UserDefaults.standard.set(useBanner, forKey: "meetings.zoomBanner")
            if useBanner { screenGranted = CGPreflightScreenCaptureAccess() }
        }
    }
    @Published var readTileFrames = UserDefaults.standard.bool(forKey: "meetings.zoomTileFrames") {
        didSet {
            UserDefaults.standard.set(readTileFrames, forKey: "meetings.zoomTileFrames")
            if readTileFrames { screenGranted = CGPreflightScreenCaptureAccess() }
        }
    }
    private struct Capture: Codable {
        let folder: URL, started: Date
        let existing: Set<String>
        var sourceID: String?
    }
    private let fm = FileManager.default
    private let announcements = ZoomAnnouncements()
    private let notice = MeetingNotice()
    private var capture: Capture?
    @Published private(set) var chatStatus = ""
    private var chatMonitor: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    @Published private var pending: [URL] = []
    @Published private var processing: URL?
    @Published private var publishedResult: URL?
    @Published private var lastProcessingError: String?

    enum ResultStatus {
        case queued, processing, ready, missingAudio
        case failed(String)
    }

    var latestResult: ResultStatus? {
        guard let lastFolder, capture?.folder != lastFolder else { return nil }
        if processing == lastFolder { return .processing }
        if pending.contains(lastFolder) { return .queued }
        if let lastProcessingError { return .failed(lastProcessingError) }
        if publishedResult == lastFolder { return .ready }
        if !hasAudio(lastFolder) { return .missingAudio }
        return .failed("Обработка не завершилась. Можно запустить её повторно.")
    }

    var latestMeetingDate: Date? { lastFolder.flatMap(Self.meetingDate) }
    var transcriptDate: Date? { publishedResult.flatMap(Self.meetingDate) }
    var copiesEarlierMeeting: Bool { publishedResult != lastFolder }

    private static func meetingDate(_ folder: URL) -> Date? {
        // The directory starts with an ISO 8601 UTC stamp with dashes in the time.
        let stamp = folder.lastPathComponent.prefix(20)
        let time = stamp.dropFirst(11).replacingOccurrences(of: "-", with: ":")
        return ISO8601DateFormatter().date(from: String(stamp.prefix(11)) + time)
    }
    private var activeFile: URL { directory.appending(path: "active.json") }

    var canChangeEnabled: Bool { !recording && !busy && processing == nil && pending.isEmpty }

    func setEnabled(_ value: Bool) {
        guard canChangeEnabled, enabled != value else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: "meetings.enabled")
        if value { restore() }
    }

    init(directory: URL, restoreSessions: Bool) {
        self.directory = directory
        self.restoreSessions = restoreSessions
        if restoreSessions, let data = try? Data(contentsOf: profilesFile),
           let profiles = try? JSONDecoder().decode([String: [[Float]]].self, from: data) { savedVoices = profiles }
        if enabled { restore() }
    }

    private func restore() {
        guard restoreSessions else { return }
        Log.info("встречи: доступ к управлению у запущенной сборки: \(controlGranted)")
        let dirs = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let sessions = dirs.filter { $0.lastPathComponent.hasPrefix("20") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        lastFolder = sessions.last
        lastProcessingError = lastFolder.flatMap { folder in
            let file = folder.appending(path: "error.txt")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let oldPrefix = "Обработка прервана. "
            if text.contains("В Spokenly → Transcribe File выбери локальную Parakeet TDT или Whisper (.bin)") {
                return "Прежняя версия отклонила модель Spokenly. Теперь можно повторить расшифровку с выбранной моделью."
            }
            let reason = text.hasPrefix(oldPrefix) ? String(text.dropFirst(oldPrefix.count)) : text
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        publishedResult = sessions.last { fm.fileExists(atPath: $0.appending(path: "meeting.txt").path) }
        if let data = try? Data(contentsOf: activeFile), let saved = try? JSONDecoder().decode(Capture.self, from: data) {
            capture = saved
            lastFolder = saved.folder
            recording = true
            status = "Сеанс восстановлен. Проверь запись в Spokenly."
            startMonitor()
        }
        for dir in sessions where fm.fileExists(atPath: dir.appending(path: "pending").path) && dir != capture?.folder {
            pending.append(dir)
        }
        runQueue()
    }

    private let controlHint = "Разреши управление для установленной SalaryFlow.app в Privacy & Security → Device Control and Data Access (Универсальный доступ)."

    func refreshControl() {
        screenGranted = CGPreflightScreenCaptureAccess()
        controlGranted = AXIsProcessTrusted()
        if controlGranted && status == controlHint { status = "" }
    }

    func toggle() {
        guard !busy, enabled || recording else { return }
        MeetingIndicator.shared.dismissReminder()
        controlGranted = MeetingAX.permission()
        guard controlGranted else {
            status = controlHint
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do { if recording { try await stop() } else { try await start() } }
            catch {
                status = error.localizedDescription
                if recording { notice.show("Проверь остановку записи", detail: status) }
            }
        }
    }

    private func spokenPID(launch: Bool) async throws -> pid_t {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "app.spokenly").first {
            return app.processIdentifier
        }
        guard launch, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.spokenly") else {
            throw MeetingIssue("Spokenly не запущен.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        return app.processIdentifier
    }

    private func sourceIDs() -> Set<String> {
        let files = (try? fm.contentsOfDirectory(atPath: recordings.path)) ?? []
        let suffix = "-system.wav"
        return Set(files.compactMap {
            guard $0.hasSuffix(suffix) else { return nil }
            let id = String($0.dropLast(suffix.count))
            return UUID(uuidString: id) == nil ? nil : id
        })
    }

    private func start() async throws {
        stopWindowTask?.cancel()
        status = "Запускаю запись Spokenly…"
        let pid = try await spokenPID(launch: true)
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let dir = directory.appending(path: "\(stamp)-\(UUID().uuidString.prefix(6))")
        let state = Capture(folder: dir, started: now, existing: sourceIDs())
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data().write(to: dir.appending(path: "zoom.jsonl"))
        try JSONEncoder().encode(state).write(to: activeFile, options: .atomic)
        let command: MeetingAX.CommandResult
        do { command = try await Task.detached { try MeetingAX.record(true, pid: pid) }.value }
        catch {
            try? fm.removeItem(at: activeFile)
            try? fm.removeItem(at: dir)
            throw error
        }
        if command == .opposite {
            try? fm.removeItem(at: activeFile)
            try? fm.removeItem(at: dir)
            throw MeetingIssue("В Spokenly уже идёт запись. Заверши её перед началом нового сеанса.")
        }
        capture = state
        recording = true
        lastProcessingError = nil
        lastFolder = dir
        status = "Жду появления аудиодорожек Spokenly…"
        startMonitor()
    }

    private func bindAudio() throws {
        guard var state = capture else { return }
        let available = sourceIDs().subtracting(state.existing).filter { id in
            let file = recordings.appending(path: id + "-system.wav")
            guard let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate else { return false }
            let delay = created.timeIntervalSince(state.started)
            return delay >= -1 && delay <= 30
        }
        if state.sourceID == nil {
            guard available.count <= 1 else { throw MeetingIssue("Появились две записи Spokenly. Автоматическая привязка неоднозначна.") }
            guard let id = available.first else { return }
            state.sourceID = id
            try JSONEncoder().encode(state).write(to: activeFile, options: .atomic)
            capture = state
        }
        guard let id = state.sourceID else { return }
        for track in ["mic", "system"] {
            let target = state.folder.appending(path: track + ".wav")
            let source = recordings.appending(path: id + "-" + track + ".wav")
            if !fm.fileExists(atPath: target.path), fm.fileExists(atPath: source.path) {
                // Spokenly removes its temporary WAVs on stop. A hard link keeps
                // the same inode, including the final header, without copying a growing file.
                try fm.linkItem(at: source, to: target)
            }
        }
    }

    private func hasAudio(_ dir: URL) -> Bool {
        ["mic.wav", "system.wav"].allSatisfy { fm.fileExists(atPath: dir.appending(path: $0).path) }
    }

    private var savedChat = [MeetingChatMessage]()

    private func readChat(_ directory: URL) async {
        guard let started = capture?.started else { return }
        let snapshot = await Task.detached(priority: .utility) { MeetingChat.snapshot(recordingStart: started) }.value
        guard !Task.isCancelled, capture?.folder == directory else { return }
        guard let snapshot else {
            chatStatus = "Для записи чата открой «Все» (Everyone) в Zoom · сохранено: \(savedChat.count)"
            return
        }
        do {
            let merged = MeetingChat.merged(savedChat, snapshot)
            if merged.count != savedChat.count {
                try JSONEncoder().encode(merged).write(to: directory.appending(path: "chat.json"), options: .atomic)
                savedChat = merged
            }
            chatStatus = "Общий чат открыт · сообщений сохранено: \(savedChat.count)"
        } catch { chatStatus = "Не удалось сохранить чат: " + error.localizedDescription }
    }

    private func startChatMonitor(_ directory: URL) {
        chatMonitor?.cancel()
        chatMonitor = nil
        do { savedChat = try MeetingChat.load(directory) }
        catch { chatStatus = error.localizedDescription; return }
        chatStatus = "Для записи общего чата открой в Zoom вкладку «Все» (Everyone)."
        chatMonitor = Task {
            while !Task.isCancelled && capture?.folder == directory {
                await readChat(directory)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func startMonitor() {
        monitor?.cancel()
        guard let dir = capture?.folder else { return }
        screenGranted = CGPreflightScreenCaptureAccess()
        if (useBanner || readTileFrames) && !screenGranted && MeetingAX.zoomIDs.contains(where: {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }) {
            notice.show("Нет доступа к экрану Zoom", detail: "Запись идёт. Разрешить чтение рамок можно в настройках записи встреч.")
        }
        startChatMonitor(dir)
        monitor = Task {
            var n = 0
            while !Task.isCancelled, capture?.folder == dir {
                do {
                    try bindAudio()
                    if hasAudio(dir) { status = "Идёт запись Spokenly" }
                    else if n >= 5 { status = "Spokenly ещё не создал обе дорожки. Проверь индикатор записи." }
                    if n % 5 == 0 {
                        announcements.refresh()
                        if useBanner || readTileFrames { screenGranted = CGPreflightScreenCaptureAccess() }
                    }
                    var sampleTime = Date()
                    let readTiles = readTileFrames
                    var result = await Task.detached(priority: .utility) { MeetingAX.readZoom(readTiles: readTiles) }.value
                    let rosterTime = Date()
                    let peer = result.solePeer(myName: myZoomName)
                    if result.names.isEmpty, let (name, date) = announcements.latest, abs(date.timeIntervalSinceNow) < 1.3 {
                        result.names = [name]; result.status = "announcement"
                    }
                    if result.names.isEmpty && (useBanner || readTileFrames) && (result.windows > 0 || (readTileFrames && result.status == "no-speaker-label")) {
                        let observed = await MeetingZoomBanner.observe(reading: result, readTiles: readTileFrames)
                        result.names = observed.names
                        result.status = observed.status
                        sampleTime = observed.capturedAt ?? sampleTime
                    }
                    guard !Task.isCancelled, capture?.folder == dir else { return }
                    let sample = ZoomSample(time: sampleTime, names: result.names.sorted(), status: result.status,
                                            windows: result.windows, nodes: result.nodes,
                                            peer: abs(sampleTime.timeIntervalSince(rosterTime)) <= 1.0 ? peer : nil, roster: result.visibleRoster)
                    var bytes = try JSONEncoder().encode(sample)
                    bytes.append(10)
                    let handle = try FileHandle(forWritingTo: dir.appending(path: "zoom.jsonl"))
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: bytes)
                    if let peer = sample.peer, sample.names.isEmpty {
                        zoomStatus = "Собеседник в Zoom: " + peer
                    } else if ["mini-window", "mini-caption"].contains(sample.status), let name = sample.names.first {
                        zoomStatus = "В мини-окне Zoom: " + name
                    } else if sample.status == "sharing-panel", let name = sample.names.first {
                        zoomStatus = "На плавающей плитке Zoom: " + name
                    } else if sample.status == "featured-tile", let name = sample.names.first {
                        zoomStatus = "На крупной плитке Zoom: " + name
                    } else if !sample.names.isEmpty {
                        zoomStatus = (sample.names.count == 1 ? "Zoom: " : "Zoom выделяет несколько участников: ") + sample.names.joined(separator: ", ")
                    } else {
                        switch result.status {
                        case "mini-window-unmatched": zoomStatus = "Zoom свёрнут. Не вижу мини-окно с видео."
                        case "mini-unconfirmed": zoomStatus = "Вижу мини-окно Zoom. Имя пока не подтверждено."
                        case "multiple-featured": zoomStatus = "Zoom увеличил несколько плиток. Жду выделения одного говорящего."
                        case "featured-unconfirmed": zoomStatus = "Вижу крупную плитку. Имя на ней пока не подтверждено."
                        case "featured-muted": zoomStatus = "На крупной плитке выключен микрофон. Жду признака речи."
                        case "screen-permission": zoomStatus = "Разреши Salary Flow запись экрана в системных настройках macOS."
                        case "window-unavailable", "capture-failed": zoomStatus = "Окно встречи Zoom недоступно для чтения."
                        case "tile-window-unmatched": zoomStatus = "Вижу плитки, но не удалось сопоставить их с окном Zoom."
                        case "access-denied": zoomStatus = "Разреши Salary Flow универсальный доступ в macOS."
                        case "zoom-absent": zoomStatus = "Жду Zoom."
                        default:
                            if result.tiles.isEmpty {
                                zoomStatus = "У Zoom нет видимой подписи говорящего."
                            } else {
                                zoomStatus = readTileFrames ? "Вижу плитки (\(result.tiles.count)). Рамка говорящего не найдена." :
                                    "Вижу плитки (\(result.tiles.count)). Можно включить чтение рамки."
                            }
                        }
                    }
                } catch { status = error.localizedDescription }
                n += 1
                try? await Task.sleep(nanoseconds: 650_000_000)
            }
        }
    }

    private func stop() async throws {
        try bindAudio()
        guard let state = capture else { return }
        let linked = hasAudio(state.folder)
        let ids = sourceIDs()
        let owned = state.sourceID.map { ids.contains($0) } ?? false
        let unboundStart = state.sourceID == nil && Date().timeIntervalSince(state.started) <= 30
        let sameRecordingMayStillRun = state.sourceID == nil && ids.subtracting(state.existing).isEmpty &&
            NSRunningApplication.runningApplications(withBundleIdentifier: "app.spokenly").first != nil
        let otherSession = !ids.subtracting(state.existing).subtracting(state.sourceID.map { [$0] } ?? []).isEmpty
        if otherSession && linked {
            // Another meeting was started outside Salary Flow. Finalize ours only
            // after the retained files have stopped growing.
            try await MeetingProcessing.waitForClosedAudio(state.folder)
        } else if !otherSession && (owned || unboundStart || sameRecordingMayStillRun) {
            let pid = try await spokenPID(launch: false)
            let presentation = minimizeSpokenly && linked ? SpokenlyStopWindow(pid: pid) : nil
            let result = try await Task.detached { try MeetingAX.record(false, pid: pid) }.value
            if result == .sent, minimizeSpokenly, let presentation {
                stopWindowTask?.cancel()
                stopWindowTask = Task { await presentation.minimizeNewWindow() }
            }
            if result == .sent && owned {
                // Do not report stopped while Spokenly still writes this session.
                try await MeetingProcessing.waitForClosedAudio(state.folder)
            }
        }
        if chatMonitor != nil { await readChat(state.folder) }
        if linked { try Data().write(to: state.folder.appending(path: "pending"), options: .atomic) }
        try fm.removeItem(at: activeFile)
        monitor?.cancel()
        chatMonitor?.cancel()
        chatMonitor = nil
        announcements.stop()
        recording = false
        capture = nil
        zoomStatus = ""
        lastFolder = state.folder
        status = ""
        if linked {
            enqueue(state.folder)
            notice.show("Аудио сохранено", detail: processing == state.folder ?
                        "Началась расшифровка." : "Встреча ждёт расшифровки.", icon: "waveform")
        } else {
            notice.show("Аудиодорожки не найдены", detail: "Журнал Zoom сохранён.", icon: "exclamationmark.triangle")
        }
    }

    func openFiles() {
        if let lastFolder { NSWorkspace.shared.open(lastFolder) }
    }

    func copyAgain() { copyAgain(withTimecodes: false) }

    func copyAgain(withTimecodes: Bool) {
        guard let dir = publishedResult else { return }
        guard let text = try? MeetingProcessing.readTranscript(dir) else {
            notice.show("Не удалось открыть расшифровку", detail: "Проверь файлы встречи.", icon: "exclamationmark.triangle")
            return
        }
        let ok = deliver(text, from: dir, withTimecodes: withTimecodes)
        let meeting = Self.meetingDate(dir)?.formatted(date: .abbreviated, time: .shortened)
        let detail = meeting.map { "Встреча · " + $0 } ?? "Текст в буфере обмена."
        notice.show(ok ? "Текст скопирован" : "Не удалось скопировать",
                    detail: ok ? detail : "Расшифровка сохранена в файле.", icon: ok ? "doc.on.doc" : "exclamationmark.triangle")
    }
    var canCopy: Bool { publishedResult != nil }
    var canRetry: Bool {
        guard let lastFolder else { return false }
        return hasAudio(lastFolder) && capture?.folder != lastFolder && processing != lastFolder && !pending.contains(lastFolder)
    }
    func retry() {
        guard enabled, canRetry, let dir = lastFolder else { return }
        do { try Data().write(to: dir.appending(path: "pending"), options: .atomic); enqueue(dir) }
        catch { lastProcessingError = "Не удалось запустить обработку. " + error.localizedDescription }
    }
    private func enqueue(_ dir: URL) {
        if !pending.contains(dir) && processing != dir { pending.append(dir) }
        runQueue()
    }
    private func deliver(_ text: String, from directory: URL, withTimecodes: Bool = false) -> Bool {
        let verified = MeetingClipboard.write(withTimecodes ? text : MeetingClipboard.textForCopy(text))
        Log.info("встречи: \(directory.lastPathComponent), запись текста в буфер \(verified ? "подтверждена" : "не подтверждена")")
        return verified
    }
    private func runQueue() {
        guard enabled, processing == nil, !pending.isEmpty else { return }
        let dir = pending.removeFirst()
        processing = dir
        let prepareProfiles = useSavedVoices
        let selectedEngine = engine
        let saved = prepareProfiles ? savedVoices : [:]
        Task {
            do {
                let (text, examples, limitedTiming) = try await Task.detached(priority: .utility) {
                    try await MeetingProcessing.process(dir, engine: selectedEngine, saved: saved, prepareProfiles: prepareProfiles)
                }.value
                if dir.lastPathComponent >= (publishedResult?.lastPathComponent ?? "") {
                    publishedResult = dir
                    stopPreview()
                    voiceExamples = useSavedVoices ? examples : [:]
                    examplesDirectory = dir
                }
                if dir == lastFolder { lastProcessingError = nil }
                let verified = deliver(text, from: dir)
                let delivery = verified ? "Текст скопирован в буфер обмена." : "Текст сохранён в файле встречи."
                if limitedTiming {
                    notice.show("Имена могут быть пропущены", detail: delivery + " Spokenly вернул дорожку без таймкодов реплик.")
                } else {
                    notice.show("Расшифровка готова", detail: delivery, icon: verified ? "checkmark.circle" : "doc.text")
                }
            } catch {
                let reason = error.localizedDescription
                if dir == lastFolder { lastProcessingError = reason }
                Log.warn("встречи: \(dir.lastPathComponent), обработка прервана: \(reason)")
                notice.show("Не удалось расшифровать встречу",
                            detail: "Аудио сохранено. Причина указана в панели.",
                            icon: "exclamationmark.triangle")
                try? reason.write(to: dir.appending(path: "error.txt"), atomically: true, encoding: .utf8)
            }
            try? fm.removeItem(at: dir.appending(path: "pending"))
            processing = nil
            runQueue()
        }
    }
}
