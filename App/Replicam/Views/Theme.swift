// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import ReplicamCore

/// Gemeinsames Erscheinungsbild im nexus-void-Stil „Violet Hour“:
/// dunkles Pflaume, Violett als Marke, Neon nur für Markenzeichen, Primärknopf und Zustände.
/// Farben hier ändern, wirkt überall.
enum Theme {
    static let void = Color(hex: 0x0B0112)
    static let night = Color(hex: 0x14031C)
    static let panel = Color(red: 28 / 255, green: 8 / 255, blue: 42 / 255).opacity(0.72)
    static let line = Color(hex: 0x3F0A58)
    static let violet = Color(hex: 0xB44DFF)
    static let magenta = Color(hex: 0xFF3EC8)
    /// Zustand: „live“, erledigt, Zeitangaben. Ein eigenes Grün gibt es nicht.
    static let ice = Color(hex: 0x4DF0FF)
    static let text = Color(hex: 0xECE2FB)
    static let muted = Color(hex: 0xA991C4)
    static let amber = Color(hex: 0xE8AC54)
    static let alert = Color(hex: 0xFF6B9A)
    static let alertText = Color(hex: 0xFFD6E4)
    /// Heller Röhrenrahmen und Text auf Neon.
    static let tube = Color(hex: 0xF6DCFF)

    static let accent = violet
    static let card = panel
    static let stroke = line
    static let corner: CGFloat = 10

    static var background: some View {
        LinearGradient(colors: [night, void], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }

    /// Titel der Navigationsleiste in Tilt Neon — SwiftUI reicht dafür keine eigene Schrift durch.
    @MainActor static func configureUIKit() {
        let bar = UINavigationBarAppearance()
        bar.configureWithTransparentBackground()
        if let inline = UIFont(name: FontName.neon, size: 19),
           let large = UIFont(name: FontName.neon, size: 32) {
            bar.titleTextAttributes = [.font: inline, .foregroundColor: UIColor(text)]
            bar.largeTitleTextAttributes = [.font: large, .foregroundColor: UIColor(text)]
        } else {
            appLog.warning("Schrift Tilt Neon fehlt im Bundle — Systemschrift für Titel")
        }
        UINavigationBar.appearance().standardAppearance = bar
        UINavigationBar.appearance().scrollEdgeAppearance = bar
        if let mono = UIFont(name: FontName.mono, size: 13) {
            UISegmentedControl.appearance().setTitleTextAttributes([.font: mono], for: .normal)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// PostScript-Namen der Schriften im Bundle (`Fonts/`, alle SIL OFL).
enum FontName {
    static let neon = "TiltNeon-Regular"
    static let poster = "DelaGothicOne-Regular"
    static let grotesk = "Space Grotesk"
    static let mono = "ShareTechMono-Regular"
}

extension Font {
    /// Seitentitel und Marke.
    static func neon(_ size: CGFloat, relativeTo style: TextStyle = .largeTitle) -> Font {
        .custom(FontName.neon, size: size, relativeTo: style)
    }

    /// Karten- und Kacheltitel, kurze Schlagworte.
    static func poster(_ size: CGFloat, relativeTo style: TextStyle = .headline) -> Font {
        .custom(FontName.poster, size: size, relativeTo: style)
    }

    /// Fließtext. Nie unter 14 pt, deshalb Fußnote und Bildunterschrift auf 14.
    static func grotesk(_ style: TextStyle = .body, _ weight: Weight = .regular) -> Font {
        let size: CGFloat = switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .body, .headline: 17
        case .callout: 16
        case .subheadline: 15
        default: 14
        }
        return .custom(FontName.grotesk, size: size, relativeTo: style).weight(weight)
    }

    /// Beschriftungen, Knöpfe, Zahlen — immer als Versalien, gesperrt.
    static func mono(_ size: CGFloat = 13, relativeTo style: TextStyle = .caption) -> Font {
        .custom(FontName.mono, size: size, relativeTo: style)
    }
}

extension View {
    /// Mono-Versalien, gesperrt um 0,2 em.
    func monoCaps(_ size: CGFloat = 13) -> some View {
        font(.mono(size)).textCase(.uppercase).tracking(size * 0.2)
    }

    /// Neonröhre für Schrift: weißer Kern, farbiger Schein (für große Schrift).
    func neonGlow(_ color: Color) -> some View {
        shadow(color: .white.opacity(0.8), radius: 1)
            .shadow(color: color.opacity(0.9), radius: 6)
            .shadow(color: color.opacity(0.6), radius: 16)
    }

    /// Hinweis über dem Kamerabild: dunkler Grund, Rahmen und Schrift in der Zustandsfarbe.
    func hintBox(_ color: Color) -> some View {
        foregroundStyle(color)
            .padding(10)
            .background(Theme.void.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.corner))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner).strokeBorder(color.opacity(0.8)))
    }
}

/// Listeninhalt auf Panel-Grund statt im grauen Standard. `listRowBackground` wirkt nur auf
/// Zeilen und Abschnitte, nicht auf die ganze Liste — deshalb dieser Rahmen um den Inhalt.
struct PanelRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Group { content }.listRowBackground(Theme.panel)
    }
}

/// Erklärtext unter einem Abschnitt: 14 pt, gedämpft.
struct SectionFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Group { content }.font(.grotesk(.footnote)).foregroundStyle(Theme.muted)
    }
}

/// Abschnittskopf in Listen: Mono-Versalien in hellem Magenta.
struct SectionLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).monoCaps(12).foregroundStyle(Theme.magenta.mix(with: .white, by: 0.45))
    }
}

extension Section where Parent == SectionLabel, Footer == EmptyView, Content: View {
    /// `Section(label: "Titel") { … }` mit einheitlichem Abschnittskopf.
    @MainActor init(label: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { SectionLabel(label) })
    }
}

/// Der eine leuchtende Knopf je Bildschirm: heller Röhrenrahmen, Mono-Versalien.
struct NeonButtonStyle: ButtonStyle {
    /// Bernstein statt Violett, wenn trotz Warnung fortgefahren wird.
    var warning = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let glow = warning ? Theme.amber : Theme.violet
        configuration.label
            .monoCaps(14)
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(Color(hex: 0xFBEFFF))
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(glow.opacity(configuration.isPressed ? 0.3 : 0.12), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(warning ? Theme.amber : Theme.tube, lineWidth: 1.5))
            .shadow(color: glow.opacity(isEnabled ? 0.9 : 0), radius: 8)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Zweitrangige Knöpfe: nur Haarlinie.
struct GhostButtonStyle: ButtonStyle {
    /// `false` für Werte wie Suchbegriffe, deren Schreibweise zählt.
    var caps = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(caps ? .mono(13) : .grotesk(.subheadline))
            .textCase(caps ? .uppercase : nil)
            .tracking(caps ? 13 * 0.2 : 0)
            .lineLimit(1)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.void.opacity(configuration.isPressed ? 0.9 : 0.6), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.muted.opacity(0.6)))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

extension ScanKind {
    /// Illustration der Aufnahmeart im Asset-Katalog.
    var artwork: String {
        switch self {
        case .object: "ModeObject"
        case .turntable: "ModeTurntable"
        case .room: "ModeRoom"
        }
    }

    /// Ein Satz, der sagt, wann diese Art die richtige ist.
    var tagline: String {
        switch self {
        case .object: L("Herumgehen")
        case .turntable: L("iPhone fest, Teller drehen")
        case .room: L("Räume und Flächen")
        }
    }
}

extension View {
    /// Listen und Formulare auf dem App-Hintergrund statt im grauen Standard.
    func scannerBackground() -> some View {
        scrollContentBackground(.hidden).background(Theme.background)
    }

}

/// Großer Startknopf einer Aufnahmeart mit Illustration.
struct ModeCard: View {
    let kind: ScanKind
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Die Fläche gibt das Format vor, das Bild füllt sie nur — sonst bestimmt das
            // gefüllte Bild die Breite und die Karten laufen über den Rand.
            Color.clear
                .aspectRatio(0.72, contentMode: .fit)
                .overlay { Image(kind.artwork).resizable().scaledToFill() }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(kind.displayName).font(.poster(15)).foregroundStyle(Theme.text)
                        Text(kind.tagline).font(.grotesk(.caption)).foregroundStyle(Theme.muted)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, Theme.void.opacity(0.8), Theme.void.opacity(0.95)],
                                               startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.line))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Neuer Scan: \(kind.displayName)")
        .accessibilityHint(kind.tagline)
    }
}

/// Markenzeichen „REPLICAM“ in Tilt Neon als Röhre: „REPLI“ violett, „CAM“ magenta.
struct Wordmark: View {
    var size: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text("REPLI").foregroundStyle(Theme.tube).neonGlow(Theme.violet)
                Text("CAM").foregroundStyle(Color(hex: 0xFF8ADB)).neonGlow(Theme.magenta)
            }
            .font(.neon(size))
            .tracking(size * 0.04)
            // Der Schein braucht rund 56 pt Luft, sonst endet er an einer sichtbaren Kante
            //. Die Luft zählt nicht zum Layout.
            .padding(56)
            .padding(-56)
            Text("Scannen · Finden · Drucken").monoCaps(12).foregroundStyle(Theme.muted)
            Text(verbatim: "by nexus-void").monoCaps(11).foregroundStyle(Theme.muted.opacity(0.8))
        }
        .textCase(nil)
        .padding(.vertical, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Replicam")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Leichtes Eindrücken beim Tippen — fühlt sich an wie ein echter Knopf.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// Zustandskapsel: Haarlinie mit kleinem Farbpunkt, kein gefüllter Grund.
struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).monoCaps(12).foregroundStyle(color == Theme.muted ? Theme.muted : Theme.text)
        }
        .lineLimit(1)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .overlay(Capsule().strokeBorder(Theme.line))
        .accessibilityElement(children: .combine)
    }
}
