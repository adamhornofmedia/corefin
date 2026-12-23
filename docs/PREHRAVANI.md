# Pravidla přehrávání

Na čem stojí `Playback.swift` a `Player.swift`. Pravidla 1 až 3 hlídají testy v `CoreTests.swift`.

1. Token jde v hlavičce `Authorization: MediaBrowser … Token="…"` a **jen na vlastní server**, nikdy na cizí adresu vysílání.
2. Živé HLS (`container == hls` nebo `.m3u8`) se přehrává ze zdroje, pokud adresa není loopback. Všechno ostatní přes `/Videos/{id}/stream?static=true` s `liveStreamId`.
3. Když přímé přehrání selže, jednou se zkusí znovu s `EnableDirectPlay=false` (překódování).
4. Při přepnutí kanálu se nejdřív počká na `Stopped` a `LiveStreams/Close`, teprve pak se otevře nový. Jinak server s jedním tunerem odmítne.
5. Po přerušeném otevírání se tuner taky zavírá.
6. Hlášení: `Playing`, `Progress` každých 10 s a při pauze, `Stopped`; po překódování `DELETE /Videos/ActiveEncodings`.
7. Funkce mpv se z UI vlákna volají jen v async variantě.
