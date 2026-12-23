Jellintosh obsahuje knihovny třetích stran, staticky přilinkované z balíčku [MPVKit 1.1.1](https://github.com/mpvkit/MPVKit) (varianta LGPL): mpv/libmpv, FFmpeg, libplacebo, libass, MoltenVK a další. Jejich zdrojové kódy, úpravy a licence odkazuje MPVKit.

LGPL verze 3 doplňuje GPL verze 3, proto jsou tu texty obou. Aplikaci si můžeš sestavit s vlastní verzí knihoven: uprav závislost v `macos/Package.swift` a spusť `macos/build.sh`.
