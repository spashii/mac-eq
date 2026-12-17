# mac-eq

Write EQ to USB-C DSP cables from a Mac. Supports the **Moondrop MAY**.

The Moondrop MAY stores its EQ on the cable. Moondrop's own app for that runs on Android and Windows; this writes it from macOS. After writing, the EQ stays on the cable and works on any phone or computer.

<img src="docs/screenshot.png" width="340" alt="mac-eq window: device status, frequency response, presets">

## Download

Download the latest version from [apps.firstversion.in/mac-eq/download](https://apps.firstversion.in/mac-eq/download), open the image and drag mac-eq to Applications. Requires macOS 14 or later, on Apple silicon or Intel. Or use Homebrew:

```sh
brew tap spashii/mac-eq https://github.com/spashii/mac-eq
brew trust spashii/mac-eq
brew install --cask mac-eq
```

The command line tool is in `mac-eq-cli-<version>.tar.gz` on the [releases page](https://github.com/spashii/mac-eq/releases/latest).

mac-eq updates itself. **mac-eq › Check for Updates…** checks right away, and an update that is downloaded waits until no write is running before it installs.

## Supported devices

| Device | USB ID | Status |
|---|---|---|
| Moondrop MAY | `35D8:1497` | Tested |

Each device is a plugin (see [Adding a device](#adding-a-device)).

## Use

**App:** open `mac-eq.app`, plug in the cable, select a preset. The window shows whether a device is connected and which preset is on it. If the cable is set to one of its built-in tunings, the window says so. Hover a preset to see its frequency response.

**Command line:**

```sh
mac-eq status            # connected device, active slot, active preset
mac-eq read              # the EQ on the device, band by band
mac-eq presets           # built-in presets with their preamp
mac-eq write flat        # write a preset and verify it
mac-eq devices           # supported devices
mac-eq read --trace      # print every USB frame
```

## Presets

| Preset | Sound |
|---|---|
| Flat | No EQ |
| Schranz | Sub and kick lifted, 300 Hz and 3.5 kHz lowered |
| Less bass | Everything below about 150 Hz lowered by 5 dB |
| Vocal | Presence around 2.5 kHz raised, low end and sibilance lowered |
| Bright | Treble above 6 kHz raised |
| Warm | Treble lowered, low mids raised |

Each preset's preamp cancels its highest boost at every sample rate the cable supports, plus 1 dB of headroom, so it doesn't clip.

## How a write works (Moondrop MAY)

1. Select the custom slot, send 9 band records and the filter coefficients for 44.1, 48, 96, 192 and 384 kHz, then commit. The cable echoes every frame; any frame that doesn't come back identical is sent again.
2. The MAY only applies an EQ when it saves it, and after saving it restarts: about 0.6 s after the commit it disconnects from USB for about 0.2 s.
3. When the device comes back, its audio interface returns after its control interface. mac-eq waits for the audio interface before talking to the cable again.
4. The EQ is read back from the cable and compared with what was written.

### Audio during a write

While the MAY restarts, macOS moves the default output to another device and back within a fraction of a second. Some players, Chromium-based browsers among them, sometimes stop in that switch. To avoid this, mac-eq moves the default output to the Mac's built-in output, muted, before saving, and moves it back once the MAY is ready. Audio pauses for about three seconds and resumes. The built-in output's mute and volume are restored afterwards.

The move is recorded in `~/Library/Application Support/mac-eq/parked-output.json` until it is undone. If mac-eq or the command line tool is killed in between, the next start of either puts the output back. Quitting the app during a write waits for the write to end.

The MAY has no preamp setting. The preamp is applied to the last band with gain, which lowers the whole curve without changing its shape.

## Permissions

If macOS asks for **Input Monitoring**, allow it. The cable's control interface is a HID device (it carries the inline volume buttons), which macOS protects.

## Privacy

Update checks and downloads go through apps.firstversion.in, which counts them by app, version and country and never stores your IP address.

## Build

Requires macOS 14 or later and the Xcode command line tools.

```sh
swift test
./build.sh    # build/mac-eq.app, build/mac-eq and build/mac-eq-<version>.dmg, ad hoc signed
```

`VERSION` holds the version and the commit count is the build number, which updates compare. `tools/release.sh` builds, signs, notarizes and writes the release into `site/appcast.xml` and `Casks/mac-eq.rb`; `--publish` also creates the GitHub release and pushes both files, and `--dry-run` builds without signing. It runs on the Mac that has the signing key, and `tools/verify-release.sh` then checks that the installed app updates to the release.

## Adding a device

```text
Sources/DSPCore      EQ model, filter maths, HID transport, audio routing, the DevicePlugin protocol
Sources/MoondropMay  the Moondrop MAY plugin
Sources/Devices      the list of plugins
Sources/AppCore      the app's states and transitions, without UI
Sources/App          the window
```

A plugin provides a `DeviceInfo` (name, USB vendor and product ID, band count and limits) and a `DSPDevice` that can read the device's state and write an EQ. Register it in `Sources/Devices/Devices.swift`.

## Credits

The Moondrop gen-1 protocol and the filter maths are ported from [FreeDSP Studio](https://github.com/EffectiveEquivalent/FreeDSP-Studio) (MIT). Its recorded reference values are used in the tests.

Updates use [Sparkle](https://github.com/sparkle-project/Sparkle) (MIT). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Not affiliated with Moondrop.

## License

MIT
