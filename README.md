# Zugbar

macOS menu bar app that shows speed, stops and delays of the train you're on.

<table>
  <tr>
    <td>Waiting</td>
    <td><picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-waiting-dark.webp">
      <img src="docs/screenshots/menu-waiting.webp" width="102" alt="Leaves in 21 minutes, 4 minutes late, platform 8">
    </picture></td>
  </tr>
  <tr>
    <td>On board</td>
    <td><picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-onBoard-dark.webp">
      <img src="docs/screenshots/menu-onBoard.webp" width="186" alt="287 km/h, Nürnberg Hbf in 18 minutes">
    </picture></td>
  </tr>
  <tr>
    <td>Changing</td>
    <td><picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-transfer-dark.webp">
      <img src="docs/screenshots/menu-transfer.webp" width="118" alt="RE 1 in 6 minutes, platform 12">
    </picture></td>
  </tr>
</table>

On an ICE, ÖBB Railjet or TGV INOUI the data comes from the train's Wi-Fi portal, so it works without internet. DB Regio
and ČD are implemented but untested.

Other trains are looked up online via [Transitous](https://transitous.org), long-distance trains by number and regional
trains by station. Their position is usually estimated from the timetable.

If you set your stop and your connection, you get notifications about delays, platform changes and tight transfers. Rides
on trains with a portal are logged locally.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/window-dark.webp">
    <img src="docs/screenshots/window.webp" width="756" alt="The window on an ICE: arrival, stops and the train on the map">
  </picture>
</p>

> [!NOTE]
> Vibe-coded hobby project, mostly written by Claude and built on
> [TrainStatusInfo](https://github.com/niklaswa/TrainStatusInfo), [onboardapis](https://github.com/felix-zenk/onboardapis),
> [ICE-Buddy](https://github.com/ICE-Buddy) and [Transitous](https://transitous.org). The portals are unofficial
> APIs. Not affiliated with DB, ÖBB, SNCF or ČD.

## Install

Download the [latest release](https://github.com/zuranihenry/zugbar/releases/latest) and move `Zugbar.app` to
`/Applications`. Requires macOS 14 or newer.

The app isn't notarized. Open it once, then allow it in System Settings under Privacy & Security, or run:

```bash
xattr -dr com.apple.quarantine /Applications/Zugbar.app
```

## Build

```bash
make install   # build and install
make demo      # run with a recorded ride
make test
```

[MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
