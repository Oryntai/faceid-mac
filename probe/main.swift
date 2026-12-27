// FaceProbe — этап 0: что можно сделать на экране блокировки macOS 27.
//
// Отвечает на три вопроса одним прогоном:
//   E1 идут ли кадры с камеры, пока экран заблокирован (сразу после блокировки и после сна дисплея);
//   E2 доходит ли ввод клавиш (CGEvent) до поля пароля;
//   E3 видно ли наше окно поверх лок-экрана (белая вспышка) и светит ли оно на лицо (по яркости кадров).
//
// Сценарий:
//   цикл 1 (экран только что заблокирован): камера, белая вспышка 1.5 с, ввод «abc» без Enter, гасим дисплей;
//   цикл 2 (владелец разбудил дисплей Shift'ом): стираем, и если в Keychain лежит пароль (service
//   faceid-mac-probe) и лицо в кадре — вводим пароль + Enter, иначе снова «abc».
// Лицо НЕ распознаётся — подойдёт любое. Поэтому зонд одноразовый: выходит после разблокировки или через 15 мин.
// Ничего не печатает, если экран не заблокирован. Пароль не пишется в лог.

import Cocoa
import AVFoundation
import Vision
import CoreImage
import IOKit.pwr_mgt

let home = FileManager.default.homeDirectoryForCurrentUser
let outDir = home.appendingPathComponent("projects/faceid-mac/probe/out")
let runId: String = { let f = DateFormatter(); f.dateFormat = "MMdd-HHmmss"; return f.string(from: Date()) }()
let framesDir = outDir.appendingPathComponent("frames/\(runId)")
try? FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)

enum Log {
    static let url = outDir.appendingPathComponent("probe.log")
    static let q = DispatchQueue(label: "log")
    static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
    static func w(_ s: String) {
        let now = Date()
        q.async {
            let data = Data("\(fmt.string(from: now)) \(s)\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
    static func flush() { q.sync {} }
}

func screenLocked() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
}

func displayAsleep() -> Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

// MARK: - Keychain

let kService = "faceid-mac-probe"

func passwordItemExists() -> Bool {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: kService,
                            kSecReturnAttributes as String: true,
                            kSecMatchLimit as String: kSecMatchLimitOne]
    var out: CFTypeRef?
    return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
}

func loadPassword() -> String? {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: kService,
                            kSecReturnData as String: true,
                            kSecMatchLimit as String: kSecMatchLimitOne]
    var out: CFTypeRef?
    let st = SecItemCopyMatching(q as CFDictionary, &out)
    guard st == errSecSuccess, let d = out as? Data, let s = String(data: d, encoding: .utf8), !s.isEmpty else {
        Log.w("KEYCHAIN read status=\(st)")
        return nil
    }
    return s
}

// MARK: - Клавиатура (как в BLEUnlock: unicode-строка поверх нажатия пробела)

enum Keys {
    static let src = CGEventSource(stateID: .hidSystemState)
    static func key(_ code: CGKeyCode) {
        CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
        usleep(25_000)
    }
    static func type(_ s: String) {
        for u in s.utf16 {
            var c = u
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                e?.post(tap: .cghidEventTap)
            }
            usleep(25_000)
        }
    }
}

// MARK: - Камера

func meanLuma(_ pb: CVPixelBuffer) -> Double {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(pb) else { return -1 }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    let p = base.assumingMemoryBound(to: UInt8.self)
    var sum = 0.0, n = 0
    for y in stride(from: 0, to: h, by: 8) {
        let row = p + y * bpr
        for x in stride(from: 0, to: w, by: 8) {
            let px = row + x * 4  // BGRA
            sum += 0.114 * Double(px[0]) + 0.587 * Double(px[1]) + 0.299 * Double(px[2])
            n += 1
        }
    }
    return n > 0 ? sum / Double(n) : -1
}

struct Stat { var frames = 0; var lumaSum = 0.0; var checks = 0; var faces = 0 }

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let sessionQ = DispatchQueue(label: "cam.session")
    let q = DispatchQueue(label: "cam.frames")
    let ci = CIContext()
    var configured = false
    // ниже — только на q
    var tag = "idle"
    var stats: [String: Stat] = [:]
    var frameNo = 0
    var lastSave = Date.distantPast
    var lastLog = Date.distantPast
    var lastFaceAt = Date.distantPast
    var startedAt = Date()
    var firstLit = false

    func configure() {
        let ds = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
        Log.w("CAM devices: " + ds.devices.map { "\($0.localizedName) [\($0.deviceType.rawValue)]" }.joined(separator: ", "))
        guard let dev = ds.devices.first else { Log.w("CAM встроенная камера не найдена"); return }
        do {
            let input = try AVCaptureDeviceInput(device: dev)
            session.beginConfiguration()
            session.sessionPreset = .high
            if session.canAddInput(input) { session.addInput(input) }
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: q)
            if session.canAddOutput(out) { session.addOutput(out) }
            session.commitConfiguration()
            configured = true
            Log.w("CAM настроена: \(dev.localizedName)")
        } catch {
            Log.w("CAM ошибка входа: \(error)")
        }
        for name in ["AVCaptureSessionRuntimeErrorNotification", "AVCaptureSessionWasInterruptedNotification",
                     "AVCaptureSessionInterruptionEndedNotification", "AVCaptureSessionDidStartRunningNotification",
                     "AVCaptureSessionDidStopRunningNotification", "AVCaptureDeviceWasDisconnectedNotification"] {
            NotificationCenter.default.addObserver(forName: .init(name), object: nil, queue: nil) { n in
                Log.w("CAMEVT \(name) \(n.userInfo ?? [:])")
            }
        }
    }

    /// Запускает камеру; `ready` — на main через 1.5 с после фактического старта (прогрев экспозиции).
    func start(_ ready: @escaping () -> Void = {}) {
        q.async { self.startedAt = Date(); self.firstLit = false }
        sessionQ.async {
            if self.configured, !self.session.isRunning { self.session.startRunning(); Log.w("CAM start running=\(self.session.isRunning)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: ready)
        }
    }
    func stop() { sessionQ.async { if self.session.isRunning { self.session.stopRunning(); Log.w("CAM stop") } } }
    func setTag(_ t: String) { q.async { self.tag = t; Log.w("PHASE \(t)") } }
    func snapshot(_ done: @escaping ([String: Stat], Date) -> Void) {
        q.async { let s = self.stats, f = self.lastFaceAt; DispatchQueue.main.async { done(s, f) } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        frameNo += 1
        let y = meanLuma(pb)
        if !firstLit, y > 8 {
            firstLit = true
            Log.w(String(format: "FIRSTLIT первый светлый кадр через %.0f мс после команды старта (кадр #%d, яркость %.0f)",
                         Date().timeIntervalSince(startedAt) * 1000, frameNo, y))
        }
        var st = stats[tag] ?? Stat()
        st.frames += 1; st.lumaSum += y
        var faceStr = ""
        if frameNo % 3 == 0 {
            let req = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([req])
            st.checks += 1
            if let f = req.results?.first {
                st.faces += 1; lastFaceAt = Date()
                faceStr = String(format: " face conf=%.2f w=%.2f", f.confidence, f.boundingBox.width)
            } else {
                faceStr = " noface"
            }
        }
        stats[tag] = st
        let now = Date()
        if !faceStr.isEmpty, now.timeIntervalSince(lastLog) >= 0.5 {
            lastLog = now
            Log.w("FRAME #\(frameNo) \(tag) \(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb)) luma=\(Int(y))\(faceStr)")
        }
        if tag != "idle", now.timeIntervalSince(lastSave) >= 0.33 {
            lastSave = now
            let url = framesDir.appendingPathComponent(String(format: "%05d_%@.jpg", frameNo, tag))
            try? ci.writeJPEGRepresentation(of: CIImage(cvPixelBuffer: pb), to: url,
                                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [:])
        }
    }
}

// MARK: - Зонд

final class Probe: NSObject, NSApplicationDelegate {
    let cam = Camera()
    var password: String?
    var camOK = false, ready = false
    var cycle = 0, busy = false
    var lockedPrev = false, asleepPrev = false, wokeFlag = false
    var flash: NSWindow?
    let deadline = Date().addingTimeInterval(15 * 60)

    func applicationDidFinishLaunching(_ n: Notification) {
        Log.w("=== FaceProbe \(runId), \(ProcessInfo.processInfo.operatingSystemVersionString)")
        AVCaptureDevice.requestAccess(for: .video) { ok in
            Log.w("PERM camera=\(ok)")
            DispatchQueue.main.async {
                guard ok else { return }
                self.camOK = true
                self.cam.configure()
                self.unlockedBaseline()
            }
        }
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        Log.w("PERM postEvent=\(CGPreflightPostEventAccess()) ax=\(AXIsProcessTrusted())")

        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            dnc.addObserver(self, selector: #selector(onDistributed(_:)), name: .init(name), object: nil,
                            suspensionBehavior: .deliverImmediately)
        }
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            wnc.addObserver(forName: name, object: nil, queue: .main) { n in
                Log.w("EVT \(n.name.rawValue)")
                if n.name == NSWorkspace.screensDidWakeNotification { self.wokeFlag = true }
                self.tick()
            }
        }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in self.tick() }
    }

    @objc func onDistributed(_ n: Notification) { Log.w("EVT \(n.name.rawValue)"); tick() }

    func unlockedBaseline() {
        Log.w("--- контроль: экран разблокирован, камера 2 с после прогрева")
        cam.setTag("u_warm")
        cam.start {
            self.cam.setTag("u_base")
            after(2.0) { self.cam.setTag("idle"); self.cam.stop(); self.report("u_warm"); self.report("u_base") }
        }
    }

    func tick() {
        let locked = screenLocked(), asleep = displayAsleep()
        defer { lockedPrev = locked; asleepPrev = asleep }
        if locked != lockedPrev || asleep != asleepPrev { Log.w("STATE locked=\(locked) displayAsleep=\(asleep)") }

        // пока не заблокировано: ждём прав и пароля
        if !locked {
            if lockedPrev && cycle >= 1 { Log.w("RESULT экран разблокирован"); after(1.0) { self.finish() }; return }
            if password == nil, passwordItemExists() {
                password = loadPassword()
                Log.w(password == nil ? "MODE пароль в Keychain есть, но прочитать не дали" : "MODE unlock: пароль загружен")
            }
            let post = CGPreflightPostEventAccess()
            if !ready && camOK && post {
                ready = true
                Log.w("READY камера и ввод разрешены; режим \(password == nil ? "dots" : "unlock"). Блокируй: Ctrl+Cmd+Q")
            }
            if Date() > deadline { Log.w("DEADLINE 15 мин"); finish() }
            return
        }

        let justLocked = !lockedPrev
        let justWoke = (asleepPrev && !asleep) || wokeFlag
        wokeFlag = false
        guard !asleep, !busy, justLocked || justWoke else { return }
        if cycle == 0 { runCycle1() } else if cycle == 1 { runCycle2() }
    }

    func runCycle1() {
        busy = true; cycle = 1
        Log.w("--- ЦИКЛ 1: экран только что заблокирован")
        declareActivity()
        cam.setTag("c1_warm")
        cam.start { self.cycle1Body() }
    }

    func cycle1Body() {
        cam.setTag("c1_base")
        after(2.0) { self.cam.setTag("c1_flash"); self.showFlash() }
        after(3.5) { self.hideFlash(); self.cam.setTag("c1_after") }
        after(5.0) {
            guard screenLocked() else { Log.w("TYPE c1 пропуск: уже разблокировано"); return }
            Log.w("TYPE c1: 'abc' без Enter, postEvent=\(CGPreflightPostEventAccess())")
            Keys.type("abc")
        }
        after(7.5) {
            self.cam.setTag("idle"); self.cam.stop()
            for t in ["c1_warm", "c1_base", "c1_flash", "c1_after"] { self.report(t) }
            if screenLocked() {
                Log.w("гашу дисплей: pmset displaysleepnow")
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["displaysleepnow"]
                try? p.run()
            }
            after(1.5) { self.busy = false }
        }
    }

    func runCycle2() {
        busy = true; cycle = 2
        Log.w("--- ЦИКЛ 2: дисплей проснулся на заблокированном экране")
        declareActivity()
        cam.setTag("c2_warm")
        cam.start { self.cycle2Body() }
    }

    func cycle2Body() {
        cam.setTag("c2_base")
        after(1.5) {
            self.cam.snapshot { _, lastFace in
                guard screenLocked() else { Log.w("TYPE c2 пропуск: уже разблокировано"); return }
                let faceRecent = Date().timeIntervalSince(lastFace) < 2.0
                Log.w("c2: лицо за последние 2 с = \(faceRecent)")
                for _ in 0..<10 { Keys.key(51) }  // Backspace — стереть «abc» из цикла 1
                if let pw = self.password, faceRecent {
                    Log.w("TYPE c2: пароль + Enter")
                    Keys.type(pw); Keys.key(36)
                } else {
                    Log.w("TYPE c2: 'abc' без Enter")
                    Keys.type("abc")
                }
                self.cam.setTag("c2_typed")
            }
        }
        after(5.5) {
            self.cam.setTag("idle"); self.cam.stop()
            for t in ["c2_warm", "c2_base", "c2_typed"] { self.report(t) }
            Log.w("RESULT после цикла 2 экран заблокирован = \(screenLocked())")
            self.busy = false; self.cycle = 3
        }
    }

    func showFlash() {
        guard screenLocked() else { return }
        let frame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1512, height: 982)
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        w.backgroundColor = .white
        w.isOpaque = true
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.canBecomeVisibleWithoutLogin = true
        w.orderFrontRegardless()
        flash = w
        Log.w("FLASH show level=\(w.level.rawValue) visible=\(w.isVisible) onActiveSpace=\(w.isOnActiveSpace) occlusion=\(w.occlusionState.rawValue)")
    }

    func hideFlash() { flash?.orderOut(nil); flash = nil; Log.w("FLASH hide") }

    func declareActivity() {
        var id: IOPMAssertionID = 0
        let r = IOPMAssertionDeclareUserActivity("FaceProbe" as CFString, kIOPMUserActiveLocal, &id)
        Log.w("WAKE declareUserActivity r=\(r)")
    }

    func report(_ tag: String) {
        cam.snapshot { stats, _ in
            guard let s = stats[tag] else { Log.w("REPORT \(tag): кадров НЕТ"); return }
            let luma = s.frames > 0 ? s.lumaSum / Double(s.frames) : -1
            Log.w(String(format: "REPORT %@: кадров=%d яркость=%.1f лицо=%d/%d", tag, s.frames, luma, s.faces, s.checks))
        }
    }

    func finish() {
        hideFlash()
        password = nil
        cam.stop()
        after(0.5) { Log.w("=== конец"); Log.flush(); exit(0) }
    }
}

let app = NSApplication.shared
let probe = Probe()
app.delegate = probe
app.setActivationPolicy(.accessory)
app.run()
