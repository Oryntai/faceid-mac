// Следит за блокировкой и решает, когда включить камеру и ввести пароль. Всё состояние — на main.

import Cocoa

final class Unlocker {
    enum Block: String { case tooManyFailures = "лицо не узнано 5 раз", passwordRejected = "пароль не подошёл" }

    private let camera: Camera
    private let pipeline: FramePipeline
    private(set) var block: Block?
    private var failures = 0
    private var lockedAt: Date?
    private var attempt: Int?
    private var attemptNo = 0
    private var lastEnd = Date.distantPast
    private var woke = false
    private var typing = false
    private var timer: Timer?
    var onChange: () -> Void = {}
    let island = Island()

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "enabled") }
    }
    /// По умолчанию выключено — решение владельца от 26.12.2026: быстрее, но откроет и по фотографии.
    static var requireBlink: Bool {
        get { UserDefaults.standard.object(forKey: "requireBlink") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "requireBlink") }
    }

    init(camera: Camera, pipeline: FramePipeline) {
        self.camera = camera; self.pipeline = pipeline
        let d = DistributedNotificationCenter.default()
        for n in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            d.addObserver(self, selector: #selector(changed), name: .init(n), object: nil, suspensionBehavior: .deliverImmediately)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            self.woke = true; self.tick()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in self.tick() }
    }

    @objc private func changed() { DispatchQueue.main.async { self.tick() } }

    private func tick() {
        guard Screen.locked else {
            if lockedAt != nil {
                Log.w("экран открыт")
                Screen.releaseDisplay()
                lockedAt = nil; failures = 0
                // Отвергнутый пароль сам не починится: блок снимет только новый пароль.
                if block == .tooManyFailures { block = nil }
                end()
                onChange()
            }
            woke = false
            return
        }
        if lockedAt == nil { lockedAt = Date(); woke = false; Log.w("экран заблокирован"); if Self.enabled { Screen.holdDisplay(20) } }
        if Screen.asleep { if attempt != nil { Log.w("дисплей погас, стоп"); end() }; return }
        guard Self.enabled, block == nil, attempt == nil, !typing, !pipeline.templates.isEmpty else { woke = false; return }
        // Сразу после блокировки не открываем: иначе Ctrl+Cmd+Q перед камерой бессмыслен.
        // Движение во время паузы не теряем: запускаемся, как только она кончится. Первая секунда — ещё сам Ctrl+Cmd+Q.
        let now = Date(), activity = now.addingTimeInterval(-Screen.secondsSinceActivity)
        let touched = now.timeIntervalSince(lockedAt!) > 3 && activity > lockedAt!.addingTimeInterval(1)
            && activity > lastEnd && now.timeIntervalSince(lastEnd) > 2
        guard woke || touched else { return }
        woke = false
        begin()
    }

    private func begin() {
        attemptNo += 1
        let id = attemptNo, started = Date()
        attempt = id
        var decider = UnlockDecider(requireBlink: Self.requireBlink)
        var done = false
        Log.w("попытка \(id)")
        island.show(.scanning)
        var hinted = false
        camera.start { [pipeline] pb, t in
            guard !done else { return }
            if decider.feed(pipeline.process(pb, time: t)) {
                done = true
                let s = decider.bestScore
                DispatchQueue.main.async {
                    guard self.attempt == id else { return }
                    Log.w(String(format: "попытка %d: узнан за %.1f с, сходство %.2f", id, Date().timeIntervalSince(started), s))
                    self.end(.success); self.unlock()
                }
            } else if Date().timeIntervalSince(started) > 10 {
                done = true
                let d = decider
                DispatchQueue.main.async {
                    guard self.attempt == id else { return }
                    Log.w(String(format: "попытка %d: нет. лицо=%@ сходство=%.2f моргание=%@", id, "\(d.sawFace)", d.bestScore, "\(d.blinked)"))
                    self.end(d.sawFace ? .fail : .hidden)
                    // Чужое лицо считаем, пустую комнату и «узнал, но не моргнул» — нет.
                    if d.sawFace, d.bestScore < UnlockDecider.threshold {
                        self.failures += 1
                        if self.failures >= 5 { self.block = .tooManyFailures; Log.w("стоп до ручного входа"); self.onChange() }
                    }
                }
            } else if !hinted, Self.requireBlink, decider.bestScore >= UnlockDecider.threshold, Date().timeIntervalSince(started) > 3 {
                // Узнан, но не моргает: подсказываем.
                hinted = true
                DispatchQueue.main.async { if self.attempt == id { self.island.show(.blink) } }
            }
        }
        // Камера могла вообще не отдать кадров.
        DispatchQueue.main.asyncAfter(deadline: .now() + 13) { if self.attempt == id { Log.w("попытка \(id): кадров нет"); self.end() } }
    }

    private func end(_ phase: IslandPhase = .hidden) {
        guard attempt != nil else { return }
        attempt = nil; lastEnd = Date(); camera.stop(); island.show(phase)
    }

    private func unlock() {
        guard Screen.locked, !typing else { return }
        guard Keys.allowed else { Log.w("нет права на ввод"); return }
        // Человек сам набирает пароль — не мешаем.
        guard Screen.secondsSinceKey > 1.5 else { Log.w("идёт ручной ввод, не вмешиваюсь"); return }
        guard let d = Store.read("password"), let pw = String(data: d, encoding: .utf8), !pw.isEmpty else { Log.w("пароль из Keychain не прочитан"); return }
        typing = true
        Screen.keepAwake()
        DispatchQueue.global(qos: .userInteractive).async {
            let sent = Keys.enterPassword(pw)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                self.typing = false
                if sent, Screen.locked {
                    self.block = .passwordRejected
                    Log.w("после ввода экран всё ещё заблокирован, стоп: проверь пароль")
                    self.onChange()
                }
            }
        }
    }

    func passwordChanged() { if block == .passwordRejected { block = nil }; onChange() }
}
