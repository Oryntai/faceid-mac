// Keychain: пароль и эталоны лица. Записи создаёт само приложение, поэтому читать без запроса может только его подпись.

import Foundation
import Security

enum Store {
    static let service = "local.faceid-mac"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func exists(_ account: String) -> Bool {
        var q = query(account)
        q[kSecReturnAttributes as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
    }

    @discardableResult
    static func write(_ account: String, _ data: Data) -> Bool {
        let st = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if st == errSecSuccess { return true }
        guard st == errSecItemNotFound else { return false }
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrLabel as String] = "FaceID Mac: \(account)"
        q[kSecAttrSynchronizable as String] = false
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) { SecItemDelete(query(account) as CFDictionary) }

    static let dim = 512
    static func loadTemplates() -> [[Float]] {
        guard let d = read("face"), !d.isEmpty, d.count % (dim * 4) == 0 else { return [] }
        let all = d.withUnsafeBytes { raw in (0..<d.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
        return stride(from: 0, to: all.count, by: dim).map { Array(all[$0..<$0 + dim]) }
    }
    static func saveTemplates(_ t: [[Float]]) -> Bool {
        write("face", t.flatMap { $0 }.withUnsafeBytes { Data($0) })
    }
}
