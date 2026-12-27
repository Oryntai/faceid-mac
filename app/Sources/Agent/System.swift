// Всё, что касается macOS: лог, состояние экрана, ввод клавиш, проверка пароля.

import Cocoa
import IOKit.pwr_mgt
import OpenDirectory

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/FaceID Mac.log")
    private static let q = DispatchQueue(label: "log")
    private static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss.SSS"; return f }()
    static func w(_ s: String) {
        let now = Date()
        q.async {
            let line = Data("\(fmt.string(from: now)) \(s)\n".utf8)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            if size < 1_000_000, let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line); try? h.close()
            } else { try? line.write(to: url) }
        }
    }
}

enum Screen {
    private static var session: [String: Any] { CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:] }
    /// Заблокирован именно наш сеанс, и он сейчас на экране (а не другой пользователь).
    static var locked: Bool {
        let d = session
        return (d["CGSSessionScreenIsLocked"] as? Bool ?? false) && (d["kCGSSessionOnConsoleKey"] as? Bool ?? false)
    }
    static var asleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    static func keepAwake() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("FaceID Mac" as CFString, kIOPMUserActiveLocal, &id)
    }
    /// Не даёт дисплею гаснуть `seconds` секунд. macOS гасит его через 5 с после блокировки — как раз когда
    /// начинается узнавание, и это выглядит как чёрная вспышка.
    static func holdDisplay(_ seconds: Double) {
        releaseDisplay()
        let props: [String: Any] = [kIOPMAssertionTypeKey: kIOPMAssertPreventUserIdleDisplaySleep,
                                    kIOPMAssertionNameKey: "FaceID Mac: экран только что заблокирован",
                                    kIOPMAssertionLevelKey: kIOPMAssertionLevelOn,
                                    kIOPMAssertionTimeoutKey: seconds, kIOPMAssertionTimeoutActionKey: kIOPMAssertionTimeoutActionRelease]
        IOPMAssertionCreateWithProperties(props as CFDictionary, &hold)
    }
    static func releaseDisplay() { if hold != 0 { IOPMAssertionRelease(hold); hold = 0 } }
    private static var hold: IOPMAssertionID = 0
    static var secondsSinceKey: Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) }
    static var secondsSinceActivity: Double {
        ([.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel] as [CGEventType])
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }
}

enum Keys {
    private static let src = CGEventSource(stateID: .hidSystemState)
    static var allowed: Bool { CGPreflightPostEventAccess() }

    private static func press(_ code: CGKeyCode, _ char: UniChar? = nil) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            e?.flags = []
            if var c = char { e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c) }
            e?.post(tap: .cghidEventTap)
        }
        usleep(20_000)
    }

    /// Вводит пароль в поле лок-экрана. Перед КАЖДЫМ символом проверяет, что экран ещё заблокирован:
    /// иначе (Touch ID успел раньше) остаток пароля ушёл бы в открытое приложение.
    static func enterPassword(_ s: String) -> Bool {
        for _ in 0..<10 { guard Screen.locked else { return false }; press(51) }
        for c in s.utf16 { guard Screen.locked else { return false }; press(49, c) }
        guard Screen.locked else { return false }
        press(36)
        return true
    }
}

enum Account {
    /// Проверяет пароль текущего пользователя, чтобы не сохранить опечатку.
    static func verify(_ password: String) -> Bool {
        guard let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let rec = try? node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil) else { return false }
        return (try? rec.verifyPassword(password)) != nil
    }
}
