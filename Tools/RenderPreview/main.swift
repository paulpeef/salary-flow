import AppKit
import SwiftUI

// Оффскрин-рендер интерфейса в PNG: даёт посмотреть на панель и настройки
// в разных состояниях, не запуская приложение и не занимая экран.
// Запуск: ./Tools/preview.sh

@MainActor
func render<V: View>(_ view: V, to path: String, scale: CGFloat = 2) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = scale
    guard let image = renderer.cgImage else {
        FileHandle.standardError.write(Data("не удалось отрендерить \(path)\n".utf8))
        return
    }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: URL(fileURLWithPath: path))
    print("✓ \(path)  \(image.width)×\(image.height)")
}

/// Рендер через настоящее окно: ImageRenderer не умеет AppKit-контролы
/// (TabView, Picker, DatePicker) и подсовывает вместо них знак «нельзя».
/// Окно живёт за пределами экрана, поэтому ничего не мигает пользователю.
@MainActor
func renderWindow<V: View>(_ view: V, size: CGSize, to path: String, title: String = "Настройки Salary Flow") {
    let window = NSWindow(
        contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: false
    )
    window.title = title
    window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    window.orderFront(nil)

    // Даём SwiftUI разложить контролы.
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))

    // Снимаем не contentView, а рамку окна целиком: заголовок и светофор
    // рисуются именно там, и без них не видно, как заголовок накладывается
    // на содержимое. Раньше это было слепым пятном.
    guard let content = window.contentView?.superview ?? window.contentView,
          let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
        FileHandle.standardError.write(Data("не удалось подготовить буфер для \(path)\n".utf8))
        return
    }
    content.cacheDisplay(in: content.bounds, to: rep)
    guard let data = rep.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: URL(fileURLWithPath: path))
    print("✓ \(path)  \(rep.pixelsWide)×\(rep.pixelsHigh)")
    window.orderOut(nil)
}

@MainActor
func makeModel(_ mutate: (inout AppSettings) -> Void) -> AppModel {
    let model = AppModel()
    var s = AppSettings()
    s.monthlyAmount = 210_000
    s.currencyCode = "RUB"
    s.timeZoneID = "Europe/Moscow"
    s.employmentStart = DayStamp(year: 2026, month: 8, day: 12)
    // Детекторы приватности выключены: иначе снимки зависят от того, идёт ли
    // на этой машине звонок прямо сейчас. Так и вышло 2026-08-17 — все превью
    // отрендерились со спрятанными суммами, потому что у владельца была
    // включена камера, и на значке меню-бара пропали цифры. Приватные
    // состояния показываем явным `hideAmount`, а не совпадением обстоятельств.
    s.privacyOnCamera = false
    s.privacyOnCapture = false
    mutate(&s)
    model.settings = s
    return model
}

/// Отметки настроения для превью. Без них раздел статистики пустой, а проверить
/// надо именно графики и выводы. Данные детерминированные: превью не должно
/// меняться от прогона к прогону, иначе по нему нельзя сравнивать правки.
func demoMoodEntries(reference: Date) -> [MoodEntry] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!

    var seed: UInt64 = 20_260_812
    func random(_ bound: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(bound))
    }

    var entries: [MoodEntry] = []
    for daysBack in stride(from: 70, through: 0, by: -1) {
        guard let day = calendar.date(byAdding: .day, value: -daysBack, to: reference) else { continue }
        let weekday = calendar.component(.weekday, from: day)
        guard (2...6).contains(weekday) else { continue }
        guard random(10) < 6 else { continue }               // отмечают не каждый день

        let stamp = DayStamp(day, in: calendar)
        // Понедельник тяжелее, пятница легче, последние недели тяжелее всех.
        var pool: [MoodKind] = [.good, .good, .tired, .hard, .bored]
        if weekday == 2 { pool += [.tired, .nervous, .angry, .quit] }
        if weekday == 6 { pool += [.good, .flow, .great] }
        if stamp.day >= 21 { pool += [.hard, .bored] }
        if daysBack < 21 { pool += [.tired, .nervous] }

        let kind = pool[random(pool.count)]
        let hour = kind.isPositive ? 11 + random(3) : 15 + random(4)
        let minute = random(60)
        guard let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
              at <= reference else { continue }   // «сегодня» кончается на моменте превью
        let minuteOfDay = hour * 60 + minute
        let fraction = min(1, max(0, Double(minuteOfDay - 600) / 540))

        entries.append(MoodEntry(at: at, kind: kind, day: stamp, minuteOfDay: minuteOfDay,
                                 weekday: weekday, phase: .working, shiftFraction: fraction))
        // Иногда рядом идёт вторая отметка того же захода.
        if !kind.isPositive, random(10) < 4 {
            let second: MoodKind = [.tired, .bored, .nervous, .hard][random(4)]
            if second != kind, let also = calendar.date(byAdding: .minute, value: 3, to: at) {
                entries.append(MoodEntry(at: also, kind: second, day: stamp,
                                         minuteOfDay: minuteOfDay + 3, weekday: weekday,
                                         phase: .working, shiftFraction: fraction))
            }
        }
    }

    // Отметка минуту назад: на панели «14:37» она попадает в окно исправления
    // и видна выделенной, а на вечерней панели того же дня подсветка уже снята,
    // но «отмечено в» осталось — обе половины правила видно в рендере.
    let recent = reference.addingTimeInterval(-60)
    let parts = calendar.dateComponents([.hour, .minute, .weekday], from: recent)
    entries.append(MoodEntry(at: recent, kind: .tired, day: DayStamp(recent, in: calendar),
                             minuteOfDay: (parts.hour ?? 0) * 60 + (parts.minute ?? 0),
                             weekday: parts.weekday ?? 1, phase: .working, shiftFraction: 0.5))
    return entries
}

/// Браузеры для превью. Настоящий список зависит от того, что стоит на машине,
/// где снимают снимок, — а снимки должны быть одинаковыми везде. Пути ведут
/// в «Программы»: где программа есть, в плашку попадёт её настоящая иконка.
/// Заготовки для превью. Шесть штук — предел, и смотреть надо именно на предел:
/// по нему видно, укладываются ли плашки в два ряда и не разъезжается ли облако.
/// Последняя намеренно пустая: так на снимке видно приглушённую плашку.
/// Размеченный кусок для превью — «Zoom» со ссылкой внутри слова, ровно то,
/// что копируют из Slack. Нужен, чтобы на снимке настроек была видна строка
/// заготовки с форматированием: заблокированное поле и подпись под ним.
func demoLinkedRTF() -> Data? {
    let text = NSMutableAttributedString(string: "Личная комната Zoom")
    text.addAttribute(.link, value: URL(string: "https://zoom.us/j/1234567890")!,
                      range: NSRange(location: 0, length: text.length))
    return SnippetRules.rtfData(text)
}

let demoSnippets = [
    Snippet(name: "Zoom", text: "Личная комната Zoom", rich: demoLinkedRTF()),
    Snippet(name: "Почта", text: "ivanov@company.ru"),
    Snippet(name: "Телефон", text: "+7 900 000-00-00"),
    Snippet(name: "Адрес офиса", text: "Москва, ул. Правды, 24, 3 этаж"),
    Snippet(name: "Реквизиты", text: "ООО «Компания», ИНН 7700000000"),
    Snippet(name: "Ещё не заполнил", text: ""),
]

let demoBrowsers = [
    BrowserApp(bundleID: "com.apple.Safari", name: "Safari",
               url: URL(fileURLWithPath: "/Applications/Safari.app")),
    BrowserApp(bundleID: "com.google.Chrome", name: "Google Chrome",
               url: URL(fileURLWithPath: "/Applications/Google Chrome.app")),
    BrowserApp(bundleID: "ru.yandex.desktop.yandex-browser", name: "Yandex",
               url: URL(fileURLWithPath: "/Applications/Yandex.app"))
]

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)

    // Журнал настроения пишем до создания моделей: MoodLog читает файл в init.
    try? FileManager.default.createDirectory(at: MoodLog.fileURL.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    if let data = try? MoodLog.encode(demoMoodEntries(reference: moment(2026, 8, 12, 14, 37))) {
        try? data.write(to: MoodLog.fileURL)
    }

    // Панель в разных состояниях дня.
    let working = makeModel { _ in }
    working.overrideNow(moment(2026, 8, 12, 14, 37))
    render(PanelView(model: working).frame(width: 340), to: "\(outDir)/panel-working.png")

    let evening = makeModel { _ in }
    evening.overrideNow(moment(2026, 8, 12, 21, 5))
    render(PanelView(model: evening).frame(width: 340), to: "\(outDir)/panel-evening.png")

    let weekend = makeModel { _ in }
    weekend.overrideNow(moment(2026, 8, 15, 12, 0))
    render(PanelView(model: weekend).frame(width: 340), to: "\(outDir)/panel-weekend.png")

    let vacation = makeModel {
        $0.ranges = [DayRange(from: DayStamp(year: 2026, month: 8, day: 10),
                              to: DayStamp(year: 2026, month: 8, day: 21),
                              kind: .vacation, note: "Турция")]
    }
    vacation.overrideNow(moment(2026, 8, 12, 14, 37))
    render(PanelView(model: vacation).frame(width: 340), to: "\(outDir)/panel-vacation.png")

    let hidden = makeModel { $0.hideAmount = true }
    hidden.overrideNow(moment(2026, 8, 12, 14, 37))
    render(PanelView(model: hidden).frame(width: 340), to: "\(outDir)/panel-private.png")

    // Второе положение переключателя: месяц наверху и крупно, день — строкой.
    // Высота обоих снимков должна совпадать, иначе панель при переключении
    // поедет — окно меню-бара перерисовывает подложку не в такт с содержимым.
    let monthFirst = makeModel { $0.menuBarTotal = .month }
    monthFirst.overrideNow(moment(2026, 8, 12, 14, 37))
    render(PanelView(model: monthFirst).frame(width: 340), to: "\(outDir)/panel-month-first.png")

    // Панель с блоком выбора браузера: самый длинный вариант панели, по нему
    // видно, помещаются ли плашки и не жмётся ли к ним опрос.
    let withBrowser = makeModel { $0.browserPickerEnabled = true }
    withBrowser.browsers.overrideForPreview(installed: demoBrowsers, current: "com.google.Chrome")
    withBrowser.overrideNow(moment(2026, 8, 12, 14, 37))
    render(PanelView(model: withBrowser).frame(width: 340), to: "\(outDir)/panel-browser.png")

    // Панель с таймером. Снимков четыре, и смотреть на них надо вместе:
    // высота у всех обязана совпасть до пикселя, иначе панель будет прыгать
    // на запуске и на финише таймера — а окно меню-бара перерисовывает
    // подложку не в такт с содержимым.
    let timerStart = moment(2026, 8, 12, 14, 37)
    let timerStates: [(String, TimeInterval, Bool)] = [
        ("running", 29, false),      // идёт: осталось 24:31
        ("paused", 29, true),        // на паузе
        ("blink", 1498, false),      // последние секунды, мигание горит
        ("done", 1501, false),       // «Готово»
    ]

    let timerIdle = makeModel { $0.timerEnabled = true }
    timerIdle.overrideNow(timerStart)
    render(PanelView(model: timerIdle).frame(width: 340), to: "\(outDir)/panel-timer.png")

    for (name, offset, paused) in timerStates {
        let model = makeModel { $0.timerEnabled = true }
        model.overrideNow(timerStart)
        model.startTimer(model.timerPresets[0])
        model.overrideNow(timerStart.addingTimeInterval(offset))
        // Пауза ставится после сдвига времени: иначе на снимке замирали бы
        // нетронутые 25:00 и было бы не видно, что таймер уже шёл.
        if paused { model.pauseTimer() }
        render(PanelView(model: model).frame(width: 340), to: "\(outDir)/panel-timer-\(name).png")
    }

    // Панель с заготовками. Два снимка: обычный вид и вид сразу после нажатия.
    // Высота у них обязана совпасть до пикселя — отметка «скопировано» меняет
    // заливку и значок, но не ширину плашки, иначе облако переносило бы её
    // на другой ряд и панель дёргалась бы на каждое копирование.
    let snippets = makeModel {
        $0.snippetsEnabled = true
        $0.snippets = demoSnippets
    }
    snippets.overrideNow(moment(2026, 8, 12, 14, 37))
    render(PanelView(model: snippets).frame(width: 340), to: "\(outDir)/panel-snippets.png")

    let snippetCopied = makeModel {
        $0.snippetsEnabled = true
        $0.snippets = demoSnippets
    }
    snippetCopied.overrideNow(moment(2026, 8, 12, 14, 37))
    snippetCopied.markSnippetCopiedForPreview(demoSnippets[0].id)
    render(PanelView(model: snippetCopied).frame(width: 340), to: "\(outDir)/panel-snippets-copied.png")

    // Самая длинная панель, какая вообще бывает: включено всё сразу. По ней
    // видно, во что превращается счётчик у того, кто включил каждый блок.
    let everything = makeModel {
        $0.panelOrder = [.snippets, .meetings, .timer, .mood, .browser]
        $0.timerEnabled = true
        $0.snippetsEnabled = true
        $0.snippets = demoSnippets
        $0.browserPickerEnabled = true
    }
    everything.browsers.overrideForPreview(installed: demoBrowsers, current: "com.google.Chrome")
    everything.overrideNow(moment(2026, 8, 12, 14, 37))
    render(PanelView(model: everything).frame(width: 340), to: "\(outDir)/panel-everything.png")

    for scheme in [ColorScheme.light, .dark] {
        render(PanelView(model: everything)
                .background(scheme == .light ? Color.white : Color(white: 0.13))
                .environment(\.colorScheme, scheme),
               to: "\(outDir)/panel-actions-\(scheme == .light ? "light" : "dark").png")
    }

    let indicatorStates = [(false, false, false, false), (true, false, false, true),
                           (false, true, true, false), (true, true, true, true)]
    render(VStack(spacing: 8) {
        ForEach(indicatorStates.indices, id: \.self) { index in
            let (recording, mic, camera, sharing) = indicatorStates[index]
            MeetingBeads(devices: CallDevices(mic: [mic], camera: [camera], sharing: sharing),
                         service: "Zoom", wing: 76, gap: 180, band: 32,
                         showsRecord: true, recording: recording, busy: false)
                .frame(width: 332, height: 35)
        }
    }.padding(8).background(Color.black), to: "\(outDir)/call-indicators.png")

    // Значок строки меню. Саму строку оффскрин не воспроизвести, а вот метку
    // с каплей и цифрами — можно, и это единственный способ увидеть свою
    // картинку рядом с текстом до установки: подогнана ли высота, не вылезает
    // ли капля над строкой, отличима ли приглушённая от полной.
    // Цвет и подложка заданы явно: в настоящей строке меню их даёт система,
    // а оффскрин рисует метку системным цветом по прозрачному фону — на нём
    // не видно ни текста, ни того, совпадают ли капля и цифры по высоте.
    for (name, source) in [("working", working), ("evening", evening), ("private", hidden)] {
        render(MenuBarLabel(model: source)
                .foregroundStyle(.black)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color(white: 0.92)),
               to: "\(outDir)/menubar-\(name).png", scale: 8)
    }

    // Таймер в строке меню: оба циферблата во всех состояниях. Выбирать
    // между кольцом и стрелкой можно только глазами — на тринадцати точках
    // никакое рассуждение не заменяет снимка.
    for (dialName, dial) in [("ring", TimerDial.ring), ("hand", TimerDial.hand)] {
        for (stateName, offset, paused) in timerStates {
            let model = makeModel {
                $0.timerEnabled = true
                $0.timerDial = dial
            }
            model.overrideNow(timerStart)
            model.startTimer(model.timerPresets[0])
            model.overrideNow(timerStart.addingTimeInterval(offset))
            if paused { model.pauseTimer() }
            render(MenuBarLabel(model: model)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color(white: 0.92)),
                   to: "\(outDir)/menubar-timer-\(dialName)-\(stateName).png", scale: 8)
        }
    }

    // Мигание гаснет на полсекунды — снимок гаснущей половины отдельно:
    // читаемость проверяется по худшему из двух кадров, а не по лучшему.
    let blinkOff = makeModel { $0.timerEnabled = true }
    blinkOff.overrideNow(timerStart)
    blinkOff.startTimer(blinkOff.timerPresets[0])
    blinkOff.overrideNow(timerStart.addingTimeInterval(1497.5))
    render(MenuBarLabel(model: blinkOff)
            .foregroundStyle(.black)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color(white: 0.92)),
           to: "\(outDir)/menubar-timer-ring-blink-off.png", scale: 8)
    render(PanelView(model: blinkOff).frame(width: 340), to: "\(outDir)/panel-timer-blink-off.png")

    // Настройки.
    let settingsModel = makeModel {
        $0.ranges = [
            DayRange(from: DayStamp(year: 2026, month: 8, day: 24),
                     to: DayStamp(year: 2026, month: 9, day: 6), kind: .vacation, note: "Отпуск"),
            DayRange(from: DayStamp(year: 2026, month: 11, day: 4),
                     to: DayStamp(year: 2026, month: 11, day: 4), kind: .holiday, note: "День народного единства")
        ]
    }
    let settingsSize = CGSize(width: 700, height: 520)
    let sections: [(SettingsSection, String)] = [
        (.money, "money"), (.schedule, "schedule"), (.specialDays, "days"),
        (.panel, "panel"), (.counter, "counter"), (.privacy, "privacy"), (.mood, "mood"),
        (.timer, "timer"), (.snippets, "snippets"), (.browser, "browser"), (.app, "app")
    ]
    for (section, name) in sections {
        let sectionModel = makeModel {
            $0.ranges = settingsModel.settings.ranges
            $0.browserPickerEnabled = true
            $0.timerEnabled = true
            $0.snippetsEnabled = true
            $0.snippets = demoSnippets
            // Одному таймеру назначено сочетание, остальным нет: на снимке
            // должны быть видны оба состояния кнопки.
            $0.timerPresets = TimerRules.assigning(
                TimerHotkey(keyCode: 25, command: true, option: true),
                to: $0.timerPresets[1].id, in: $0.timerPresets)
        }
        sectionModel.browsers.overrideForPreview(installed: demoBrowsers, current: "com.google.Chrome")
        sectionModel.settingsSection = section
        sectionModel.overrideNow(moment(2026, 8, 12, 14, 37))
        renderWindow(SettingsView(model: sectionModel),
                     size: settingsSize,
                     to: "\(outDir)/settings-\(name).png")
    }

    // Отдельно — незаполненная заготовка: ровно то состояние, на котором
    // владелец споткнулся (вписал название, не заметил поля текста и получил
    // в панели плашку, которая не нажимается). Строка обязана говорить об этом
    // сама, поэтому её видно на снимке.
    let halfFilled = makeModel {
        $0.snippetsEnabled = true
        $0.snippets = [Snippet(name: "Почта", text: "ivanov@company.ru"),
                       Snippet(name: "Zoom", text: "")]
    }
    halfFilled.settingsSection = .snippets
    halfFilled.overrideNow(moment(2026, 8, 12, 14, 37))
    renderWindow(SettingsView(model: halfFilled),
                 size: settingsSize,
                 to: "\(outDir)/settings-snippets-empty.png")

    // Отдельно — приватность в момент звонка Zoom без демонстрации экрана.
    // Ровно на этом состоянии приложение полгода прятало суммы зря: процесс
    // CptHost работает всю конференцию, а показывают экран или нет — не по нему.
    // Строка должна говорить об этом прямо, поэтому её видно на снимке.
    let zoomCall = makeModel { $0.privacyOnCapture = true }
    zoomCall.settingsSection = .privacy
    zoomCall.overrideNow(moment(2026, 8, 12, 14, 37))
    zoomCall.overridePrivacyCandidatesForPreview(["CptHost"])
    renderWindow(SettingsView(model: zoomCall),
                 size: settingsSize,
                 to: "\(outDir)/settings-privacy-zoom.png")

    // Статистика настроения не влезает в окно целиком: страница прокручивается,
    // а проверить надо все графики и выводы сразу. Поэтому второй снимок —
    // сам раздел без окна, во всю высоту (ширина как у правой колонки: 700−190).
    let tallMood = makeModel { _ in }
    tallMood.overrideNow(moment(2026, 8, 12, 14, 37))
    renderWindow(MoodStatsView(model: tallMood, log: tallMood.mood, reminders: tallMood.reminders)
                    .environment(\.locale, Locale(identifier: "ru_RU")),
                 size: CGSize(width: 510, height: 2150),
                 to: "\(outDir)/settings-mood-full.png")

    // Разрешение на уведомления во всех состояниях. Настоящую систему тут
    // не спросить, а увидеть надо именно эти строки: ровно на них приложение
    // однажды соврало про запрет при выданном разрешении.
    let accessStates: [(String, ReminderAccess, String?, ReminderTest?)] = [
        ("granted", .granted, nil, .delivered),
        ("silenced", .silenced, nil, .deliveredQuietly),
        ("denied", .denied, nil, .rejected("система запрещает уведомления этому приложению")),
        ("refused", .notAsked, "Notifications are not allowed for this application", .lost)
    ]
    for (name, access, refusal, test) in accessStates {
        let model = makeModel { _ in }
        model.overrideNow(moment(2026, 8, 12, 14, 37))
        model.reminders.overrideForPreview(access: access, refusal: refusal, test: test)
        renderWindow(MoodStatsView(model: model, log: model.mood, reminders: model.reminders)
                        .environment(\.locale, Locale(identifier: "ru_RU")),
                     size: CGSize(width: 510, height: 620),
                     to: "\(outDir)/reminders-\(name).png")
    }

    // Времена напоминаний: три по умолчанию, пять (добавлять больше некуда),
    // одно (убрать его — и тумблер погаснет) и сдвинутые руками, при которых
    // просыпается кнопка «Расставить по графику».
    let timeStates: [(String, [MoodReminderTime])] = [
        ("five", (0..<5).map { MoodReminderTime(hour: 10 + $0 * 2, minute: 0) }),
        ("one", [MoodReminderTime(hour: 16, minute: 45)]),
        ("moved", [MoodReminderTime(hour: 11, minute: 0),
                   MoodReminderTime(hour: 13, minute: 20),
                   MoodReminderTime(hour: 18, minute: 15)])
    ]
    for (name, times) in timeStates {
        let model = makeModel { $0.moodReminderTimes = times }
        model.overrideNow(moment(2026, 8, 12, 14, 37))
        model.reminders.overrideForPreview(access: .granted, test: .delivered)
        renderWindow(MoodStatsView(model: model, log: model.mood, reminders: model.reminders)
                        .environment(\.locale, Locale(identifier: "ru_RU")),
                     size: CGSize(width: 510, height: 700),
                     to: "\(outDir)/reminders-times-\(name).png")
    }

    // То же самое без подмены языка: время в приложении показывается так, как
    // настроено на этой машине, и увидеть надо именно машинный формат —
    // на ru_MY, например, часы двенадцатичасовые.
    let asSystem = makeModel { _ in }
    asSystem.overrideNow(moment(2026, 8, 12, 14, 37))
    asSystem.reminders.overrideForPreview(access: .granted, test: .delivered)
    renderWindow(MoodStatsView(model: asSystem, log: asSystem.mood, reminders: asSystem.reminders),
                 size: CGSize(width: 510, height: 620),
                 to: "\(outDir)/reminders-system-clock.png")
}

func moment(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Moscow")!
    return cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}
