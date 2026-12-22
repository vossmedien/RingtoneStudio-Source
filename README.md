# Ringtone Studio 1.1.0

[Deutsch](#deutsch) · [English](#english) · [DMG & SHA-256](https://github.com/vossmedien/RingtoneStudio-Source/releases/latest)

## Deutsch

Wähle eine lokale Audiodatei oder nimm über die sichtbare Systemauswahl auf. Höre die Auswahl in der Wellenform an und schicke 1 bis 30 Sekunden mit einem Klick per AirDrop auf dein iPhone. Dort tippst du ab iOS 26 auf „Teilen“ und „Als Klingelton verwenden“. Mit iOS 18 oder älter hilft GarageBand. Alternativ speicherst du den Ton als .m4r oder .m4a. Die App verarbeitet Audio lokal und benötigt keinen API-Schlüssel.

### Auf dem Mac bauen

Für den Entwicklungsbuild auf Apple Silicon brauchst du macOS 14 oder neuer, ein aktuelles Xcode mit den passenden SDKs, XcodeGen ab 2.46 und FFmpeg für die synthetischen Testtöne. Das Buildskript erzeugt die Testdaten und das Xcode-Projekt.

    ./Scripts/build.sh
    ./Scripts/run.sh

Tests laufen mit ./Scripts/test.sh. Die Quellen der iOS-App und der ReplayKit-Erweiterung sind enthalten. Für den Simulator mit iOS 26 nutze ./Scripts/build-ios.sh. Für echte iOS-Geräte brauchst du ein eigenes Entwicklungsteam und passende Bundle-IDs, App Groups und Provisioning-Profile. Der Mac-Download enthält die macOS-App.

## English

Choose a local audio file or select a recording source using the system picker. Preview a 1–30 second selection and send it to your iPhone via AirDrop with one click. On iOS 26 or later, tap Share and “Use as Ringtone”. On iOS 18 or earlier, use GarageBand. You can also save the clip as .m4r or .m4a. Audio stays local and no API key is required.

For an Apple silicon development build, use macOS 14 or later, current Xcode with the required SDKs, XcodeGen 2.46+ and FFmpeg for the synthetic test tones. Run the two commands above. Run ./Scripts/test.sh for tests and ./Scripts/build-ios.sh for the iOS 26 simulator. Physical iOS devices require your own development team, app identifiers, app groups and profiles.

## License

Ringtone Studio is free software under the GNU General Public License, version 3 or any later version (GPL-3.0-or-later). See [LICENSE](LICENSE). It comes without warranty.
