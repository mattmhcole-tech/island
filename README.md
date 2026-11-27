# Island

An iPhone Dynamic Island-style bar for Windows. A black pill sits in the top middle of your screen. It shows your battery and open windows, and it grows into a panel when you hover over it.

## Features

- **Compact pill:** the icon of the app you're using, how many windows are open, and your battery level
- **Hover to expand:** the time and date, battery detail ("Charging", "3h 12m left"), media and volume buttons, and every open window
- **Now Playing:** when music or video plays in any app that uses Windows media controls (Spotify, browsers, Media Player, and more), the pill shows the album art and a bouncing waveform. The panel shows the song, artist, and app.
- **System chips:** your Wi-Fi network and signal, CPU use, and memory use
- **No accidental pop-ups:** the mouse has to rest on the island for a moment before it opens. A click opens it right away.
- **Window switcher:** click a window to jump to it, or click **✕** to close it
- **Alerts:** the island pops open when you plug in or unplug the charger, and at 20% and 10% battery
- **Stays out of the way:** hides itself while a fullscreen video, game, or slideshow is in front
- **Tray icon:** show or hide the island, turn on "Start with Windows", or quit

Island is one PowerShell script. It needs nothing beyond what ships with Windows 10 and 11.

## Install

Paste this into PowerShell:

```powershell
irm https://raw.githubusercontent.com/mattmhcole-tech/island/main/install.ps1 | iex
```

Or download this repo and right-click **install.ps1** → **Run with PowerShell**.

The installer copies Island to `%LOCALAPPDATA%\Island`, adds it to the Start menu, sets it to start when you log in, and starts it.

To try it without installing, double-click **Start Island.cmd**.

## Uninstall

```powershell
irm https://raw.githubusercontent.com/mattmhcole-tech/island/main/uninstall.ps1 | iex
```

## Settings

Open `Island.ps1` and edit the `$Config` block at the top. You can change the widths, the gap from the top of the screen, the low-battery alert levels, how long alerts stay up, and whether the island hides during fullscreen apps.

## License

MIT
