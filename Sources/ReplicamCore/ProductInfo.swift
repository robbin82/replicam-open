// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

/// Angaben, die App und Station gleich verwenden — eine Quelle statt zweier Kopien.
/// Wer eine eigene Fassung baut, ändert die Kennung hier und die Bundle-ID in `App/Local.xcconfig`.
public enum ProductInfo {
    /// Steht vor Logs, Schlüsselbund-Eintrag, Datenordner und Autostart-Dienst.
    public static let identifier = "com.nexus-void.replicam"
    public static let website = "https://nexus-void.com"
    public static let copyright = "© 2026 nexus-void"
}
