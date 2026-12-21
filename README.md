# Zugbar

Live train info in your Mac's menu bar.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/window-dark.webp">
    <img src="docs/screenshots/window.webp" width="760" alt="On an ICE: speed, destination and connection, with the route on the map">
  </picture>
</p>

- **On board:** speed, next stop, delays, live GPS and tracks from the train's Wi-Fi, and an arrival estimate of its own
  for when the reported time can't be right
- **Online:** follow any train in Europe via [Transitous](https://transitous.org), with estimated position and speed
- **Planning:** connections between two stations with their changes and delays, and the trains running now on a map
- **Your journey:** when and where your train leaves, your coach and its platform sector, every train you change to,
  alerts for delays, track changes and tight or missed transfers; paste a connection shared from DB Navigator or
  bahn.de to set it all
- **Trip log:** every ride with its speed and delays, your year in figures and a map of the lines you've ridden
- Panel in the menu bar or a window of its own, each with or without the map
- English and German

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/panel-ice-dark.webp">
    <img src="docs/screenshots/panel-ice.webp" width="32%" align="top" alt="On an ICE, with destination and connection">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/panel-waiting-dark.webp">
    <img src="docs/screenshots/panel-waiting.webp" width="32%" align="top" alt="Waiting for the train: track, coach and sector">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/panel-plan-dark.webp">
    <img src="docs/screenshots/panel-plan.webp" width="32%" align="top" alt="Connections between two stations">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/trips-dark.webp">
    <img src="docs/screenshots/trips.webp" width="760" alt="The trip log: a year in figures and the lines ridden">
  </picture>
</p>

> [!NOTE]
> Vibe-coded hobby project, mostly written by Claude and built on
> [TrainStatusInfo](https://github.com/niklaswa/TrainStatusInfo), [onboardapis](https://github.com/felix-zenk/onboardapis),
> [ICE-Buddy](https://github.com/ICE-Buddy) and [Transitous](https://transitous.org). The portals are unofficial
> APIs. Not affiliated with DB, ÖBB, SNCF or ČD.

## Install

Download the [latest release](https://github.com/zuranihenry/zugbar/releases/latest) and move `Zugbar.app` to
`/Applications` (macOS 14+). It isn't notarized; allow it under *System Settings → Privacy & Security*, or:

```bash
xattr -dr com.apple.quarantine /Applications/Zugbar.app
```

Or build it: `make install`.

## Development

```bash
make demo
make test
swift run Zugbar --lookup "ICE 123"
swift run Zugbar --profile "ICE 123"   # speed profile for the current section
```

Portals live in `Sources/ZugbarCore/Providers/`.

[MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
