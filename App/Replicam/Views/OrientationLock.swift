// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

/// Die App ist fürs Hochformat gebaut (Aufnahme, Listen). Nur die Vollbild-Ansicht des Modells
/// darf sich ins Querformat drehen. `Info.plist` erlaubt deshalb alle Richtungen außer Kopfüber,
/// und diese Sperre schränkt zur Laufzeit wieder auf Hochformat ein.
@MainActor
enum OrientationLock {
    private(set) static var allowed: UIInterfaceOrientationMask = .portrait

    static func set(_ mask: UIInterfaceOrientationMask) {
        allowed = mask
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        // Alle sichtbaren Controller neu fragen lassen, auch den des Vollbilds.
        var controller = scene.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
        if mask == .portrait {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
                appLog.info("Zurückdrehen ins Hochformat abgelehnt: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.allowed }
    }
}
