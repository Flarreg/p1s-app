import Foundation
import Security

/// Saves printer settings: the access code in the Keychain, the rest in UserDefaults.
enum SettingsStore {
    private static let defaultsKey = "printer.settings.v1"
    /// Every printer set up on this iPad, the current one included.
    private static let listKey = "printer.saved.v1"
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

    private static func settings(from s: Stored) -> PrinterSettings? {
        guard let code = Keychain.read(service: keychainService, account: s.serial) ?? s.fallbackCode else { return nil }
        return PrinterSettings(
            name: s.name, host: s.host, serial: s.serial, accessCode: code,
            certFingerprint: s.certFingerprint,
            mqttPort: s.mqttPort, ftpsPort: s.ftpsPort, cameraPort: s.cameraPort
        )
    }

    private static var current: Stored? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: data)
    }

    private static var list: [Stored] {
        get {
            if let data = UserDefaults.standard.data(forKey: listKey),
               let l = try? JSONDecoder().decode([Stored].self, from: data) {
                return l
            }
            // Before saved printers existed: start the list with the current one.
            return current.map { [$0] } ?? []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: listKey) }
        }
    }

    static func load() -> PrinterSettings? {
        current.flatMap(settings(from:))
    }

    /// Every saved printer, in the order they were added.
    static func savedPrinters() -> [PrinterSettings] {
        list.compactMap(settings(from:))
    }

    /// Save as the current printer and add it to the saved ones (or update
    /// it there). Other saved printers keep their access codes.
    static func save(_ settings: PrinterSettings) throws {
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
        var l = list
        if let i = l.firstIndex(where: { $0.serial == stored.serial }) { l[i] = stored } else { l.append(stored) }
        list = l
    }

    /// Forget a saved printer that isn't the current one.
    static func forget(serial: String) {
        guard current?.serial != serial else { return }
        Keychain.delete(service: keychainService, account: serial)
        list = list.filter { $0.serial != serial }
    }

    /// Forget the current printer, and remove it from the saved ones.
    static func clear() {
        if let old = current {
            Keychain.delete(service: keychainService, account: old.serial)
            list = list.filter { $0.serial != old.serial }
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Couldn't save the access code on this iPad (Keychain error \(status)). Try again, and restart the iPad if it keeps happening." }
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
