// Nosleep — «Mac не спит»: значок в строке меню + окно управления.
// Работает поверх CLI ~/.local/bin/nosleep (общая логика и состояние).

import AppKit
import Foundation

let home = NSHomeDirectory()
let stateDir = home + "/Library/Application Support/nosleep"
let stateFile = stateDir + "/state.json"
let pidFile = stateDir + "/pid"
let logFile = stateDir + "/nosleep.log"
let cliPath = home + "/.local/bin/nosleep"
let loginLabel = "com.feniksdv.nosleep-ui"
let loginPlist = home + "/Library/LaunchAgents/" + loginLabel + ".plist"
let appExe = "/Applications/Nosleep.app/Contents/MacOS/Nosleep"

struct AwakeState {
    var running = false
    var mode = ""
    var deadline: Double = 0
    var active = false
    var app = ""
}

func readState() -> AwakeState {
    var s = AwakeState()
    if let txt = try? String(contentsOfFile: pidFile, encoding: .utf8),
       let pid = Int32(txt.trimmingCharacters(in: .whitespacesAndNewlines)) {
        s.running = kill(pid, 0) == 0
    }
    if let data = try? Data(contentsOf: URL(fileURLWithPath: stateFile)),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        s.mode = obj["mode"] as? String ?? ""
        s.deadline = obj["deadline"] as? Double ?? 0
        s.active = obj["active"] as? Bool ?? false
        s.app = obj["app"] as? String ?? ""
    }
    if !s.running {
        s.active = false
        s.mode = ""
        s.deadline = 0
    }
    return s
}

func fmtLeft(_ deadline: Double) -> String {
    let left = Int(max(0, deadline - Date().timeIntervalSince1970))
    if left < 60 { return "меньше минуты" }
    if left >= 3600 { return "\(left / 3600) ч \((left % 3600) / 60) мин" }
    return "\(left / 60) мин"
}

@discardableResult
func runProcess(_ path: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

func loginEnabled() -> Bool {
    FileManager.default.fileExists(atPath: loginPlist)
}

func launchctlLoaded() -> Bool {
    runProcess("/bin/launchctl", ["print", "gui/\(getuid())/\(loginLabel)"]) == 0
}

func symbolImage(_ name: String, size: CGFloat = 13) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg)
}

/// Шаблонный (адаптивный) значок: сам становится белым на тёмной панели, чёрным на светлой.
func templateSymbol(_ name: String, size: CGFloat = 14) -> NSImage? {
    let img = NSImage(systemSymbolName: name, accessibilityDescription: "Nosleep")?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
    img?.isTemplate = true
    return img
}

/// Цветной значок через палитру SF Symbol.
/// ВАЖНО: contentTintColor на NSStatusBarButton в macOS 26 рисует значок чёрным (проверено),
/// поэтому цвет задаём палитрой, а не contentTintColor.
func coloredSymbol(_ name: String, color: NSColor, size: CGFloat = 14) -> NSImage? {
    let img = NSImage(systemSymbolName: name, accessibilityDescription: "Nosleep")?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
    img?.isTemplate = false
    return img
}

func isDarkAppearance(_ appearance: NSAppearance?) -> Bool {
    guard let a = appearance else { return true }
    return a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    let menu = NSMenu()
    var timer: Timer?

    // окно управления
    var window: NSWindow?
    var titleLabel: NSTextField!
    var detailLabel: NSTextField!
    var holdButton: NSButton!
    var autoButton: NSButton!
    var offButton: NSButton!
    var timeButtons: [NSButton] = []
    var loginCheck: NSButton!

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // один экземпляр
        let me = ProcessInfo.processInfo.processIdentifier
        if let bid = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .filter { $0.processIdentifier != me }
            if !others.isEmpty {
                NSApp.terminate(nil)
                return
            }
        }

        // На macOS новый статус-айтем встаёт левее всех и попадает в скрытую секцию
        // (Hidden Bar / переполнение). Задаём «предпочтительную позицию» 400 (правее стрелки
        // Hidden Bar, у неё 442) ДО создания значка — тогда система ставит его на видное место.
        let posKey = "NSStatusItem Preferred Position \(statusAutosaveName)"
        if UserDefaults.standard.object(forKey: posKey) == nil {
            UserDefaults.standard.set(400.0, forKey: posKey)
            UserDefaults.standard.synchronize()
        }
        setupStatusItem()
        healStatusItemIfHidden()

        // Открыли приложение — значит хотим, чтобы оно работало:
        // если демон ещё не запущен, поднимаем режим «авто».
        if !readState().running {
            DispatchQueue.global().async {
                runProcess(cliPath, ["auto"])
                DispatchQueue.main.async { self.refresh() }
            }
        }

        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer!, forMode: .common)

        // При автозапуске (--login) окно не показываем — только значок в меню.
        // При ручном запуске из Finder/Spotlight/Launchpad открываем окно управления.
        if !ProcessInfo.processInfo.arguments.contains("--login") {
            showWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: - Status item setup

    let statusAutosaveName = "com.feniksdv.nosleep.item"
    var healedOnce = false

    func setupStatusItem() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = statusAutosaveName
        if let b = item.button {
            b.imagePosition = .imageLeading
            b.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        }
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
    }

    /// Страховка: если значок всё же оказался за экраном (x < 0), пробуем пересоздать.
    func healStatusItemIfHidden() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self, !self.healedOnce else { return }
            guard let win = self.item?.button?.window else { return }
            let x = win.frame.origin.x
            self.log("позиция значка: x=\(Int(x))")
            if x < 0 {
                self.healedOnce = true
                self.log("значок спрятан (x=\(Int(x))) — переставляю правее стрелки меню-бара")
                UserDefaults.standard.set(400.0, forKey: "NSStatusItem Preferred Position \(self.statusAutosaveName)")
                UserDefaults.standard.synchronize()
                NSStatusBar.system.removeStatusItem(self.item)
                self.setupStatusItem()
                self.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let nx = self.item?.button?.window?.frame.origin.x ?? -1
                    self.log("после перестановки: x=\(Int(nx))")
                }
            }
        }
    }

    func log(_ msg: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(msg)\n"
        let path = stateDir + "/ui.log"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
    }

    // MARK: - Status item

    func refresh() {
        let s = readState()
        updateStatusItem(s)
        if window != nil { updateWindow(s) }
    }

    func updateStatusItem(_ s: AwakeState) {
        guard let b = item?.button else { return }
        let dark = isDarkAppearance(b.effectiveAppearance)
        let orange = dark
            ? NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.15, alpha: 1)
            : NSColor.systemOrange
        let blue = dark
            ? NSColor(calibratedRed: 0.35, green: 0.70, blue: 1.0, alpha: 1)
            : NSColor.systemBlue

        var title = ""
        b.contentTintColor = nil   // не используем: на macOS 26 ломает отрисовку (значок чёрный)

        if !s.running {
            // выключено — луна, обычный адаптивный цвет
            b.image = templateSymbol("moon.zzz")
        } else if s.mode == "hold" {
            // держим — оранжевое солнце
            b.image = coloredSymbol("sun.max.fill", color: orange)
            if s.deadline > 0 {
                let left = Int(max(0, s.deadline - Date().timeIntervalSince1970))
                title = left >= 3600
                    ? " \(left / 3600)ч \((left % 3600) / 60)м"
                    : " \(max(1, left / 60))м"
            }
        } else if s.active {
            // авто и сейчас держим — голубое солнце
            b.image = coloredSymbol("sun.max.fill", color: blue)
        } else {
            // авто, но ждём браузер — контурное солнце адаптивного цвета
            b.image = templateSymbol("sun.max")
        }
        b.title = title
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = readState()

        let headTitle: String
        if !s.running {
            headTitle = "Выключено"
        } else if s.mode == "auto" {
            headTitle = s.active ? "Держим бодрым — авто" : "Авто включён — жду браузер"
        } else {
            headTitle = "Держим бодрым"
        }
        let head = NSMenuItem(title: headTitle, action: nil, keyEquivalent: "")
        head.isEnabled = false
        head.attributedTitle = NSAttributedString(
            string: headTitle, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        menu.addItem(head)

        let detailText: String
        if !s.running {
            detailText = "Mac уснёт по системным настройкам"
        } else if s.mode == "hold" {
            detailText = s.deadline > 0
                ? "Осталось: \(fmtLeft(s.deadline))"
                : "Без ограничения — до кнопки «Выключить»"
        } else if s.active {
            detailText = "Сейчас: \(s.app.isEmpty ? "?" : s.app)"
        } else {
            detailText = "На переднем плане: \(s.app.isEmpty ? "?" : s.app)"
        }
        let detail = NSMenuItem(title: detailText, action: nil, keyEquivalent: "")
        detail.isEnabled = false
        detail.attributedTitle = NSAttributedString(
            string: detailText,
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        menu.addItem(detail)

        menu.addItem(.separator())

        let hold = makeItem("Держать бодрым", #selector(actHoldForever), symbol: "sun.max.fill")
        if s.running && s.mode == "hold" && s.deadline == 0 { hold.state = .on }
        menu.addItem(hold)

        let auto = makeItem("Авто: браузер или Hermes", #selector(actAuto), symbol: "gearshape.2")
        if s.running && s.mode == "auto" { auto.state = .on }
        menu.addItem(auto)

        let timed = NSMenuItem(title: "На время", action: nil, keyEquivalent: "")
        timed.image = symbolImage("clock")
        let timedMenu = NSMenu()
        timedMenu.autoenablesItems = false
        for (i, pair) in [("30 минут", "30"), ("1 час", "1h"), ("2 часа", "2h")].enumerated() {
            let it = NSMenuItem(title: pair.0, action: #selector(actTimed(_:)), keyEquivalent: "")
            it.target = self
            it.tag = i            // тот же индекс, что и у кнопок окна (actTimed читает sender.tag)
            timedMenu.addItem(it)
        }
        timed.submenu = timedMenu
        menu.addItem(timed)

        menu.addItem(.separator())

        let off = makeItem("Выключить", #selector(actOff), symbol: "moon.zzz")
        off.isEnabled = s.running
        menu.addItem(off)

        menu.addItem(.separator())

        let openWin = makeItem("Окно управления…", #selector(actShowWindow), symbol: "macwindow")
        menu.addItem(openWin)

        let login = NSMenuItem(title: "Запускать при входе", action: #selector(actToggleLogin), keyEquivalent: "")
        login.target = self
        login.state = loginEnabled() ? .on : .off
        menu.addItem(login)

        let log = NSMenuItem(title: "Открыть журнал", action: #selector(actOpenLog), keyEquivalent: "")
        log.target = self
        menu.addItem(log)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Выход", action: #selector(actQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    func makeItem(_ title: String, _ sel: Selector, symbol: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        it.target = self
        it.image = symbolImage(symbol)
        return it
    }

    // MARK: - Control window

    func showWindow() {
        if window == nil { buildWindow() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateWindow(readState())
    }

    func buildWindow() {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 330),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false)
        w.title = "Nosleep"
        w.isReleasedWhenClosed = false
        w.center()

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 330))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -18),
        ])

        titleLabel = NSTextField(labelWithString: "…")
        titleLabel.font = .boldSystemFont(ofSize: 22)
        stack.addArrangedSubview(titleLabel)

        detailLabel = NSTextField(wrappingLabelWithString: "…")
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.preferredMaxLayoutWidth = 336
        detailLabel.widthAnchor.constraint(equalToConstant: 336).isActive = true
        stack.addArrangedSubview(detailLabel)

        // ряд: Держать бодрым / Авто
        let row1 = NSStackView()
        row1.orientation = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = 10
        row1.widthAnchor.constraint(equalToConstant: 336).isActive = true
        holdButton = NSButton(title: "Держать бодрым", target: self, action: #selector(actHoldForever))
        holdButton.bezelStyle = .rounded
        holdButton.controlSize = .large
        holdButton.image = symbolImage("sun.max.fill")
        holdButton.imagePosition = .imageLeading
        autoButton = NSButton(title: "Авто", target: self, action: #selector(actAuto))
        autoButton.bezelStyle = .rounded
        autoButton.controlSize = .large
        autoButton.image = symbolImage("gearshape.2")
        autoButton.imagePosition = .imageLeading
        row1.addArrangedSubview(holdButton)
        row1.addArrangedSubview(autoButton)
        stack.addArrangedSubview(row1)

        // ряд: на время
        let timeCaption = NSTextField(labelWithString: "На время:")
        timeCaption.font = .systemFont(ofSize: 12)
        timeCaption.textColor = .secondaryLabelColor
        stack.addArrangedSubview(timeCaption)

        let row2 = NSStackView()
        row2.orientation = .horizontal
        row2.distribution = .fillEqually
        row2.spacing = 10
        row2.widthAnchor.constraint(equalToConstant: 336).isActive = true
        for (i, pair) in [("30 минут", "30"), ("1 час", "1h"), ("2 часа", "2h")].enumerated() {
            let b = NSButton(title: pair.0, target: self, action: #selector(actTimed(_:)))
            b.bezelStyle = .rounded
            b.tag = i
            b.image = symbolImage("clock")
            b.imagePosition = .imageLeading
            timeButtons.append(b)
            row2.addArrangedSubview(b)
        }
        stack.addArrangedSubview(row2)

        // ряд: выключить
        offButton = NSButton(title: "Выключить", target: self, action: #selector(actOff))
        offButton.bezelStyle = .rounded
        offButton.controlSize = .large
        offButton.image = symbolImage("moon.zzz")
        offButton.imagePosition = .imageLeading
        stack.addArrangedSubview(offButton)

        let sep = NSBox()
        sep.boxType = .separator
        sep.widthAnchor.constraint(equalToConstant: 336).isActive = true
        stack.addArrangedSubview(sep)

        // низ: автозапуск + журнал
        let row3 = NSStackView()
        row3.orientation = .horizontal
        row3.spacing = 10
        row3.widthAnchor.constraint(equalToConstant: 336).isActive = true
        loginCheck = NSButton(checkboxWithTitle: "Запускать при входе", target: self, action: #selector(actToggleLogin))
        let logButton = NSButton(title: "Журнал", target: self, action: #selector(actOpenLog))
        logButton.bezelStyle = .rounded
        row3.addArrangedSubview(loginCheck)
        let spacer = NSView()
        row3.addArrangedSubview(spacer)
        row3.addArrangedSubview(logButton)
        stack.addArrangedSubview(row3)

        w.contentView = root
        window = w
    }

    func updateWindow(_ s: AwakeState) {
        guard titleLabel != nil else { return }

        let title: String
        let detail: String
        if !s.running {
            title = "Mac может уснуть"
            detail = "Сон, гашение экрана и заставка работают по обычным настройкам."
        } else if s.mode == "hold" {
            title = "Mac не спит"
            detail = s.deadline > 0
                ? "Держим бодрым. Осталось: \(fmtLeft(s.deadline))."
                : "Держим бодрым, пока вы не нажмёте «Выключить»."
        } else if s.active {
            title = "Mac не спит"
            detail = "Авто: на переднем плане «\(s.app)» — экран и система не засыпают."
        } else {
            title = "Авто включён"
            detail = "Жду браузер или Hermes. Сейчас на переднем плане: \(s.app.isEmpty ? "?" : s.app)."
        }
        titleLabel.stringValue = title
        detailLabel.stringValue = detail

        holdButton.isEnabled = s.running && s.mode == "hold" && s.deadline == 0 ? false : true
        holdButton.title = (s.running && s.mode == "hold" && s.deadline == 0) ? "Уже держим" : "Держать бодрым"
        autoButton.title = (s.running && s.mode == "auto") ? "Авто ✓" : "Авто"
        offButton.isEnabled = s.running
        for b in timeButtons { b.isEnabled = true }
        loginCheck.state = loginEnabled() ? .on : .off
    }

    // MARK: - Actions

    func runCLI(_ args: [String]) {
        DispatchQueue.global().async {
            runProcess(cliPath, args)
            DispatchQueue.main.async { self.refresh() }
        }
    }

    @objc func actHoldForever() { runCLI(["on"]) }
    @objc func actAuto() { runCLI(["auto"]) }
    @objc func actOff() { runCLI(["off"]) }
    @objc func actShowWindow() { showWindow() }

    @objc func actTimed(_ sender: NSButton) {
        let args = ["30", "1h", "2h"]
        guard sender.tag >= 0 && sender.tag < args.count else { return }
        runCLI(["on", args[sender.tag]])
    }

    @objc func actToggleLogin() {
        if loginEnabled() {
            // убираем plist: агент не загрузится при следующем входе,
            // текущий процесс продолжает работать
            try? FileManager.default.removeItem(atPath: loginPlist)
            loginCheck?.state = .off
        } else {
            let exe = FileManager.default.fileExists(atPath: appExe)
                ? appExe : (Bundle.main.executablePath ?? CommandLine.arguments[0])
            let plist: [String: Any] = [
                "Label": loginLabel,
                "ProgramArguments": [exe, "--login"],
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua",
                "ProcessType": "Interactive",
                "StandardOutPath": stateDir + "/ui.log",
                "StandardErrorPath": stateDir + "/ui.log",
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? FileManager.default.createDirectory(
                    atPath: home + "/Library/LaunchAgents", withIntermediateDirectories: true)
                try? data.write(to: URL(fileURLWithPath: loginPlist))
            }
            if !launchctlLoaded() {
                runProcess("/bin/launchctl", ["bootstrap", "gui/\(getuid())", loginPlist])
            }
            loginCheck?.state = .on
        }
    }

    @objc func actOpenLog() {
        if FileManager.default.fileExists(atPath: logFile) {
            NSWorkspace.shared.open(URL(fileURLWithPath: logFile))
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: stateDir))
        }
    }

    @objc func actQuit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
