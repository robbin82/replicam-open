// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore
import Security
import ReplicamTransport

/// Kopplungsschlüssel im Schlüsselbund — nur auf diesem Gerät, nicht in iCloud,
/// nur lesbar, solange das iPhone nach dem Neustart einmal entsperrt wurde.
enum PairingStore {
    private static let service = "\(ProductInfo.identifier).pairing"
    private static let account = "station"

    static func load() -> PairingSecret? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else {
            if status != errSecItemNotFound { appLog.warning("Schlüsselbund: \(status)") }
            return nil
        }
        do { return try PairingSecret.parse(text) } catch {
            appLog.warning("Gespeicherte Kopplung ungültig: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func save(_ secret: PairingSecret) throws {
        remove()
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: Data(secret.pairingURL.utf8),
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func remove() {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(query as CFDictionary)
    }
}
