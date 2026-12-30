# Replicam

**3D-Scans mit dem iPhone und dem eigenen Mac.** Von [nexus-void](https://nexus-void.com) · [English version](README.md)

Objekte und Räume mit dem iPhone (LiDAR) aufnehmen, auf dem eigenen Mac berechnen und auf dem iPhone
ansehen, auch in AR. Ohne Abo, ohne Konto, ohne Cloud. App und Station gibt es auf Deutsch und Englisch.

## Voraussetzungen

- iPhone mit LiDAR und iOS 18 oder neuer. Entwickelt auf einem iPhone 15 Pro, andere Geräte sind ungetestet.
- Mac mit Apple-Chip und macOS 15 oder neuer. Entwickelt unter macOS 26, anderes ist ungetestet.
- Xcode (gebaut mit 27.3) und [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- Eine Apple-ID. Mit kostenlosem Konto läuft die App **7 Tage** und muss dann neu aus Xcode aufgespielt
  werden, mit bezahlter Entwicklermitgliedschaft ein Jahr.

Einen fertigen Download gibt es nicht: App und Station baust du selbst.

## Einrichtung

1. **Station auf dem Mac**
   ```sh
   scripts/build-station.sh           # bauen und signieren
   .build/release/replicam install    # beim Anmelden starten
   .build/release/replicam pair       # QR-Code anzeigen
   ```
   Ist die macOS-Firewall an, die Station einmal freigeben, denn macOS blockt Hintergrunddienste ohne
   Nachfrage:
   ```sh
   sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add "$PWD/.build/release/replicam" \
     --unblockapp "$PWD/.build/release/replicam"
   ```
2. **App auf dem iPhone**
   ```sh
   cp App/Local.example.xcconfig App/Local.xcconfig   # eigene Team-ID und Bundle-ID eintragen
   cd App && xcodegen && open Replicam.xcodeproj
   ```
   iPhone anschließen und in Xcode ▶ drücken. Beim ersten Start „Lokales Netzwerk“ erlauben.
3. **Koppeln:** in der App Einstellungen → **Mac koppeln** → QR-Code scannen.

Läuft [Tailscale](https://tailscale.com) auf beiden Geräten, merkt sich die Kopplung auch eine Adresse für
unterwegs. Eine andere gibt `replicam pair --host <name>` vor.

## Anpassen

`replicam config` schreibt und zeigt die `config.json` der Station:

| Feld | Bedeutung | Voreinstellung |
|---|---|---|
| `visionModel` | Ollama-Modell für „Teil finden“, leer = aus. Auch in der App wählbar | `qwen4:35b-a3b-nvfp4` |
| `ollamaURL` | Adresse von Ollama | `http://127.0.0.1:11434` |
| `slicerBundleID` | Programm, das das Druck-STL öffnet | `com.bambulab.bambu-studio` |
| `port` | Fester Port, nach Änderung neu koppeln | `50800` |

- **Sprache:** folgt dem System. `REPLICAM_LANGUAGE=de` oder `en` legt sie für die Station fest. Meldungen,
  die auf dem Mac entstehen, kommen in der Sprache des Macs. Für eine weitere Sprache
  `Sources/ReplicamCore/Resources/en.lproj` und `App/Replicam/en.lproj` kopieren, übersetzen und das Kürzel
  in `L10n.supported` und `CFBundleLocalizations` ergänzen. `scripts/check-translations.py` meldet fehlende Texte.
- **Aussehen:** Farben und Schriften stehen in `App/Replicam/Views/Theme.swift`.
- **Kennungen:** in `Sources/ReplicamCore/ProductInfo.swift`, `scripts/build-station.sh` und `App/Local.xcconfig`.

## Teil finden (optional)

Ein Teil oder seine Teilenummer fotografieren und bei MakerWorld, Printables, Thingiverse oder im Web nach
druckbaren Modellen suchen. Text liest das iPhone selbst. Zum Erkennen von Objekten braucht es
[Ollama](https://ollama.com) auf dem Mac und ein Modell, das Bilder versteht. Das voreingestellte belegt
rund 36 GB; jedes andere Bildmodell aus Ollama lässt sich in der App unter Einstellungen → Fotoerkennung wählen.

## Datenschutz

- Bilder und Modelle gehen nur zwischen deinem iPhone und deinem Mac hin und her, verschlüsselt mit einem
  Schlüssel aus dem QR-Code. Es gibt keine Telemetrie und keinen Server von uns.
- **Der QR-Code ist der Schlüssel, halte ihn geheim.** Wer ihn hat, kann sich mit deiner Station verbinden, sobald
  er sie im Netz erreicht. Nicht fotografieren, nicht teilen, nicht in Screenshots oder Videos zeigen. Hat ihn doch
  jemand gesehen: `replicam pair --new`, dann `replicam install` (startet die Station neu, erst danach ist der alte
  Schlüssel ungültig) und das iPhone neu koppeln.
- Eine Suche öffnet die gewählte Website mit deinem Suchbegriff.
- **Fotoerkennung mit einem Modell, das nicht lokal läuft:** Ollama bietet auch Cloud-Modelle an, und
  `ollamaURL` kann auf einen anderen Rechner zeigen. Dann verlassen Fotos deinen Mac. Die App warnt beim
  Auswählen und fragt **vor jedem Foto** nach; ohne Zustimmung sendet die Station nichts. Sende keine Fotos
  mit Personen, Adressen oder vertraulichen Dingen.
- Das iPhone löscht Rohbilder erst, wenn das Modell geprüft angekommen ist. Der Mac behält sie 3 Tage für
  die Nachbearbeitung.

## Bekannte Grenzen

- Der **Drehteller-Modus** ist experimentell und noch nicht mit einem vollständigen echten Scan bestätigt.
- Die Schwellen des Testbilds stammen aus künstlichen Bildern und Erfahrungswerten.
- Glänzende, durchsichtige und strukturlose Flächen sind für jede Photogrammetrie schwierig.
- Kommentare im Code und Log-Meldungen sind auf Deutsch.

Qualitätsstufen und Aufbau des Codes stehen in der [englischen Fassung](README.md).

## Lizenz

[MIT](LICENSE) · © 2026 [nexus-void](https://nexus-void.com)

Die Schriften stehen unter der SIL Open Font License (Texte in `App/Replicam/Fonts`). Die Formel für die
Bewegungsunschärfe folgt SpAItials [Aufnahme-Prototyp](https://github.com/spaitial-ai/spaitial-capture-prototype)
(MIT-0). Replicam ist unabhängig und steht in keiner Verbindung zu Apple, Bambu Lab, Ollama, Tailscale oder den
genannten Modellplattformen.
