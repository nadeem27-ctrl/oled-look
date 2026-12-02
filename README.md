# Deep Black

A small macOS menu bar app for external monitors on Apple silicon Macs:

- **OLED look** – deeper blacks, darker shadows and slightly richer color on your external monitors (Mild / Medium / Strong).
- **Follow MacBook brightness** – when you change your MacBook's brightness with the keyboard keys, your external monitors follow along.

Your MacBook's built-in screen is never changed.

## Requirements

- Apple silicon Mac (M1 or later)
- macOS 14 Sonoma or later
- Xcode Command Line Tools (`xcode-select --install`) to build

## Build and install

```bash
git clone https://github.com/nadeem27-ctrl/deep-black.git
cd deep-black
./build.sh
open ~/Applications/"Deep Black.app"
```

`build.sh` compiles the app with `swiftc`, signs it ad hoc and copies it to `~/Applications`. There is no Xcode project.

A half-filled circle appears in the menu bar. Click it for the settings panel.

## Settings

| Setting | What it does |
| --- | --- |
| OLED look | Applies a "Deep Black" color profile to each external monitor. Mild, Medium or Strong. |
| Follow MacBook brightness | External monitors follow the built-in display's brightness. |
| Monitor backlight / Software dimming | *Monitor backlight* sends brightness to the monitor over DDC/CI (changes the real backlight). *Software dimming* lowers the picture level instead, for monitors that ignore DDC. |
| Darkest / Brightest | The external brightness range the MacBook's 0–100% maps onto. |
| Open at login | Starts the app when you log in. |

Quitting the app restores the monitors' original color profiles.

## How it works

**OLED look.** For each external display, the app reads macOS's own factory profile for that monitor and writes a modified copy to `~/Library/Application Support/Deep Black/Profiles`. The copy tells ColorSync that the panel is slightly brighter in the near-blacks, has a flatter gamma curve and less saturated primaries than it really has. ColorSync compensates, so the monitor ends up with crushed near-blacks, darker shadows and more saturated color. The profile is assigned per display with `ColorSyncDeviceSetCustomProfiles` and removed again when you turn the feature off or quit.

Only simple matrix + gamma profiles are supported, which is what macOS generates for most external monitors.

**Brightness sync.** The app polls the built-in display's brightness about 8 times a second and maps it onto the Darkest–Brightest range. Then it either:

- sends VCP code `0x10` (brightness) over DDC/CI through `IOAVService`, the way [MonitorControl](https://github.com/MonitorControl/MonitorControl) and [m1ddc](https://github.com/waydabber/m1ddc) do, or
- scales the display's output curve with `CGSetDisplayTransferByFormula` (software dimming).

Rapid changes are coalesced so the monitors only ever receive the latest value.

## Private APIs and limitations

- Reading the built-in brightness uses `DisplayServicesGetBrightness` from the private DisplayServices framework. DDC uses the private `IOAVServiceCreateWithService` and `IOAVServiceWriteI2C`. Both have been stable for years but are not public API, so a macOS update could break them. That's also why the app is not sandboxed and is not on the App Store.
- Some monitors don't answer DDC reads over HDMI. The app only writes, so that's fine. If your monitor ignores DDC writes too, use *Software dimming*.
- With the MacBook lid closed there's no built-in brightness to follow, so sync pauses.
- If auto-brightness is on, the monitors follow it too.
- Changing the OLED setting makes the monitors refresh their colors once. That's macOS reloading the profile.
- The app does not force full-range RGB over HDMI.

## Uninstall

1. Quit Deep Black from its panel. This restores the original color profiles.
2. Delete `~/Applications/Deep Black.app`.
3. Optionally delete `~/Library/Application Support/Deep Black` and run `defaults delete local.deepblack.app`.

## Development

- Sources are in `Sources/`: `AppState.swift` (settings and logic), `Displays.swift` (ColorSync, DDC, built-in brightness), `ICCProfile.swift` (profile builder) and `DeepBlackApp.swift` (UI).
- Run with `DEEPBLACK_DEBUG=1` to log every profile change and brightness send to stderr:
  `open --env DEEPBLACK_DEBUG=1 --stderr /tmp/deepblack.log ~/Applications/"Deep Black.app"`
- `DEEPBLACK_SNAPSHOT=1` briefly shows the settings panel in a normal window (useful for screenshots).

## License

[MIT](LICENSE)
