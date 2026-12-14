import SwiftUI

struct MeetingBlock: View {
    @ObservedObject var recorder = MeetingRecorder.shared
    var body: some View {
        if recorder.enabled && recorder.showInPanel {
            MeetingControls(recorder: recorder)
        }
    }
}

struct MeetingSettings: View {
    @AppStorage(MeetingIndicator.clickPreference) private var openZoomOnClick = true
    @AppStorage(MeetingIndicator.preference) private var showDevices = true
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        Form {
            Section("Во время звонка") {
                Toggle("Показывать состояние звонка у чёлки", isOn: $showDevices)
                if showDevices {
                    Text("Zoom и Google Meet. Янтарный фон слева означает, что включён микрофон. Зелёный справа загорается при включённой камере. Значок дисплея рядом с камерой серый в ожидании и фиолетовый во время показа экрана. Перечёркнутый значок означает, что устройство выключено.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Выводить окно Zoom на передний план по клику на индикатор", isOn: $openZoomOnClick)
                        .onChange(of: openZoomOnClick) { _, _ in MeetingIndicator.shared.refreshClickTargets() }
                    if !AXIsProcessTrusted() {
                        Button("Разрешить универсальный доступ") { _ = MeetingAX.permission() }
                    }
                }
            }
            Section("Запись встреч") {
                Toggle("Включить запись встреч", isOn: Binding(get: { recorder.enabled }, set: recorder.setEnabled))
                    .disabled(!recorder.canChangeEnabled)
                if !recorder.canChangeEnabled {
                    Text("Выключить функцию можно после завершения записи и обработки.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if recorder.enabled {
                    Toggle("Показывать в панели", isOn: $recorder.showInPanel)
                    if showDevices {
                        Text("Серая кнопка слева от микрофона запускает запись. Во время записи она красная. Нажмите ещё раз, чтобы остановить.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if recorder.enabled {
                Section("Расшифровка встреч") {
                    Picker("Модель", selection: $recorder.engine) {
                        ForEach(MeetingProcessing.Engine.allCases, id: \.self) { engine in
                            Text(engine.title).tag(engine)
                        }
                    }
                    .disabled(!recorder.canChangeEnabled)
                    if recorder.engine == .spokenly {
                        Text("Для подписей говорящих выбери в Spokenly модель с таймкодами слов, например Parakeet Ultra.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Spokenly записывает звук. Wavo расшифровывает его на Mac. Если модели ещё не установлены, выполни команду в Терминале.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("wavo pull " + recorder.engine.rawValue + " gigaam-vad")
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    Toggle("Сворачивать окно расшифровки после записи", isOn: $recorder.minimizeSpokenly)
                    MeetingControls(recorder: recorder, details: true)
                }
                Section("Говорящий в Zoom") {
                    if recorder.readTileFrames || recorder.useBanner {
                        Text(recorder.screenGranted ? "Доступ к экрану разрешён" : "Для чтения рамок и подписей нужен доступ к экрану.")
                        if !recorder.screenGranted {
                            Button("Разрешить доступ к экрану", action: recorder.requestScreenAccess)
                        }
                    }
                    TextField("Моё имя в Zoom", text: $recorder.myZoomName)
                        .help("Имя в списке участников помогает определить собеседника в звонке один на один.")
                    MeetingTileToggle(recorder: recorder)
                    Toggle("Читать подпись в верхней части окна Zoom", isOn: $recorder.useBanner)
                    Text("Кадры обрабатываются на Mac. В журнал попадают время и найденные имена.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                MeetingExtraSettings(recorder: recorder)
            }
        }
        .formStyle(.grouped)
    }
}

private struct MeetingTileToggle: View {
    @ObservedObject var recorder: MeetingRecorder

    var body: some View {
        Toggle("Читать рамку говорящего в Zoom", isOn: $recorder.readTileFrames)
            .help("Salary Flow читает рамку, подпись на единственной увеличенной плитке и имя в плавающем видеоокне Zoom.")
    }
}

private struct MeetingControls: View {
    @ObservedObject var recorder: MeetingRecorder
    var details = false
    @State private var showingRecordingDetails = false

    var body: some View {
        if details {
            controls
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("Запись встреч")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .fixedSize()
                    Spacer(minLength: 0)
                    if let status = panelStatus {
                        Button {
                            showingRecordingDetails = true
                        } label: {
                            Label(status.title, systemImage: status.icon)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .foregroundStyle(status.tint)
                        }
                        .buttonStyle(.plain)
                        .help("Подробности встречи")
                        .popover(isPresented: $showingRecordingDetails) {
                            recordingDetails.padding(12).frame(width: 300, alignment: .leading)
                        }
                    }
                }
                .frame(height: 16)
                HStack(spacing: 5) {
                    chip(recorder.recording ? "Остановить" : "Записать",
                         icon: recorder.recording ? "stop.fill" : "record.circle",
                         active: recorder.recording, run: recorder.toggle)
                        .disabled(recorder.busy)
                        .accessibilityLabel(recorder.recording ? "Остановить запись" : "Записать встречу")
                    chip(recorder.canCopy && recorder.copiesEarlierMeeting ? "Скопировать предыдущую" : "Скопировать расшифровку",
                         icon: "doc.on.doc", run: recorder.copyAgain)
                        .disabled(!recorder.canCopy)
                        .help(copyHint)
                        .accessibilityLabel(copyHint)
                        .contextMenu { copyWithTimecodes }
                }
            }
        }
    }

    private var panelStatus: (title: String, icon: String, tint: Color)? {
        if recorder.recording { return ("Идёт запись", "info.circle", .red) }
        switch recorder.latestResult {
        case .failed: return ("Ошибка расшифровки", "exclamationmark.triangle", .orange)
        case .missingAudio: return ("Нет аудиодорожек", "exclamationmark.triangle", .orange)
        case .processing: return ("Идёт расшифровка", "waveform", .accentColor)
        case .queued: return ("В очереди", "clock", .secondary)
        case .ready, nil:
            if !recorder.status.isEmpty { return (recorder.status, "info.circle", .secondary) }
            if let date = recorder.transcriptDate {
                return (date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Fmt.uiLocale)), "clock", .secondary)
            }
            return nil
        }
    }

    private var copyHint: String {
        guard recorder.canCopy else { return "Расшифровка появится после обработки встречи" }
        let title = recorder.copiesEarlierMeeting ? "Скопировать предыдущую расшифровку" : "Скопировать расшифровку"
        guard let date = recorder.transcriptDate else { return title }
        return title + " · " + date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Fmt.uiLocale))
    }

    private var copyWithTimecodes: some View {
        Button("Скопировать с тайм-кодами") { recorder.copyAgain(withTimecodes: true) }
            .disabled(!recorder.canCopy)
    }

    private func chip(_ title: String, icon: String, active: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 9)).frame(width: 11)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(active ? Color.red.opacity(0.15) : Color.primary.opacity(0.06), in: Capsule())
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }

    private var recordingDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let result = recorder.latestResult { resultCard(result) }
            if !recorder.status.isEmpty { Text(recorder.status) }
            if let date = recorder.transcriptDate {
                LabeledContent(recorder.copiesEarlierMeeting ? "Предыдущая расшифровка" : "Расшифровка") {
                    Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                }
            }
            if recorder.recording {
                if !recorder.zoomStatus.isEmpty { Text(recorder.zoomStatus) }
                if !recorder.chatStatus.isEmpty { Text(recorder.chatStatus) }
                MeetingTileToggle(recorder: recorder)
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        let result = recorder.latestResult
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                action(recorder.recording ? "Остановить запись" : "Записать встречу",
                       icon: recorder.recording ? "stop.circle.fill" : "waveform.circle",
                       run: recorder.toggle)
                    .disabled(recorder.busy)
                if recorder.canCopy {
                    action(recorder.copiesEarlierMeeting ? "Скопировать предыдущую расшифровку" : "Скопировать расшифровку",
                           icon: "doc.on.doc", date: recorder.transcriptDate, run: recorder.copyAgain)
                        .contextMenu { copyWithTimecodes }
                }
            }
            if let result {
                resultCard(result)
            }
            if !recorder.status.isEmpty {
                Text(recorder.status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if recorder.recording, !recorder.zoomStatus.isEmpty {
                Text(recorder.zoomStatus).font(.caption).lineLimit(2)
            }
            if recorder.recording, !recorder.chatStatus.isEmpty {
                Text(recorder.chatStatus).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(recorder.controlGranted ? "Доступ к управлению разрешён" : "У этой сборки нет доступа к управлению")
                Button("Проверить") { recorder.refreshControl() }
            }
            .font(.caption)
            .onAppear { recorder.refreshControl() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                recorder.refreshControl()
            }
            HStack {
                Button("Файлы встречи") { recorder.openFiles() }.disabled(recorder.lastFolder == nil)
                Button("Повторить расшифровку") { recorder.retry() }.disabled(!recorder.canRetry)
            }
        }
    }

    private func action(_ title: String, icon: String, date: Date? = nil,
                        run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 19)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .fixedSize(horizontal: false, vertical: true)
                    if let date {
                        Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func resultCard(_ result: MeetingRecorder.ResultStatus) -> some View {
        switch result {
        case .ready:
            // The dated copy action already shows the available transcript.
            EmptyView()
        case .queued:
            statusRow("В очереди на расшифровку", detail: "Аудио сохранено.", icon: "clock")
        case .processing:
            statusRow("Идёт расшифровка", detail: "Текст появится здесь после обработки.", icon: "waveform", tint: .accentColor)
        case .missingAudio:
            statusRow("Аудиодорожки не найдены", detail: "Сохранён журнал Zoom.", icon: "exclamationmark.triangle", tint: .orange)
        case .failed(let reason):
            statusRow("Не удалось расшифровать", detail: reason, icon: "exclamationmark.triangle", tint: .orange, retry: true)
        }
    }

    private func statusRow(_ title: String, detail: String, icon: String, tint: Color = .secondary,
                           retry: Bool = false) -> some View {
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 19)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(title).fixedSize().fontWeight(.semibold)
                        Spacer(minLength: 0)
                        meetingDate
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).fontWeight(.semibold)
                        meetingDate
                    }
                }
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if retry && !details && recorder.canRetry {
                    Button("Повторить расшифровку") { recorder.retry() }
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var meetingDate: some View {
        if let date = recorder.latestMeetingDate {
            Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

}
