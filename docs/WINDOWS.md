# Klient pro Windows

**Stav: návrh, žádný kód.**

## Volba

C# (.NET) + WinUI 3, přehrávání libmpv. Každá platforma má svoje nativní UI; společné je to, co rozhoduje o přehrávání.

| Společné | Zvlášť |
|---|---|
| `shared/device-profile.json` – co server smí poslat | okna, navigace, vzhled |
| `shared/mpv-options.json` – sekce `common` + `windows` (D3D11, d3d11va, WASAPI) | Keychain ↔ Credential Locker |
| pravidla níže | MPNowPlayingInfoCenter ↔ SystemMediaTransportControls |

Swift jádro se na Windows nepřenáší: kvůli zhruba 500 řádkům by se do C# musel tahat Swift runtime a most přes C ABI. `Client.swift` a `Playback.swift` se přepíšou 1:1.

## Pravidla, která musí platit stejně

1. Token jde v hlavičce `Authorization: MediaBrowser … Token="…"` a **jen na vlastní server**, nikdy na cizí adresu vysílání.
2. Živé HLS (`container == hls` nebo `.m3u8`) se přehrává ze zdroje, pokud adresa není loopback. Všechno ostatní přes `/Videos/{id}/stream?static=true` s `liveStreamId`.
3. Když přímé přehrání selže, jednou se zkusí znovu s `EnableDirectPlay=false` (překódování).
4. Při přepnutí kanálu se nejdřív počká na `Stopped` a `LiveStreams/Close`, teprve pak se otevře nový. Jinak server s jedním tunerem odmítne.
5. Po přerušeném otevírání se tuner taky zavírá.
6. Hlášení: `Playing`, `Progress` každých 10 s a při pauze, `Stopped`; po překódování `DELETE /Videos/ActiveEncodings`.
7. Funkce mpv se z UI vlákna volají jen v async variantě.

Testy v `CoreTests.swift` tahle pravidla (1, 2, 3) popisují příklady, v C# mají být stejné.

## Postup

1. Jádro v C# + testy. Jde vyvíjet i na Macu, .NET SDK 9 tu je.
2. libmpv v okně: `wid` = HWND potomka hlavního okna, ovládání v překryvné vrstvě.
3. Obrazovky podle macOS verze.
4. Sestavení na Windows (WinUI 3 se na Macu sestavit nedá): domácí PC nebo GitHub Actions.
