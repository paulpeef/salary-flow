import AppKit
import CoreText

func checkZoomTiles(_ check: (String, Bool) -> Void) {
    var reminder = RecordingReminder()
    func due(_ time: TimeInterval, _ service: String? = "Zoom", preview: Bool = false, recording: Bool = false) -> Bool {
        reminder.isDue(service: service, preview: preview, recording: recording, now: time)
    }
    check("предпросмотр не запускает отсчёт", !due(0, preview: true) && !due(200))
    check("напоминание через две минуты", !due(319.9) && due(320) && due(330))
    reminder.dismiss()
    check("крестик действует до конца звонка", !due(500) && !due(510, nil))
    check("ручная запись исключает напоминание и после остановки", !due(520) && !due(530, recording: true) && !due(700))
    check("смена сервиса запускает новый отсчёт", !due(710, "Meet") && due(830, "Meet"))
    check("новый звонок того же сервиса", !due(840, nil) && !due(850, "Meet") && due(970, "Meet"))

    var devices = CallDevices()
    devices.read("Mute, currently unmuted", zoom: true)
    devices.read("Start Video (⌘⇧V)", zoom: true)
    check("кнопки Zoom описывают обратное действие", devices.mic == [true] && devices.camera == [false])
    var meet = CallDevices()
    meet.read("Mute", zoom: false)
    check("кнопка выключения звука участника Meet пропущена", meet.mic.isEmpty)
    meet.read("Включить микрофон (⌘D)", zoom: false)
    meet.read("Turn off camera (⌘E)", zoom: false)
    meet.read("Leave call", zoom: false)
    check("Meet сообщает независимые состояния", meet.mic == [false] && meet.camera == [true] && meet.leave)
    meet.read("Turn off microphone", zoom: false)
    check("противоречивые показания остаются неопределёнными", meet.mic.count == 2)
    for (label, zoom) in [("Stop Share (⌘⇧S)", true), ("Stop presenting", false), ("Остановить демонстрацию", true)] {
        var call = CallDevices()
        call.read(label, zoom: zoom)
        check("своя демонстрация: " + label, call.sharing && call.mic.isEmpty && call.camera.isEmpty)
    }
    for label in ["Share Screen", "Present now", "Alex is presenting", "Stop participant sharing"] {
        var call = CallDevices()
        call.read(label, zoom: true)
        check("нет признака своей демонстрации: " + label, !call.sharing)
    }
    for (label, mic, cam): (String, Bool, Bool) in [
        ("Zoom Meeting, your audio is muted, your video is on", false, true),
        ("Zoom Meeting, your audio is unmuted, your video is off", true, false),
        ("Конференция, звук выключен, видео включено", false, true)
    ] {
        var state = CallDevices()
        state.read(label, zoom: true)
        check("Zoom сообщает состояние звонка в заголовке " + label, state.mic == [mic] && state.camera == [cam])
    }
    var toolbar = CallDevices()
    toolbar.read("Audio, Audio unmuted", zoom: true)
    toolbar.read("Video started", zoom: true)
    check("плавающая панель Zoom при включённых устройствах", toolbar.mic == [true] && toolbar.camera == [true])
    var preview = CallDevices()
    preview.read("Always show this preview when joining", zoom: true)
    preview.read("Video: Video started.", zoom: true)
    check("камера в окне предпросмотра Zoom", preview.preview && preview.camera == [true])
    var continuity = IndicatorContinuity()
    _ = continuity.update(("Zoom", preview), now: 10)
    check("окно сохраняется при перестройке Zoom", continuity.update(nil, now: 11)?.1.camera == [true])
    check("потерянная кнопка кратко сохраняет состояние", continuity.update(("Zoom", CallDevices(preview: true)), now: 12)?.1.camera == [true])
    check("потерянная кнопка становится неизвестной", continuity.update(("Zoom", CallDevices(preview: true)), now: 14)?.1.camera == [])
    var stopped = CallDevices(camera: [false], preview: true)
    _ = continuity.update(("Zoom", stopped), now: 15)
    stopped.camera = [true]
    check("возврат камеры принимается сразу", continuity.update(("Zoom", stopped), now: 16)?.1.camera == [true])
    check("после выхода виджет скрывается", continuity.update(nil, now: 21) == nil)
    var mini = CallDevices()
    mini.read("Show full meeting window", zoom: true)
    check("мини-окно Zoom сохраняет индикатор", mini.miniWindow)
    check("команда разворачивания Zoom на русском", ZoomMeetingWindow.isExpandCommand("Выйти из минимального представления"))
    check("кнопки устройств не разворачивают Zoom", !ZoomMeetingWindow.isExpandCommand("Start video"))
    let miniFrame = CGRect(x: 648, y: 156, width: 240, height: 135)
    func kind(_ title: String = "", layer: Int = 3, frame: CGRect = miniFrame, menu: Bool = true,
              enabled: Bool = true, layout: MeetingAX.Layout? = nil) -> MeetingZoomBanner.Panel? {
        MeetingZoomBanner.panelKind(title: title, layer: layer, frame: frame, layout: layout, miniView: menu, readTiles: enabled)
    }
    check("безымянное окно Zoom в минимальном режиме без AX-плиток", kind() == .mini)
    check("одного размера окна Zoom недостаточно", kind(menu: false) == nil)
    check("вспомогательные окна Zoom пропускаются", kind("zoom workplace") == nil && kind(layer: 0) == nil &&
          kind(frame: CGRect(x: 0, y: 0, width: 300, height: 40)) == nil)
    check("проверка мини-окна отключается вместе с чтением плиток", kind(enabled: false) == nil)
    check("плавающее окно при демонстрации распознаётся отдельно", kind("zoom floating video window", menu: false) == .sharing)
    var miniLayout = MeetingAX.Layout(pid: 1, frame: miniFrame, complete: true)
    miniLayout.inspect(role: "AXMenuButton", labels: ["Показать полноэкранное окно конференции"])
    check("кнопка разворачивания в самом окне", kind(menu: false, layout: miniLayout) == .mini)
    let parsed = MeetingAX.tileName(role: "Video render", labels: ["Example Person, Computer audio unmuted, Video on"])
    check("из плитки Zoom читается только имя", parsed == "Example Person")
    check("строка списка участников не считается плиткой",
          MeetingAX.tileName(role: "AXRow", labels: ["Example Person, Computer audio unmuted, Video on"]) == nil)

    // Deliberately different global and local coordinates, with synthetic pixels
    // in top-to-bottom order as returned by screen capture.
    let window = CGRect(x: -320, y: 90, width: 300, height: 240)
    let a = CGRect(x: 15, y: 12, width: 120, height: 76)
    let b = CGRect(x: 152, y: 140, width: 116, height: 80)
    let tiles = [("A", a), ("B", b)].map {
        MeetingAX.Tile(name: $0.0, frame: $0.1.offsetBy(dx: window.minX, dy: window.minY), windowFrame: window, pid: 1)
    }
    let large = MeetingAX.Tile(name: "C", frame: CGRect(x: -300, y: 100, width: 270, height: 140), windowFrame: window, pid: 1)
    let other = MeetingAX.Tile(name: "D", frame: large.frame.offsetBy(dx: 1, dy: 1), windowFrame: window, pid: 1)
    let thumbnails = [a,b].enumerated().map { index, rect in
        MeetingAX.Tile(name: String(index), frame: CGRect(x: window.minX + CGFloat(index) * 145, y: window.minY + 155,
                         width: rect.width, height: rect.height), windowFrame: window, pid: 1)
    }
    check("равная галерея не выделяет докладчика", MeetingZoomBanner.featuredTiles(tiles, window: window).isEmpty)
    check("единственная увеличенная плитка", MeetingZoomBanner.featuredTiles(thumbnails + [large], window: window).map(\.name) == ["C"])
    check("два увеличенных докладчика неоднозначны", MeetingZoomBanner.featuredTiles(thumbnails + [large, other], window: window).count == 2)
    var layout = MeetingAX.Layout(pid: 1, frame: window)
    layout.inspect(role: "AXButton", labels: ["Switch to speaker/gallery/multi-speaker view"])
    check("команда смены раскладки не указывает текущий режим", layout.viewMode == nil)
    layout.inspect(role: "AXButton", labels: ["View options, Multi-speaker"])
    layout.inspect(role: "AXButton", labels: ["Request captions, 6 of 14, not pinned"])
    check("закрепление кнопки не мешает определять докладчика", !layout.fixedVideo)
    layout.complete = true
    for (name, mode): (String, MeetingAX.Layout.ViewMode) in [("Speaker", .speaker), ("Gallery", .gallery),
        ("Dynamic gallery", .dynamicGallery), ("Immersive", .immersive), ("Multi-speaker", .multiSpeaker)] {
        layout.inspect(role: "AXButton", labels: ["View options, " + name])
        check("раскладка " + name, layout.viewMode == mode && layout.canUseFeaturedTile == (mode == .speaker))
    }
    var multi = layout
    multi.mainMeeting = true
    let imageWidth = 600, imageHeight = 480
    let ctx = CGContext(data: nil, width: imageWidth, height: imageHeight, bitsPerComponent: 8, bytesPerRow: imageWidth * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(gray: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
    let stageTile = MeetingAX.Tile(name: "Example Person", frame: large.frame, windowFrame: window, pid: 1)
    let label = NSAttributedString(string: stageTile.name, attributes: [
        .font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.white
    ])
    ctx.textPosition = CGPoint(x: (large.frame.minX - window.minX + 8) * 2,
                               y: (window.maxY - large.frame.maxY + 8) * 2)
    CTLineDraw(CTLineCreateWithAttributedString(label), ctx)
    let screenshot = ctx.makeImage()!
    let miniContext = CGContext(data: nil, width: 480, height: 270, bitsPerComponent: 8, bytesPerRow: 480 * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    miniContext.setFillColor(gray: 0, alpha: 1)
    miniContext.fill(CGRect(x: 0, y: 0, width: 480, height: 270))
    func miniSpeaker() -> String? {
        MeetingZoomBanner.floatingSpeaker(in: miniContext.makeImage()!, window: miniFrame, tiles: [], layout: nil)
    }
    check("имя из прошлого кадра не переносится на пустое видео", miniSpeaker() == nil)
    miniContext.textPosition = CGPoint(x: 14, y: 14)
    CTLineDraw(CTLineCreateWithAttributedString(label), miniContext)
    check("подпись мини-окна 240×135 читается без дерева плиток", miniSpeaker() == stageTile.name)
    miniContext.textPosition = CGPoint(x: 240, y: 156)
    CTLineDraw(CTLineCreateWithAttributedString(label), miniContext)
    check("две подписи в мини-окне неоднозначны", miniSpeaker() == nil)
    func observe(_ layout: MeetingAX.Layout, _ stage: [MeetingAX.Tile]? = nil) -> MeetingZoomBanner.Observation? {
        MeetingZoomBanner.featuredObservation(in: screenshot, window: window, tiles: thumbnails + (stage ?? [stageTile]), layout: layout)
    }
    check("Multi-speaker: одна крупная подписанная плитка без рамки", observe(multi)?.names == [stageTile.name])
    let small = CGContext(data: nil, width: 300, height: 240, bitsPerComponent: 8, bytesPerRow: 300 * 4,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    small.interpolationQuality = .high
    small.draw(screenshot, in: CGRect(x: 0, y: 0, width: 300, height: 240))
    check("Multi-speaker: мелкая подпись в уменьшенном кадре",
          MeetingZoomBanner.featuredObservation(in: small.makeImage()!, window: window, tiles: thumbnails + [stageTile], layout: multi)?.names == [stageTile.name])
    check("Multi-speaker: другое имя на крупной плитке", observe(multi, [large])?.status == "featured-unconfirmed")
    check("Multi-speaker: два крупных участника", observe(multi, [stageTile,other])?.status == "multiple-featured")
    check("Multi-speaker: равные плитки", observe(multi, []) == nil)
    var guarded = multi
    guarded.muted = [stageTile.name]
    check("Multi-speaker: выключенный микрофон", observe(guarded)?.status == "featured-muted")
    guarded = multi; guarded.fixedVideo = true
    check("Multi-speaker: закреплённое видео", observe(guarded) == nil)
    guarded = multi; guarded.sharing = true
    check("Multi-speaker: демонстрация экрана", observe(guarded) == nil)
    guarded = multi; guarded.complete = false
    check("Multi-speaker: неполные данные Zoom", observe(guarded) == nil)
    let sideTile = MeetingAX.Tile(name: "A", frame: CGRect(x: -65, y: 115, width: 44, height: 50), windowFrame: window, pid: 1)
    let stage = MeetingAX.Tile(name: "C", frame: CGRect(x: -320, y: 100, width: 240, height: 180), windowFrame: window, pid: 1)
    check("Speaker с одной боковой миниатюрой", MeetingZoomBanner.featuredTiles([stage,sideTile], window: window, speakerView: true).map(\.name) == ["C"])
    check("Speaker со скрытыми миниатюрами", MeetingZoomBanner.featuredTiles([stage], window: window, speakerView: true).map(\.name) == ["C"])
    check("одиночная миниатюра не считается сценой", MeetingZoomBanner.featuredTiles([sideTile], window: window, speakerView: true).isEmpty)
    var panel = MeetingAX.Layout(pid: 1, frame: window, roster: ["C": .on], floating: true, complete: true)
    func floatingName(_ tiles: [MeetingAX.Tile]) -> String? {
        MeetingZoomBanner.floatingSpeaker(in: screenshot, window: window, tiles: tiles, layout: panel)
    }
    check("плавающее окно во время шэринга отдаёт имя без рамки и видимой подписи", floatingName([stage]) == "C")
    check("миниатюра в плавающем окне не определяет говорящего", floatingName([sideTile]) == nil)
    panel.roster["A"] = .on
    check("несколько участников в плавающем окне не определяют говорящего", floatingName([stage, sideTile]) == nil)
    panel.roster.removeValue(forKey: "A")
    panel.fixedVideo = true
    check("закреплённое плавающее видео не определяет говорящего", floatingName([stage]) == nil)
    panel.fixedVideo = false
    panel.muted = ["C"]
    check("выключенный микрофон в плавающем окне не определяет говорящего", floatingName([stage]) == nil)
    panel.muted.removeAll()
    panel.viewMode = .gallery
    check("галерея в плавающем окне не определяет говорящего по одной плитке", floatingName([stage]) == nil)
    panel.viewMode = nil
    panel.complete = false
    check("неполные данные плавающего окна не определяют говорящего", floatingName([stage]) == nil)
    check("имя из отдельного значения Accessibility", MeetingAX.statusName(role: "AXStaticText", description: "Active speaker", value: "Мария") == "Мария")
    check("имя участника без признака речи не используется", MeetingAX.statusName(role: "AXGroup", description: "Participant", value: "Мария") == nil)
    layout.inspect(role: "AXGroup", labels: ["Example Person, Pinned"])
    check("распознаны режим и закрепление", layout.viewMode == .multiSpeaker && layout.fixedVideo)
    func read(frames: [CGRect], solid: Bool = false, occluded: CGRect = .null, confirmed: Bool = false, findOutlines: Bool = false) -> Set<String> {
        let w = 600, h = 480
        var bytes = [UInt8](repeating: 0, count: w*h*4)
        for y in 0..<h {
            for x in 0..<w {
                let p = CGPoint(x: CGFloat(x)/2, y: CGFloat(y)/2)
                if !occluded.contains(p), frames.contains(where: { $0.contains(p) && (solid || !$0.insetBy(dx: 3, dy: 3).contains(p)) }) {
                    let i = (w*y+x)*4
                    bytes[i] = 175; bytes[i+1] = 238; bytes[i+2] = 30
                }
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4*w,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        if findOutlines {
            let found = MeetingZoomBanner.outlineRects(in: image, window: window)
            return Set(found.compactMap { outline in
                tiles.first(where: { $0.frame == outline })?.name
            })
        }
        return MeetingZoomBanner.highlighted(in: image, window: window, tiles: tiles, captionConfirmed: confirmed)
    }
    check("рамка верхней плитки на Retina", read(frames: [a]) == ["A"])
    check("рамка нижней плитки на Retina", read(frames: [b]) == ["B"])
    check("смещение плитки при демонстрации", read(frames: [a.offsetBy(dx: -8, dy: 6)]) == ["A"])
    check("обе рамки дают неоднозначное наблюдение", read(frames: [a,b]) == ["A","B"])
    check("зелёный фон не считается рамкой", read(frames: [a], solid: true).isEmpty)
    let covered = CGRect(x: a.minX + a.width * 0.61, y: 0, width: 100, height: 100)
    check("закрытая справа рамка с подтверждённой подписью", read(frames: [a], occluded: covered, confirmed: true) == ["A"])
    check("частичная рамка требует видимой подписи", read(frames: [a], occluded: covered).isEmpty)
    check("заливка с подписью не считается частичной рамкой", read(frames: [a], solid: true, occluded: covered, confirmed: true).isEmpty)
    check("геометрия двух зелёных контуров извлекается из пикселей", read(frames: [a,b], findOutlines: true) == ["A","B"])
    check("зелёная заливка не образует отдельный тонкий контур", read(frames: [a], solid: true, findOutlines: true).isEmpty)
    check("без рамки имя не назначается", read(frames: []).isEmpty)
}
