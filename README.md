# Corefin

Nativní klient [Jellyfinu](https://jellyfin.org) pro macOS, napsaný ve SwiftUI.

*A native Jellyfin client for macOS. The interface is available in English, Czech, Polish and Slovak and follows your system language.*

- **Filmy, seriály, videa:** pokračování od uložené pozice, další díl, kapitoly, náhledy scén, přeskočení úvodu, titulky a zvukové stopy, HDR
- **Živá TV:** kanály, programová mřížka, nahrávání pořadů i celých sérií, plán nahrávání, přepínání šipkami
- **Hudba:** alba, umělci, skladby, playlisty, fronta, texty, mediální klávesy
- **AirPlay** videa a živé TV do televize (tlačítko v přehrávači)
- **Fotky** v aplikaci, **knihy** s obálkami a autory, otevírají se ve výchozí čtečce
- Přihlášení heslem i přes Quick Connect, víc účtů, hledání serveru v síti
- Rozhraní česky, anglicky, polsky a slovensky

## Instalace

Potřebuješ Mac s Apple Silicon (M1 a novější) a macOS 15 nebo novější.

1. Stáhni `Corefin-AppleSilicon.zip` z [posledního vydání](https://github.com/adamhornofmedia/corefin/releases/latest) a rozbal ho.
2. Přesuň Corefin do Aplikací a otevři ho. macOS ho napoprvé zablokuje, protože není notarizovaný.
3. Otevři Nastavení systému → Soukromí a zabezpečení a dole klikni na **Přesto otevřít**.

Je to raná verze. Přehrávání je vyzkoušené hlavně na veřejném demo serveru Jellyfinu, přenos přes AirPlay do skutečné televize zatím ne.

## Sestavení (macOS 15+, Apple Silicon)

Stačí Command Line Tools, Xcode není potřeba.

    cd macos
    ./build.sh          # dist/Corefin.app
    ./test.sh           # testy jádra

Aplikace je podepsaná jen lokálně. Na cizím Macu ji macOS napoprvé zablokuje, povolí se v Nastavení → Soukromí a zabezpečení.

## Jazyky

Jazyk se řídí systémem, při jiném jazyce se použije angličtina. Jen pro Corefin ho změníš v Nastavení systému → Obecné → Jazyk a oblast → Aplikace.

Překlady jsou v `macos/Resources/*.lproj`, klíčem je český text. `./preklady.sh` ohlídá, že nic nechybí.

## Ovládání přehrávače

mezerník pauza · ← → skok (délka v Nastavení) · ↑ ↓ hlasitost, u TV kanály · F celá obrazovka · M ztlumit · S přeskočit úvod · N/P další/předchozí · Esc zavřít

## AirPlay

mpv obraz přes AirPlay poslat neumí, takže po otevření nabídky zařízení převezme video systémový AVPlayer a server mu ho posílá jako HLS (`macos/airplay-profile.json`). H.264 a HEVC se jen přebalí, ostatní formáty server převede. Když se žádné zařízení nevybere, vrátí se video do 15 s do mpv.

- Televize si stream stahuje ze serveru sama. Musí na něj vidět a dostane v adrese přihlašovací token.
- Zvuk hudby se posílá na reproduktory přes zvukový výstup macOS (Ovládací centrum), ne tímhle tlačítkem.
- Hlasitost nad 100 %, poměr stran a posun titulků při AirPlay nejsou.

## Zkoušení živé TV bez tuneru

    python3 tools/falesna-tv.py
    COREFIN_SERVER=http://127.0.0.1:8099 COREFIN_USER=demo macos/dist/Corefin.app/Contents/MacOS/Corefin

`COREFIN_LOG=/cesta/mpv.log` zapne log přehrávače. **Obsahuje přihlašovací token**, neposílej ho dál.

## Složky

| | |
|---|---|
| `shared/` | profil zařízení a volby mpv |
| `macos/Sources/JellyfinCore` | API Jellyfinu a výběr streamu, bez UI |
| `macos/Sources/Corefin` | SwiftUI aplikace a obal nad libmpv |
| `tools/` | testovací server s živou TV |

Přehrává [mpv](https://mpv.io) přes [MPVKit](https://github.com/mpvkit/MPVKit) (varianta LGPL).

## Licence

Kód Corefinu je pod licencí [MIT](LICENSE). Knihovny třetích stran mají vlastní licence (mpv a FFmpeg LGPL), najdeš je ve složce `licence/`. Neoficiální projekt, není spojený s projektem Jellyfin ani se společností Apple.
