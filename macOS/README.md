# FieldHT for macOS

A native SwiftUI desktop app for macOS 14 or later. Radio control and packet
encoding are shared with the iPhone app; the desktop app adds Bluetooth Classic
audio through the radio's BS AOC service.

Radio, Connect and Settings follow the iPhone app's organization and shared
setting labels. The Mac uses a native sidebar, Channel A/B cards, an inline
channel table, and keyboard navigation. Audio, Digital and Activity live in a
separate Mac Tools section. Command-1/2/3 opens Radio/Connect/Settings;
Command-4/5 opens Audio/Digital; Command-comma opens Settings.

## Build and Run

Requires Xcode 16 or later with Swift 6 tools installed.

```sh
swift test --scratch-path .build/macos
bash scripts/build_macos.sh --run
```

Open `Package.swift` in Xcode to develop the Mac app. The iPhone Xcode project
and its existing scheme remain separate. The packaging script creates
`.build/macOS/FieldHT.app` with Bluetooth/microphone usage descriptions,
sandbox entitlements and bundled third-party licenses. The script selects a
valid Apple signing identity; `SIGN_IDENTITY` can select one explicitly.
`--install` installs in `~/Applications`, and `--run` installs and launches there.
Keep the same identity between builds so microphone authorization can persist.
Ad-hoc signing is limited to disposable builds with `ALLOW_ADHOC_SIGNING=1`.
Distribution requires
appropriate release signing and notarization or Mac App Store submission.

## Connect and Operate

1. Pair a compatible radio with the Mac in System Settings > Bluetooth.
2. In FieldHT, open Connect, refresh paired devices and connect your radio.
3. Load channels before enabling Audio. Full channel refresh pauses while audio
   is enabled to reduce Bluetooth contention.
4. Enable Bluetooth Audio to monitor receive audio or record it to WAV.
5. Check the transmit frequency and enable transmission before holding PTT,
   sending an audio file or sending a digital packet.

The Radio screen has a persistent PTT/receive-monitor dock. Audio Console adds
separate RX and microphone meters with peak hold and clipping indicators,
immediate receive mute, volume, recording, and stream/queue diagnostics. These
displays use incoming audio and do not add radio status polling. RX levels are
measured before monitor volume; muting does not stop receive recording.
Bluetooth audio runs independently of the UI, with a bounded receive jitter
buffer. Audio Link Details includes underrun/rebuffer and catch-up counters.

PTT defaults to hold-to-talk: hold the mouse on the control or focus it and hold
Space. Release, drag outside, press Escape, or use Command-period to stop. Space
is handled only by the focused PTT control, never globally or in text fields.
An explicit click-to-toggle mode and VoiceOver activation support latched use.
The display distinguishes microphone streaming from radio-confirmed TX.

Use Test Microphone to check input levels and permission without connecting a
radio. This test never sends audio over Bluetooth and stops after 60 seconds.
The Mac's default input/output devices are selected in System Settings > Sound.

Audio uses the Mac's default sound devices. Microphone/file transmission is
limited to 60 seconds. Command-period stops audio transmission. Leaving the app,
disconnecting or reconnecting disarms transmission. Reconnect stops after three
failed attempts and can always be cancelled.

Digital supports printable AX.25 UI/APRS packets using the radio TNC, with a
330-byte complete-frame limit, plus an experimental audio AFSK 1200 transmitter.
TNC acknowledgment means queued, not guaranteed RF delivery; transmission is
confirmed separately when the radio reports it. Software AFSK interoperability
and Bluetooth audio still require validation with each supported radio/firmware.
This is not support for DMR, arbitrary RF modulation, XARA, DART or FT8.

## Protocol and Dependencies

The audio service and framing are documented by
[HTCommander](https://github.com/Ylianst/HTCommander). SBC is the portable
Apache-2.0 Android Open Source Project codec, pinned to the revision listed in
`ThirdParty/SBC/NOTICE`; upstream notices and license are included in the app.
No Flutter, Catalyst or web UI is used.
