import Foundation
import Security

/// Saves printer settings: the access code in the Keychain, the rest in UserDefaults.
enum SettingsStore {
    private static let defaultsKey = "printer.settings.v1"
    private static let keychainService = "app.p1s.control.access-code"

    private struct Stored: Codable {
        var name: String
        var host: String
        var serial: String
        var certFingerprint: String?
        var mqttPort: UInt16?
        var ftpsPort: UInt16?
        var cameraPort: UInt16?
        /// Used only if the Keychain refuses the code, which can happen with
        /// some re-signing setups for sideloaded apps.
        var fallbackCode: String?
    }

    static func load() -> PrinterSettings? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let s = try? JSONDecoder().decode(Stored.self, from: data),
              let code = Keychain.read(service: keychainService, account: s.serial) ?? s.fallbackCode
        else { return nil }
        return PrinterSettings(
            name: s.name, host: s.host, serial: s.serial, accessCode: code,
            certFingerprint: s.certFingerprint,
            mqttPort: s.mqttPort, ftpsPort: s.ftpsPort, cameraPort: s.cameraPort
        )
    }

    static func save(_ settings: PrinterSettings) throws {
        if let old = load(), old.serial != settings.serial {
            Keychain.delete(service: keychainService, account: old.serial)
        }
        var fallbackCode: String?
        do {
            try Keychain.write(settings.accessCode, service: keychainService, account: settings.serial)
        } catch {
            fallbackCode = settings.accessCode
        }
        let stored = Stored(
            name: settings.name, host: settings.host, serial: settings.serial,
            certFingerprint: settings.certFingerprint,
            mqttPort: settings.mqttPort, ftpsPort: settings.ftpsPort, cameraPort: settings.cameraPort,
            fallbackCode: fallbackCode
        )
        UserDefaults.standard.set(try JSONEncoder().encode(stored), forKey: defaultsKey)
    }

    static func clear() {
        if let old = load() {
            Keychain.delete(service: keychainService, account: old.serial)
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Couldn't save the access code (Keychain error \(status))" }
    }

    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, service: String, account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
