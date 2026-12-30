#!/bin/bash
# Baut die Replicam-Station, signiert sie und startet den Autostart-Dienst neu.
# © 2026 nexus-void · MIT
#
# Mit einem Apple-Development-Zertifikat signiert, bleibt die Freigabe in der macOS-Firewall bei jedem
# Neubau erhalten. Ohne Zertifikat wird ad hoc signiert — dann die Freigabe nach jedem Bau erneuern.
# Anderes Zertifikat: REPLICAM_SIGN_IDENTITY="Name" scripts/build-station.sh
set -euo pipefail
cd "$(dirname "$0")/.."
label="com.nexus-void.replicam-station"
identity="${REPLICAM_SIGN_IDENTITY:-Apple Development}"
swift build -c release --product replicam
if ! grep -qF "$identity" <<<"$(security find-identity -v -p codesigning)"; then
    echo "Kein Zertifikat '$identity' gefunden, signiere ad hoc. / No certificate found, signing ad hoc."
    identity="-"
fi
codesign -f -s "$identity" -i "$label" .build/release/replicam
if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
    launchctl kickstart -k "gui/$(id -u)/$label"
    echo "Station neu gestartet. / Station restarted."
fi
