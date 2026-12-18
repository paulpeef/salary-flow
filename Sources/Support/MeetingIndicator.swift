import AppKit
import SwiftUI
import ApplicationServices

struct CallDevices: Equatable {
    var mic = Set<Bool>()
    var camera = Set<Bool>()
    var sharing = false
    var leave = false
    var preview = false
    var miniWindow = false

    mutating func read(_ label: String, zoom: Bool) {
        // AX labels often append a keyboard shortcut or a second description.
        let action = label.lowercased().components(separatedBy: CharacterSet(charactersIn: ",(\n")).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if zoom {
            if ZoomMeetingWindow.isExpandCommand(label) { miniWindow = true }
            for part in label.lowercased().components(separatedBy: CharacterSet(charactersIn: ",.:;\n")) {
                switch part.trimmingCharacters(in: .whitespaces) {
                case "your audio is muted", "audio muted", "currently muted", "your audio is not connected",
                     "сейчас звук отключен", "звук выключен", "аудиоустройство не подключено": mic.insert(false)
                case "your audio is unmuted", "audio unmuted", "currently unmuted", "звук включен", "сейчас звук включен": mic.insert(true)
                case "your video is on", "video started", "видео запущено", "видео включено": camera.insert(true)
                case "your video is off", "video stopped", "видео остановлено", "видео выключено": camera.insert(false)
                default: break
                }
            }
        }
        if zoom, action == "always show this preview when joining" || action == "всегда показывать окно предварительного просмотра при подключении" {
            preview = true
        }
        switch action {
        case "mute", "mute my audio", "mute audio", "выключить мой звук": if zoom { mic.insert(true) }
        case "unmute", "unmute my audio", "unmute audio", "включить мой звук": if zoom { mic.insert(false) }
        case "turn off microphone", "выключить звук", "выключить микрофон": mic.insert(true)
        case "turn on microphone", "включить звук", "включить микрофон": mic.insert(false)
        case "stop video", "turn off my video", "выключить мое видео", "turn off camera", "остановить видео", "выключить видео", "выключить камеру": camera.insert(true)
        case "start video", "start my video", "включить мое видео", "turn on camera", "начать видео", "включить видео", "включить камеру": camera.insert(false)
        case "stop share", "stop sharing", "stop presenting", "you are presenting", "you're presenting",
             "you are screen sharing", "остановить демонстрацию", "остановить демонстрацию экрана",
             "прекратить показ", "остановить показ", "вы показываете экран": sharing = true
        case "leave call", "выйти из звонка", "завершить звонок", "покинуть встречу": leave = true
        default: break
        }
    }
}

// Zoom briefly removes controls while rebuilding its video surface.
struct IndicatorContinuity {
    private var lastCall: (service: String, devices: CallDevices)?
    private var seen: TimeInterval = 0
    private var micSeen: TimeInterval = 0
    private var cameraSeen: TimeInterval = 0

    mutating func update(_ sample: (String, CallDevices)?, now: TimeInterval) -> (String, CallDevices)? {
        guard let (service, current) = sample else {
            if now - seen < 4 { return lastCall }
            lastCall = nil
            return nil
        }
        var devices = current
        if let lastCall, lastCall.service == service, lastCall.devices.preview == current.preview {
            if current.mic.isEmpty, now - micSeen < 3 { devices.mic = lastCall.devices.mic }
            if current.camera.isEmpty, now - cameraSeen < 3 { devices.camera = lastCall.devices.camera }
        }
        if !current.mic.isEmpty { micSeen = now }
        if !current.camera.isEmpty { cameraSeen = now }
        seen = now
        lastCall = (service, devices)
        return lastCall
    }
}

private enum CallProbe {
    static let browsers = ["com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser"]

    static func sample() -> (String, CallDevices)? {
        guard AXIsProcessTrusted() else { return nil }
        var firstCall: (String, CallDevices)?
        for id in MeetingAX.zoomIDs + browsers {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 0.15)
                if MeetingAX.zoomIDs.contains(id) {
                    if let devices = zoomCall(root) {
                        if devices.sharing { return ("Zoom", devices) }
                        if devices.preview || firstCall == nil { firstCall = ("Zoom", devices) }
                    }
                    continue
                }
                for window in MeetingAX.children(root, "AXWindows") {
                    guard MeetingAX.text(window, "AXTitle").localizedCaseInsensitiveContains("meet") else { continue }
                    let devices = inspect(window, zoom: false)
                    if devices.sharing { return ("Meet", devices) }
                    if firstCall == nil, devices.leave { firstCall = ("Meet", devices) }
                }
            }
        }
        return firstCall
    }

    private static func zoomCall(_ root: AXUIElement) -> CallDevices? {
        var result = CallDevices(sharing: zoomShareFrameVisible())
        var inMeeting = result.sharing
        var windows = MeetingAX.children(root, "AXWindows")
        if result.sharing {
            for helper in NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.CptHost") {
                let host = AXUIElementCreateApplication(helper.processIdentifier)
                AXUIElementSetMessagingTimeout(host, 0.15)
                windows += MeetingAX.children(host, "AXWindows")
            }
        }
        if let extras = MeetingAX.element(root, "AXExtrasMenuBar") {
            for icon in MeetingAX.children(extras) {
                for key in ["AXTitle", "AXDescription", "AXValue"] {
                    result.read(MeetingAX.text(icon, key), zoom: true)
                }
            }
        }
        for window in windows {
            if dismissAudioTip(window) { continue }
            let identifier = MeetingAX.text(window, "AXIdentifier").lowercased()
            let title = MeetingAX.text(window, "AXTitle").lowercased()
            let main = identifier == "zm.meeting.window.main"
            let floating = title == "zoom floating video window" || identifier.contains("meeting.toolbar")
            guard main || floating || !["zoom workplace", "settings", "настройки"].contains(title) else { continue }
            let controls = inspect(window, zoom: true)
            // Before joining, the app menu can still describe the last call.
            // The preview checkbox and device controls belong to this window.
            if controls.preview { return controls }
            guard main || floating || controls.miniWindow || result.sharing else { continue }
            inMeeting = inMeeting || main || floating || controls.miniWindow || controls.sharing
            result.mic.formUnion(controls.mic)
            result.camera.formUnion(controls.camera)
            result.sharing = result.sharing || controls.sharing
        }
        // The Meeting menu also exposes local commands with the toolbar hidden.
        if let bar = MeetingAX.element(root, "AXMenuBar"),
           let meeting = MeetingAX.children(bar).first(where: {
               ["meeting", "конференция"].contains(MeetingAX.text($0, "AXTitle").lowercased())
           }) {
            var menu = CallDevices()
            for submenu in MeetingAX.children(meeting) {
                for item in MeetingAX.children(submenu) where MeetingAX.value(item, "AXEnabled") as? Bool == true {
                    menu.read(MeetingAX.text(item, "AXTitle"), zoom: true)
                }
            }
            if menu.miniWindow { inMeeting = true }
            if !menu.mic.isEmpty { result.mic = menu.mic; inMeeting = true }
            if !menu.camera.isEmpty { result.camera = menu.camera; inMeeting = true }
        }
        return inMeeting ? result : nil
    }

    // Zoom draws this tip in a small floating window. Only dismiss a close
    // button in that same window, never the window's standard close control.
    private static func dismissAudioTip(_ window: AXUIElement) -> Bool {
        guard let rect = MeetingAX.frame(window), rect.width <= 540, rect.height <= 110 else { return false }
        var nodes = [window]
        var index = 0
        var tip = false
        var close: AXUIElement?
        while index < nodes.count {
            let node = nodes[index]
            index += 1
            let role = MeetingAX.text(node, "AXRole")
            let labels = ["AXTitle", "AXDescription", "AXValue"].map {
                MeetingAX.text(node, $0).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            }
            tip = tip || labels.contains { $0.hasPrefix("set up professional audio in") ||
                $0.hasPrefix("настроить профессиональное качество звука в") }
            if role == "AXButton", MeetingAX.text(node, "AXSubrole") != "AXCloseButton",
               labels.contains(where: { ["close", "dismiss", "закрыть", "скрыть"].contains($0) }) {
                close = node
            }
            nodes.append(contentsOf: MeetingAX.children(node).prefix(32 - nodes.count))
        }
        guard tip, let close else { return false }
        return AXUIElementPerformAction(close, kAXPressAction as CFString) == .success
    }

    private static func zoomShareFrameVisible() -> Bool {
        let suspects = [CaptureSuspect("CptHost", .sharingFrame)]
        let running = ProcessList.all()
        guard CaptureDetector.needsWindowList(suspects: suspects, running: running) else { return false }
        return CaptureDetector.verdict(suspects: suspects, running: running,
                                       windowOwners: WindowCensus.onscreenOwners()).capture != nil
    }

    private static func inspect(_ window: AXUIElement, zoom: Bool) -> CallDevices {
        var devices = CallDevices()
        if zoom {
            devices.read(MeetingAX.text(window, "AXTitle"), zoom: true)
            devices.read(MeetingAX.text(window, "AXDescription"), zoom: true)
        }
        var previewLabels = CallDevices()
        var queue = [(window, zoom)]
        var index = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 1.2
        while index < queue.count, index < 600, ProcessInfo.processInfo.systemUptime < deadline {
            let (node, inside) = queue[index]
            index += 1
            let role = MeetingAX.text(node, "AXRole")
            var relevant = inside
            if role == "AXWebArea", !zoom {
                guard let url = MeetingAX.value(node, "AXURL") as? URL, url.host == "meet.google.com" else { continue }
                relevant = true
            }
            if zoom, ["AXGroup", "AXImage", "AXStaticText"].contains(role) {
                for key in ["AXDescription", "AXTitle", "AXValue"] {
                    previewLabels.read(MeetingAX.text(node, key), zoom: true)
                }
            }
            // Participant controls and chat content do not describe our devices.
            if ["AXTable", "AXOutline", "AXList", "AXRow", "AXTextArea", "AXMenu", "AXStaticText"].contains(role) { continue }
            if relevant, ["AXButton", "AXCheckBox", "AXToggleButton", "AXMenuButton", "AXPopUpButton"].contains(role) {
                for key in zoom ? ["AXTitle", "AXDescription", "AXValue"] : ["AXTitle", "AXDescription", "AXHelp"] {
                    devices.read(MeetingAX.text(node, key), zoom: zoom)
                }
                if !zoom { continue }
            }
            for child in MeetingAX.children(node).prefix(600 - queue.count) {
                queue.append((child, relevant))
            }
        }
        if devices.preview || previewLabels.preview {
            devices.preview = true
            if devices.camera.isEmpty { devices.camera = previewLabels.camera }
            if devices.mic.isEmpty { devices.mic = previewLabels.mic }
        }
        return devices
    }
}

enum ZoomMeetingWindow {
    static func isExpandCommand(_ label: String) -> Bool {
        let text = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["show full meeting window", "show full meeting", "exit minimal view", "exit minimal video", "show meeting",
                "показать полноэкранное окно конференции",
                "back to meeting", "открыть окно конференции на полный экран", "выйти из минимального видео",
                "выйти из минимального представления", "показать конференцию", "вернуться к конференции"].contains(text)
    }

    static func exitMiniViewItem(in root: AXUIElement) -> AXUIElement? {
        guard let bar = MeetingAX.element(root, "AXMenuBar"),
              let meeting = MeetingAX.children(bar).first(where: {
                  ["meeting", "конференция"].contains(MeetingAX.text($0, "AXTitle").lowercased())
              }) else { return nil }
        for menu in MeetingAX.children(meeting) {
            if let item = MeetingAX.children(menu).first(where: {
                isExpandCommand(MeetingAX.text($0, "AXTitle")) && MeetingAX.value($0, "AXEnabled") as? Bool == true
            }) { return item }
        }
        return nil
    }

    private static func isMain(_ window: AXUIElement) -> Bool {
        MeetingAX.text(window, "AXIdentifier") == "zm.meeting.window.main"
    }

    private static func bringForward(_ app: NSRunningApplication) {
        app.unhide()
        app.activate(options: [])
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private static func raise(_ window: AXUIElement, app: NSRunningApplication) {
        if MeetingAX.value(window, "AXMinimized") as? Bool == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        bringForward(app)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    private static func expandButton(in window: AXUIElement) -> AXUIElement? {
        let floating = MeetingAX.text(window, "AXTitle").lowercased() == "zoom floating video window"
        var queue = [window]
        var index = 0
        while index < queue.count {
            let node = queue[index]
            index += 1
            let role = MeetingAX.text(node, "AXRole")
            if ["AXButton", "AXMenuButton"].contains(role) {
                let keys = floating ? ["AXTitle", "AXDescription", "AXHelp"] : ["AXTitle", "AXDescription"]
                if keys.contains(where: { key in
                    let label = MeetingAX.text(node, key)
                    return isExpandCommand(label) || (floating && ["expand", "развернуть"].contains(label.lowercased()))
                }) { return node }
                continue
            }
            if ["AXTable", "AXList", "AXWebArea", "AXStaticText", "AXMenu"].contains(role) { continue }
            queue.append(contentsOf: MeetingAX.children(node).prefix(160 - queue.count))
        }
        return nil
    }

    private static func expand(_ control: AXUIElement, root: AXUIElement, app: NSRunningApplication) -> Bool {
        bringForward(app)
        let result = AXUIElementPerformAction(control, kAXPressAction as CFString)
        guard result == .success || result == .cannotComplete else { return false }
        for _ in 0..<15 {
            Thread.sleep(forTimeInterval: 0.1)
            if let main = MeetingAX.children(root, "AXWindows").first(where: isMain) {
                raise(main, app: app)
                return true
            }
        }
        return false
    }

    static func show() {
        guard AXIsProcessTrusted() else { return }
        for app in MeetingAX.zoomIDs.flatMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0) }) {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.25)
            if let exit = exitMiniViewItem(in: root), expand(exit, root: root, app: app) { return }
            let windows = MeetingAX.children(root, "AXWindows")
            // The hidden main window can coexist with the floating video window.
            // Leave mini mode first, then resolve the newly restored AX window.
            for window in windows where !isMain(window) {
                guard !["zoom workplace", "settings", "настройки"].contains(MeetingAX.text(window, "AXTitle").lowercased()),
                      let control = expandButton(in: window) else { continue }
                if expand(control, root: root, app: app) { return }
            }
            if let main = windows.first(where: isMain) {
                raise(main, app: app)
                return
            }
            if let bar = MeetingAX.element(root, "AXMenuBar"),
               let windowMenu = MeetingAX.children(bar).first(where: {
                   ["window", "окно"].contains(MeetingAX.text($0, "AXTitle").lowercased())
               }) {
                for menu in MeetingAX.children(windowMenu) {
                    if let item = MeetingAX.children(menu).first(where: {
                        ["zoom meeting", "конференция zoom"].contains(MeetingAX.text($0, "AXTitle").lowercased())
                    }) {
                        bringForward(app)
                        if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success { return }
                    }
                }
            }
        }
    }
}

struct RecordingReminder {
    private var service: String?
    private var started: TimeInterval = 0
    private var dismissed = false

    mutating func dismiss() { dismissed = true }

    mutating func isDue(service: String?, preview: Bool, recording: Bool, now: TimeInterval) -> Bool {
        let active = preview ? nil : service
        if active != self.service {
            self.service = active
            started = now
            dismissed = false
        }
        if recording { dismiss() }
        return active != nil && !dismissed && now - started >= 120
    }
}

private struct RecordingPrompt: View {
    let start: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: start) {
                Label("Начать запись?", systemImage: "record.circle")
                    .font(.headline)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Закрыть до конца звонка")
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .fixedSize()
    }
}

private final class RecordingPromptHost: NSHostingView<RecordingPrompt> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class MeetingClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct MeetingRecordingButton: View {
    @ObservedObject var recorder: MeetingRecorder

    var body: some View {
        let title = recorder.busy ? "Запись встречи обрабатывается" :
            (recorder.recording ? "Остановить запись встречи" : "Записать встречу")
        Button(action: recorder.toggle) {
            Color.clear
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(recorder.busy || !recorder.enabled)
        .accessibilityLabel(title)
        .help(recorder.status.isEmpty ? title : "\(title)\n\(recorder.status)")
    }
}

private final class RecordingButtonHost: NSHostingView<MeetingRecordingButton> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class MenuBandPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class MeetingIndicator {
    static let shared = MeetingIndicator()
    static let preference = "showMeetingDeviceIndicator"
    static let clickPreference = "openZoomMeetingOnIndicatorClick"
    private var clickEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.clickPreference) as? Bool ?? true
    }
    func refreshClickTargets() {
        display(previous)
    }

    private var panel: NSPanel?
    private var recordingPanel: NSPanel?
    private var reminder = RecordingReminder()
    private var prompt: NSPanel?
    private var clickPanels: [NSPanel] = []
    private var opening = false
    private var hosting: NSHostingView<AnyView>?
    private var continuity = IndicatorContinuity()
    private var previous: Badge?
    private var polling: Task<Void, Never>?

    private struct Badge: Equatable {
        let service: String
        let devices: CallDevices
    }

    func start() {
        guard polling == nil else { return }
        polling = Task {
            while !Task.isCancelled {
                let enabled = UserDefaults.standard.object(forKey: Self.preference) as? Bool ?? true
                let result = enabled ? await Task.detached(priority: .utility) { CallProbe.sample() }.value : nil
                if !enabled { continuity = IndicatorContinuity() }
                let visible = continuity.update(result, now: ProcessInfo.processInfo.systemUptime)
                display(visible.map { Badge(service: $0.0, devices: $0.1) })
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    func dismissReminder() {
        reminder.dismiss()
        prompt?.orderOut(nil)
    }

    private func updateReminder(_ badge: Badge?, on screen: NSScreen?) {
        let recorder = MeetingRecorder.shared
        let due = reminder.isDue(service: badge?.service, preview: badge?.devices.preview ?? false,
                                 recording: recorder.recording, now: ProcessInfo.processInfo.systemUptime)
        guard due, let screen, recorder.enabled, !recorder.busy else {
            prompt?.orderOut(nil)
            return
        }
        if prompt == nil {
            let view = RecordingPromptHost(rootView: RecordingPrompt(start: { [weak self] in
                guard self?.prompt?.isVisible == true, recorder.enabled, !recorder.busy, !recorder.recording else { return }
                recorder.toggle()
            }, dismiss: { [weak self] in self?.dismissReminder() }))
            let window = NSPanel(contentRect: CGRect(origin: .zero, size: view.fittingSize),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.level = .statusBar
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.contentView = view
            prompt = window
        }
        guard let prompt else { return }
        let origin = CGPoint(x: screen.visibleFrame.minX + 16, y: screen.visibleFrame.maxY - prompt.frame.height - 16)
        if prompt.frame.origin != origin { prompt.setFrameOrigin(origin) }
        if !prompt.isVisible { prompt.orderFrontRegardless() }
    }

    private func display(_ badge: Badge?) {
        let targetScreen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
        updateReminder(badge, on: targetScreen)
        guard let badge, let screen = targetScreen else {
            clickPanels.forEach { $0.orderOut(nil) }
            recordingPanel?.orderOut(nil)
            panel?.orderOut(nil)
            previous = nil
            return
        }
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let gap = max(0, (right?.minX ?? screen.frame.midX) - (left?.maxX ?? screen.frame.midX))
        let band = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : NSStatusBar.system.thickness
        // Leave room for the stroke and its contrast edge below the physical cutout.
        let height = band + (gap > 0 ? 3 : 0)
        let wing: CGFloat = 76
        let size = CGSize(width: 2 * wing + gap, height: height)
        let panel = self.panel ?? {
            let p = MenuBandPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.title = "Индикаторы встречи"
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            self.panel = p
            return p
        }()
        let frame = CGRect(x: (left?.maxX ?? screen.frame.midX) - wing,
                           y: screen.frame.maxY - height, width: size.width, height: height)
        let resized = panel.frame.size != size
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if badge != previous || resized {
            let content = AnyView(LiveMeetingBeads(recorder: .shared, devices: badge.devices, service: badge.service,
                                                wing: wing, gap: gap, band: band)
                .frame(width: size.width, height: size.height)
                .animation(.easeInOut(duration: 0.20), value: badge.devices))
            if let hosting {
                hosting.rootView = content
            } else {
                let view = NSHostingView(rootView: content)
                view.sizingOptions = []
                hosting = view
                panel.contentView = view
            }
            previous = badge
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if MeetingRecorder.shared.enabled {
            let rect = CGRect(x: frame.minX + wing - 51 - 15, y: frame.maxY - band * 0.56 - 12,
                              width: 30, height: 24)
            showRecordingButton(in: rect, beside: panel)
        } else {
            recordingPanel?.orderOut(nil)
        }
        if badge.service == "Zoom", clickEnabled {
            // Separate hit windows leave the notch and the line over other apps click-through.
            let y = frame.maxY - band * 0.56 - 12
            let hitRects = [
                CGRect(x: frame.minX + wing - 36, y: y, width: 30, height: 24),
                CGRect(x: frame.minX + wing + gap + 4, y: y, width: 64, height: 24)
            ]
            for (i, rect) in hitRects.enumerated() {
                if clickPanels.count == i {
                    let hit = MenuBandPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                            backing: .buffered, defer: false)
                    hit.title = "Открыть окно встречи Zoom"
                    hit.isOpaque = false
                    hit.backgroundColor = NSColor.black.withAlphaComponent(0.01)
                    hit.hasShadow = false
                    hit.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
                    hit.collectionBehavior = panel.collectionBehavior
                    let button = MeetingClickButton(title: "", target: self, action: #selector(openMeeting))
                    button.isBordered = false
                    button.isTransparent = true
                    button.setAccessibilityLabel(hit.title)
                    button.toolTip = hit.title
                    hit.contentView = button
                    clickPanels.append(hit)
                }
                let hit = clickPanels[i]
                if hit.frame != rect { hit.setFrame(rect, display: false) }
                if !hit.isVisible { hit.orderFrontRegardless() }
            }
        } else {
            clickPanels.forEach { $0.orderOut(nil) }
        }
    }

    @objc private func openMeeting() {
        guard clickEnabled, !opening else { return }
        opening = true
        Task {
            await Task.detached(priority: .userInitiated) { ZoomMeetingWindow.show() }.value
            opening = false
        }
    }

    private func showRecordingButton(in rect: CGRect, beside indicator: NSPanel) {
        let hit = recordingPanel ?? {
            let hit = MenuBandPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
            hit.title = "Запись встречи"
            hit.isOpaque = false
            // Keep the transparent hit window in WindowServer hit testing.
            hit.backgroundColor = NSColor.black.withAlphaComponent(0.01)
            hit.hasShadow = false
            hit.level = NSWindow.Level(rawValue: indicator.level.rawValue + 1)
            hit.collectionBehavior = indicator.collectionBehavior
            let host = RecordingButtonHost(rootView: MeetingRecordingButton(recorder: .shared))
            host.sizingOptions = []
            hit.contentView = host
            recordingPanel = hit
            return hit
        }()
        if hit.frame != rect { hit.setFrame(rect, display: false) }
        if !hit.isVisible { hit.orderFrontRegardless() }
    }

}

private struct LiveMeetingBeads: View {
    @ObservedObject var recorder: MeetingRecorder
    let devices: CallDevices
    let service: String
    let wing, gap, band: CGFloat

    var body: some View {
        MeetingBeads(devices: devices, service: service, wing: wing, gap: gap, band: band,
                     showsRecord: recorder.enabled, recording: recorder.recording, busy: recorder.busy)
            .animation(.easeInOut(duration: 0.20), value: recorder.recording)
    }
}

struct MeetingBeads: View {
    let devices: CallDevices
    let service: String
    let wing, gap, band: CGFloat
    let showsRecord, recording, busy: Bool
    private let red = Color(red: 0.95, green: 0.23, blue: 0.26)
    private let amber = Color(.sRGB, red: 1, green: 146 / 255, blue: 48 / 255)
    private let green = Color(.sRGB, red: 49 / 255, green: 209 / 255, blue: 88 / 255)
    private let purple = Color(red: 0.77, green: 0.60, blue: 1)
    private let quiet = Color(white: 0.46)
    private var camOn: Bool { devices.camera == [true] }
    private var micOn: Bool { devices.mic == [true] }

    var body: some View {
        GeometryReader { _ in
            let h = band
            let beadH = min(21, h - 4)
            let mid = h * 0.56
            let micX = wing - 21
            let camX = wing + gap + 21
            let recordX = micX - 30
            let shareX = camX + 30
            let joined = camOn && devices.sharing
            let leftJoined = showsRecord && recording && micOn
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let a = micOn ? amber : quiet
                    let b = camOn ? green : quiet
                    let leftColor = showsRecord ? (recording ? red : quiet) : a
                    let shareColor = devices.sharing ? purple : quiet
                    let tint = GraphicsContext.Shading.linearGradient(
                        Gradient(stops: [
                            .init(color: leftColor.opacity(0), location: 0),
                            .init(color: leftColor, location: recordX / size.width),
                            .init(color: a, location: micX / size.width),
                            .init(color: a, location: (wing + 0.08 * gap) / size.width),
                            .init(color: b, location: (wing + 0.92 * gap) / size.width),
                            .init(color: b, location: camX / size.width),
                            .init(color: shareColor, location: shareX / size.width),
                            .init(color: shareColor.opacity(0), location: 1)
                        ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
                    var rimInk = Path()
                    var rimShadow = Path()
                    func trace(_ active: Bool, bottomEdge: Bool = false, _ draw: (inout Path) -> Void) {
                        var path = Path()
                        draw(&path)
                        var stroke = StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: active ? [] : [0.7, 3])
                        if bottomEdge {
                            // Composite the whole rim once. Drawing each segment's shadow
                            // over the previous segment's color leaves a dark dot at the join.
                            rimInk = rimInk.union(path.strokedPath(stroke))
                            if gap > 0 {
                                stroke.lineWidth = 2.4
                                rimShadow = rimShadow.union(path.strokedPath(stroke))
                            }
                        } else {
                            ctx.stroke(path, with: tint, style: stroke)
                        }
                    }
                    let bottom = gap > 0 ? band + 1.5 : band - 0.7
                    let r = min(7, gap / 2)
                    let right = wing + gap
                    let feather = micOn != camOn ? gap * 0.36 : 0
                    let middle = wing + gap / 2
                    for left in [true, false] {
                        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                            CGPoint(x: left ? x : right + wing - x, y: y)
                        }
                        trace(left ? micOn : camOn, bottomEdge: true) { p in
                            p.move(to: point(30, 2))
                            p.addLine(to: point(wing - 9, 2))
                            p.addQuadCurve(to: point(wing - 1, 11), control: point(wing - 1, 2))
                            p.addLine(to: point(wing - 1, bottom - 8))
                            p.addQuadCurve(to: point(wing + r, bottom), control: point(wing - 1, bottom))
                            p.addLine(to: point(wing + gap / 2 - feather, bottom))
                        }
                        trace(left ? micOn : camOn) { p in
                            p.move(to: point(micX - 8, 2))
                            p.addQuadCurve(to: point(micX, mid - beadH / 2 + 1), control: point(micX, 2))
                        }
                    }
                    if feather > 0 {
                        // Grow each dash from the muted side until the round caps meet.
                        // Draw the transition as one path so the joins stay even on light windows.
                        let count = max(1, Int((2 * feather / 3.7).rounded()))
                        let pitch = 2 * feather / CGFloat(count)
                        let direction: CGFloat = micOn ? -1 : 1
                        let start = middle - direction * feather
                        trace(true, bottomEdge: true) { p in
                            for index in 0..<count {
                                let t = CGFloat(index) / CGFloat(max(1, count - 1))
                                let smooth = t * t * (3 - 2 * t)
                                let length = min(pitch, 0.7 + (pitch - 0.7) * smooth)
                                let x = start + direction * pitch * CGFloat(index)
                                p.move(to: CGPoint(x: x, y: bottom))
                                p.addLine(to: CGPoint(x: x + direction * length, y: bottom))
                            }
                        }
                    }
                    if gap > 0 {
                        var edge = ctx
                        edge.clip(to: Path(CGRect(x: 0, y: band, width: size.width, height: size.height - band)))
                        edge.fill(rimShadow, with: .color(.black.opacity(0.64)))
                    }
                    ctx.fill(rimInk, with: tint)
                    func outerBranch(center: CGFloat, side: CGFloat, active: Bool) {
                        trace(active) { p in
                            p.move(to: CGPoint(x: center - side * 5, y: 2))
                            p.addLine(to: CGPoint(x: center + side * 25, y: 2))
                            p.move(to: CGPoint(x: center + side * 8, y: 2))
                            p.addQuadCurve(to: CGPoint(x: center, y: mid - beadH / 2 + 1),
                                           control: CGPoint(x: center, y: 2))
                        }
                    }
                    if showsRecord { outerBranch(center: recordX, side: -1, active: recording) }
                    outerBranch(center: shareX, side: 1, active: devices.sharing)
                }
                .accessibilityHidden(true)
                if leftJoined {
                    JoinedBeads().fill(LinearGradient(colors: [red, amber], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 56, height: beadH).position(x: (recordX + micX) / 2, y: mid)
                }
                if showsRecord {
                    Image(systemName: busy ? "hourglass" : (recording ? "stop.fill" : "record.circle"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(recording ? Color.white : Color.gray)
                        .frame(width: 26, height: beadH)
                        .background(recording && !leftJoined ? red : .clear, in: Capsule())
                        .position(x: recordX, y: mid)
                        .accessibilityHidden(true)
                }
                if joined {
                    JoinedBeads().fill(LinearGradient(colors: [green, Color(red: 0.52, green: 0.83, blue: 0.84),
                                                               Color(red: 0.63, green: 0.71, blue: 0.96), purple],
                                                      startPoint: .leading, endPoint: .trailing))
                        .frame(width: 56, height: beadH).position(x: (camX + shareX) / 2, y: mid)
                }
                device("mic", values: devices.mic).frame(width: 26, height: beadH)
                    .background(micOn && !leftJoined ? amber : .clear, in: Capsule()).position(x: micX, y: mid)
                device("video", values: devices.camera).frame(width: 26, height: beadH)
                    .background(camOn && !joined ? green : .clear, in: Capsule()).position(x: camX, y: mid)
                Image(systemName: "display").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(devices.sharing ? Color.white : Color.gray)
                    .frame(width: 26, height: beadH)
                    .background(devices.sharing && !joined ? purple : .clear, in: Capsule())
                    .position(x: shareX, y: mid)
                    .accessibilityLabel(service + (devices.sharing ? ", вы показываете экран" : ", показ экрана выключен"))
            }
        }
    }

    private func device(_ symbol: String, values: Set<Bool>) -> some View {
        let state = values.count == 1 ? values.first : nil
        let description = symbol == "mic"
            ? (state == true ? "Микрофон включён" : "Микрофон выключен")
            : (state == true ? "Камера включена" : "Камера выключена")
        return Image(systemName: symbol + (state == false ? ".slash.fill" : ".fill"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(state == true ? Color.white : Color.gray)
            .overlay(alignment: .topTrailing) {
                if state == nil {
                    Text("?").font(.system(size: 9, weight: .bold)).background(.black).offset(x: 4, y: -3)
                }
            }
            .accessibilityLabel(state == nil ? (symbol == "mic" ? "Состояние микрофона неизвестно" : "Состояние камеры неизвестно") : description)
    }
}

// A shallow waist keeps the two symbols distinct within one gradient.
private struct JoinedBeads: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.height / 2, w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addCurve(to: CGPoint(x: w-r, y: 0), control1: CGPoint(x: w*0.45, y: h*0.16),
                   control2: CGPoint(x: w*0.55, y: h*0.16))
        p.addArc(center: CGPoint(x: w-r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addCurve(to: CGPoint(x: r, y: h), control1: CGPoint(x: w*0.55, y: h*0.84),
                   control2: CGPoint(x: w*0.45, y: h*0.84))
        p.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}
