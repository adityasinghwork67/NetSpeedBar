# NetSpeedBar

<p align="center">
  <img src="icon_1024.png" width="128" alt="NetSpeedBar Icon" />
</p>

A lightweight, native macOS menu bar & floating overlay network speed monitor built with Swift and AppKit — zero third-party dependencies, no `sudo` required.

## Features

- **Compact Floating Overlay** — Always-on-top, translucent pill that blends with dark and light apps so your speed stays visible even on notched or crowded menu bars. Draggable anywhere and remembers its position. Toggle it off anytime (`⌘F`) while keeping the menu bar indicator running.
- **Menu Bar Indicator** — Compact 2-line stacked or single-line layout with monospaced digits. Hold `⌘` and drag to pin it next to Wi-Fi/Clock.
- **Works with RNDIS USB Tethering, Wi-Fi & Ethernet** — Uses macOS `sysctl` routing table (`NET_RT_FLAGS` / `NET_RT_IFLIST2`) to automatically follow the active default route (`utun*`, `en*`, `pdp_ip*`, `bridge*`) without double-counting VPN tunnels. Also includes a manual interface picker.
- **Explicit Unit Labels** — Defaults to clear **`KB/s` / `MB/s`** or **`Kbps` / `Mbps`** labels, with an option to switch to compact `K` / `M` / `G` labels.
- **Background Per-App Data Usage Tracker** — Polls `nettop` every 3 seconds on a background queue (no root/sudo needed), groups helper processes under their parent `.app` name with real app icons, and lets you inspect live speed and session totals anytime via **Open App Data Usage…** (`⌘U`) or by double-clicking the floating pill.
- **Launch at Login** — Native `SMAppService.mainApp` integration (macOS 13+).

## Requirements

- macOS 13.0 or later
- Apple Swift compiler (`swiftc`) — included with Xcode Command Line Tools (`xcode-select --install`)

## Build & Install

```bash
chmod +x build.sh
./build.sh
cp -R NetSpeedBar.app /Applications/NetSpeedBar.app
open /Applications/NetSpeedBar.app
```

To regenerate the app icon from source:

```bash
swift generate_icon.swift icon_1024.png
```

## Tips

- **Pin menu bar position:** Hold `⌘` (Command) and drag the NetSpeedBar menu bar readout right next to your Wi-Fi icon.
- **Hide the floating pill:** Click the menu bar readout → **Show Floating Overlay** (`⌘F`), or uncheck **Floating overlay** in the App Data Usage window.
- **Open App Data Usage:** Click the menu bar readout → **Open App Data Usage…** (`⌘U`), double-click the floating pill, or launch **NetSpeedBar** from Applications/Spotlight.

## License

MIT License — see [LICENSE](LICENSE).
