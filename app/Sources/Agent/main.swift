// FaceID Mac — агент в меню-баре: узнаёт лицо на экране блокировки и вводит пароль из Keychain.

import AVFoundation
import Cocoa
import LocalAuthentication
import ServiceManagement
import SwiftUI

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let camera = Camera()
    private var pipeline: FramePipeline!
    private var unlocker: Unlocker!
    private var window: NSWindow?
    private var setup: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        do {
            guard let url = Bundle.main.url(forResource: "FaceEmbedder", withExtension: "mlmodelc") else { throw CocoaError(.fileNoSuchFile) }
            pipeline = FramePipeline(embedder: try FaceEmbedder(modelURL: url), templates: Store.loadTemplates())
        } catch {
            alert("Модель не загрузилась", "\(error.localizedDescription)")
            return NSApp.terminate(nil)
        }
        unlocker = Unlocker(camera: camera, pipeline: pipeline)
        unlocker.onChange = { [weak self] in self?.icon() }
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        icon()
        Log.w("запуск, эталонов \(pipeline.templates.count), пароль \(Store.exists("password") ? "есть" : "нет"), ввод \(Keys.allowed)")
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                Log.w("камера разрешена: \(ok)")
                if !Keys.allowed { CGRequestPostEventAccess() }
                self.icon()
                if self.problem != nil { self.showSetup() }
                if CommandLine.arguments.contains("--demo") { self.demo() }
            }
        }
    }

    /// Повторный запуск из Finder или Spotlight открывает окно настройки.
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if pipeline != nil { showSetup() }
        return false
    }

    @objc private func showSetup() {
        if setup == nil {
            let v = SetupView(steps: { [unowned self] in self.steps() }, test: { [unowned self] in self.test() })
            let w = NSWindow(contentViewController: NSHostingController(rootView: v))
            w.title = "FaceID Mac"; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false
            w.center(); setup = w
        }
        NSApp.activate(ignoringOtherApps: true)
        setup?.makeKeyAndOrderFront(nil)
    }

    private func steps() -> [SetupStep] {
        let face = !pipeline.templates.isEmpty, pass = Store.exists("password")
        return [
            SetupStep(id: 1, title: "Камера", hint: "Чтобы видеть лицо", button: "Настройки",
                      done: AVCaptureDevice.authorizationStatus(for: .video) == .authorized) { [unowned self] in self.openCamera() },
            SetupStep(id: 2, title: "Универсальный доступ", hint: "Чтобы ввести пароль на блокировке", button: "Настройки",
                      done: Keys.allowed) { [unowned self] in self.openAX() },
            SetupStep(id: 3, title: "Лицо", hint: face ? "Записано" : "Займёт секунд 15", button: face ? "Записать заново" : "Записать лицо",
                      done: face) { [unowned self] in self.enroll() },
            SetupStep(id: 4, title: "Пароль от мака", hint: "Хранится в Keychain", button: pass ? "Сменить" : "Сохранить пароль",
                      done: pass) { [unowned self] in self.password() },
        ]
    }

    // MARK: Меню

    private var problem: String? {
        if AVCaptureDevice.authorizationStatus(for: .video) != .authorized { return "Нет доступа к камере" }
        if !Keys.allowed { return "Нет права «Универсальный доступ»" }
        if pipeline.templates.isEmpty { return "Лицо не записано" }
        if !Store.exists("password") { return "Пароль не сохранён" }
        if let b = unlocker.block { return "Остановлен: \(b.rawValue)" }
        return nil
    }

    private func icon() {
        let ok = problem == nil && Unlocker.enabled
        item.button?.image = NSImage(systemSymbolName: "faceid", accessibilityDescription: "FaceID Mac")
        item.button?.appearsDisabled = !ok
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        icon()
        menu.removeAllItems()
        func add(_ t: String, _ a: Selector?, on: Bool = false) {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.state = on ? .on : .off; menu.addItem(i)
        }
        add(problem ?? (Unlocker.enabled ? "Работает" : "Выключен"), nil)
        if AVCaptureDevice.authorizationStatus(for: .video) != .authorized { add("Открыть настройки камеры…", #selector(openCamera)) }
        if !Keys.allowed { add("Открыть настройки универсального доступа…", #selector(openAX)) }
        menu.addItem(.separator())
        add("Разблокировать лицом", #selector(toggleEnabled), on: Unlocker.enabled)
        add("Требовать моргание", #selector(toggleBlink), on: Unlocker.requireBlink)
        add("Запускать при входе", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        add(pipeline.templates.isEmpty ? "Записать лицо…" : "Записать лицо заново…", #selector(enroll))
        if !pipeline.templates.isEmpty {
            add("Добавить снимки в этом свете…", #selector(enrollMore))
            add("Проверка…", #selector(test))
        }
        add(Store.exists("password") ? "Сменить пароль…" : "Сохранить пароль…", #selector(password))
        add("Удалить лицо и пароль…", #selector(wipe))
        menu.addItem(.separator())
        add("Показать анимацию", #selector(demo))
        add("Окно настройки…", #selector(showSetup))
        add("Открыть лог", #selector(openLog))
        add("Выйти", #selector(quit))
    }

    @objc private func openCamera() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!) }
    @objc private func openAX() {
        CGRequestPostEventAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func demo() {
        let i = unlocker.island
        i.show(.scanning)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { i.show(.blink) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { i.show(.success) }
    }
    @objc private func openLog() { NSWorkspace.shared.open(Log.url) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func toggleEnabled() { Unlocker.enabled.toggle(); icon() }
    @objc private func toggleBlink() {
        if Unlocker.requireBlink { confirmOwner("отключить проверку моргания: тогда хватит и твоей фотографии") { Unlocker.requireBlink = false } }
        else { Unlocker.requireBlink = true }
    }
    @objc private func toggleLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch { alert("Не вышло", error.localizedDescription) }
    }

    // MARK: Лицо и пароль

    /// Touch ID или пароль: иначе за открытым маком любой записал бы своё лицо.
    private func confirmOwner(_ reason: String, _ then: @escaping () -> Void) {
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            if ok { DispatchQueue.main.async(execute: then) }
        }
    }

    @objc private func enroll() { confirmOwner("записать лицо") { self.open("Запись лица", .enroll(append: false)) } }
    @objc private func enrollMore() { confirmOwner("добавить снимки лица") { self.open("Ещё снимки", .enroll(append: true)) } }
    @objc private func test() { open("Проверка", .test) }

    private func open(_ title: String, _ mode: FaceModel.Mode) {
        window?.close()
        var append = false
        if case .enroll(let a) = mode { append = a }
        let model = FaceModel(mode: mode, camera: camera, pipeline: pipeline) { [weak self] new in
            guard let self else { return false }
            // Храним последние 100: старый свет вытесняется новым.
            let all = Array(((append ? self.pipeline.templates : []) + new).suffix(100))
            guard Store.saveTemplates(all) else { Log.w("эталоны не сохранились"); return false }
            self.pipeline.templates = all
            Log.w("эталонов теперь \(all.count)")
            self.icon()
            return true
        }
        let w = NSWindow(contentViewController: NSHostingController(rootView: FaceView(model: model) { [weak self] in self?.window?.close() }))
        w.title = title; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false; w.delegate = self
        w.center(); window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        model.start()
    }

    func windowWillClose(_ n: Notification) {
        guard n.object as? NSWindow === window else { return }
        camera.stop(); window = nil
    }

    @objc private func password() {
        let a = NSAlert()
        a.messageText = "Пароль от мака"
        a.informativeText = "Хранится в Keychain на этом маке и вводится на экране блокировки, когда узнано твоё лицо."
        let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        a.accessoryView = f
        a.addButton(withTitle: "Сохранить"); a.addButton(withTitle: "Отмена")
        a.window.initialFirstResponder = f
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return }
        guard Account.verify(f.stringValue) else { return alert("Пароль не подходит", "Мак его не принял, ничего не сохранено.") }
        let ok = Store.write("password", Data(f.stringValue.utf8))
        Log.w("пароль сохранён: \(ok)")
        if ok { unlocker.passwordChanged() } else { alert("Keychain не принял запись", "") }
    }

    @objc private func wipe() {
        let a = NSAlert()
        a.messageText = "Удалить лицо и пароль?"
        a.informativeText = "Вернуть нельзя, только записать заново."
        a.addButton(withTitle: "Удалить"); a.addButton(withTitle: "Отмена")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Store.delete("face"); Store.delete("password"); pipeline.templates = []; Log.w("данные удалены"); icon()
    }

    private func alert(_ t: String, _ s: String) {
        let a = NSAlert(); a.messageText = t; a.informativeText = s
        NSApp.activate(ignoringOtherApps: true); a.runModal()
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
