import AppKit
import SwiftUI
import ApplicationServices

struct CallDevices: Equatable {
    var mic = Set<Bool>()
    var camera = Set<Bool>()
    var sharing = false
    var leave = false
    var preview = false

    mutating func read(_ label: String, zoom: Bool) {
        // AX labels often append a keyboard shortcut or a second description.
        let action = label.lowercased().components(separatedBy: CharacterSet(charactersIn: ",(\n")).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if zoom {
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
            guard main || floating || result.sharing else { continue }
            inMeeting = inMeeting || main || floating || controls.sharing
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

private final class MenuBandPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class MeetingIndicator {
    static let shared = MeetingIndicator()
    static let preference = "showMeetingDeviceIndicator"
    private var panel: NSPanel?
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

    private func display(_ badge: Badge?) {
        guard let badge,
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else {
            panel?.orderOut(nil)
            previous = nil
            return
        }
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let gap = max(0, (right?.minX ?? screen.frame.midX) - (left?.maxX ?? screen.frame.midX))
        let height = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : NSStatusBar.system.thickness
        let wing: CGFloat = 46
        let rightWidth = badge.devices.sharing ? wing + 30 : wing
        let size = CGSize(width: wing + gap + rightWidth, height: height)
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
        let band = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : NSStatusBar.system.thickness
        let frame = CGRect(x: (left?.maxX ?? screen.frame.midX) - wing,
                           y: screen.frame.maxY - (height + band) / 2, width: size.width, height: height)
        let resized = panel.frame.size != size
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if badge != previous || resized {
            let content = AnyView(MeetingBeads(devices: badge.devices, service: badge.service,
                                                wing: wing, gap: gap)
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
    }

}

private struct MeetingBeads: View {
    let devices: CallDevices
    let service: String
    let wing, gap: CGFloat
    private let amber = Color(red: 1, green: 0.65, blue: 0.32)
    private let green = Color(red: 0.37, green: 0.89, blue: 0.63)
    private let purple = Color(red: 0.77, green: 0.60, blue: 1)
    private let quiet = Color(white: 0.46)
    private var camOn: Bool { devices.camera == [true] }
    private var micOn: Bool { devices.mic == [true] }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let beadH = min(21, h - 4)
            let mid = h * 0.56
            let micX = wing - 21
            let camX = wing + gap + 21
            let shareX = camX + 30
            let joined = camOn && devices.sharing
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let a = micOn ? amber : quiet
                    let b = camOn ? green : quiet
                    let tint = GraphicsContext.Shading.linearGradient(
                        Gradient(stops: [
                            .init(color: a.opacity(0), location: 0), .init(color: a, location: 0.09),
                            .init(color: a, location: 0.40), .init(color: b, location: 0.60),
                            .init(color: b, location: camX / size.width),
                            .init(color: devices.sharing ? purple : b, location: 0.97),
                            .init(color: (devices.sharing ? purple : b).opacity(0), location: 1)
                        ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
                    func trace(_ active: Bool, _ draw: (inout Path) -> Void) {
                        var path = Path()
                        draw(&path)
                        ctx.stroke(path, with: tint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round,
                                                                         dash: active ? [] : [0.7, 3]))
                    }
                    let bottom = h - 0.7
                    let r = min(7, gap / 2)
                    let right = wing + gap
                    for left in [true, false] {
                        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                            CGPoint(x: left ? x : right + wing - x, y: y)
                        }
                        trace(left ? micOn : camOn) { p in
                            p.move(to: point(0, 2))
                            p.addLine(to: point(wing - 9, 2))
                            p.addQuadCurve(to: point(wing - 1, 11), control: point(wing - 1, 2))
                            p.addLine(to: point(wing - 1, bottom - 8))
                            p.addQuadCurve(to: point(wing + r, bottom), control: point(wing - 1, bottom))
                            p.addLine(to: point(wing + gap / 2, bottom))
                        }
                        trace(left ? micOn : camOn) { p in
                            p.move(to: point(micX - 8, 2))
                            p.addQuadCurve(to: point(micX, mid - beadH / 2 + 1), control: point(micX, 2))
                        }
                    }
                    if devices.sharing {
                        trace(true) { p in
                            p.move(to: CGPoint(x: right + wing, y: 2))
                            p.addLine(to: CGPoint(x: size.width, y: 2))
                        }
                        trace(true) { p in
                            p.move(to: CGPoint(x: shareX + 8, y: 2))
                            p.addQuadCurve(to: CGPoint(x: shareX, y: mid - beadH / 2 + 1),
                                           control: CGPoint(x: shareX, y: 2))
                        }
                    }
                }
                .accessibilityHidden(true)
                if joined {
                    JoinedBeads().fill(LinearGradient(colors: [green, Color(red: 0.52, green: 0.83, blue: 0.84),
                                                               Color(red: 0.63, green: 0.71, blue: 0.96), purple],
                                                      startPoint: .leading, endPoint: .trailing))
                        .frame(width: 56, height: beadH).position(x: (camX + shareX) / 2, y: mid)
                }
                device("mic", values: devices.mic).frame(width: 26, height: beadH)
                    .background(micOn ? amber : .clear, in: Capsule()).position(x: micX, y: mid)
                device("video", values: devices.camera).frame(width: 26, height: beadH)
                    .background(camOn && !joined ? green : .clear, in: Capsule()).position(x: camX, y: mid)
                if devices.sharing {
                    Image(systemName: "display").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black).frame(width: 26, height: beadH)
                        .background(joined ? .clear : purple, in: Capsule()).position(x: shareX, y: mid)
                        .accessibilityLabel(service + ", вы показываете экран")
                }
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
            .foregroundStyle(state == true ? Color.black : Color.gray)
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
