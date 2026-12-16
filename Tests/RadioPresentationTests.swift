import Foundation

@main
enum RadioPresentationTests {
    static func main() {
        var failures = 0

        func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
            if actual != expected {
                failures += 1
                fputs("FAIL: \(message). Expected \(expected), got \(actual)\n", stderr)
            }
        }

        expectEqual(RadioPresentation.sMeterLabel(forPercent: 0), "S0", "0% is S0")
        expectEqual(RadioPresentation.sMeterLabel(forPercent: 50), "S5", "50% is S5")
        expectEqual(RadioPresentation.sMeterLabel(forPercent: 100), "S9+", "100% is S9+")
        expectEqual(RadioPresentation.sMeterLabel(forPercent: -1), "S0", "signal clamps below zero")
        expectEqual(RadioPresentation.sMeterLabel(forPercent: 200), "S9+", "signal clamps above 100")
        expectEqual(
            RadioPresentation.channelMenuLabel(channelID: 0, name: "  Local Repeater  "),
            "1. Local Repeater",
            "channel menu labels include the channel number and trimmed name"
        )
        expectEqual(
            RadioPresentation.channelMenuLabel(channelID: 4, name: ""),
            "5. Unnamed channel",
            "blank channel names use a clear fallback"
        )
        expectEqual(
            RadioPresentation.screenTimeoutOptions.map(\.label),
            [
                "Never", "3 seconds", "4 seconds", "5 seconds", "6 seconds", "7 seconds",
                "8 seconds", "9 seconds", "10 seconds", "15 seconds", "20 seconds", "30 seconds",
                "1 minute", "90 seconds", "2 minutes", "3 minutes", "4 minutes", "5 minutes"
            ],
            "screen timeout matches the physical radio's documented choices"
        )
        expectEqual(
            RadioPresentation.screenTimeoutOptions.map(\.value),
            [31, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14, 20, 21, 22, 24, 26, 28],
            "screen timeout options preserve the radio's encoded values"
        )
        expectEqual(
            RadioPresentation.txHoldOptions.map(\.label),
            ["Off", "0.1 seconds", "0.2 seconds", "0.3 seconds", "0.4 seconds", "0.5 seconds", "0.6 seconds", "0.7 seconds", "0.8 seconds", "0.9 seconds", "1.0 seconds"],
            "TX hold uses the radio's tenth-of-a-second steps"
        )
        expectEqual(
            RadioPresentation.txLimitOptions.map(\.value),
            [0, 1, 2, 3, 4, 5, 6, 12, 18, 24, 30],
            "time-out timer offers the eleven stock v147 choices"
        )
        expectEqual(RadioPresentation.txLimitChoices(current: 7).last?.value, 7, "keep off-menu TX limit")
        expectEqual(RadioPresentation.autoPowerOffOptions.map(\.value), Array(0...7), "all timer codes")
        expectEqual(
            RadioPresentation.autoPowerOffOptions.map(\.label),
            ["Off", "15 minutes", "30 minutes", "1 hour", "2 hours", "4 hours", "8 hours", "16 hours"],
            "Auto Power Off uses the stock alarm durations"
        )
        expectEqual(RadioPresentation.radioSpeakerChoices(current: 0).map(\.label), ["Automatic", "On", "Off"], "radio speaker behavior")
        expectEqual(RadioPresentation.radioSpeakerChoices(current: 3).last?.value, 3, "preserve the radio's alternate Auto code")
        expectEqual(RadioPresentation.speakerMicAudioOptions.last?.label, "Squelch (SQ)", "speaker mic has a distinct fourth mode")
        expectEqual(RadioPresentation.voxDelayChoices(current: 0).map(\.label), ["500 ms", "1000 ms", "1500 ms", "2000 ms", "2500 ms", "3000 ms"], "VOX releases in half-second steps")
        expectEqual(RadioPresentation.voxDelayChoices(current: 7).last?.value, 7, "keep off-menu VOX delay")
        expectEqual(
            RadioPresentation.micGainOptions.map(\.label),
            ["-9 dB", "-6 dB", "-3 dB", "0 dB", "+3 dB", "+6 dB", "+9 dB", "+12 dB"],
            "microphone gain uses the radio's actual dB calibration"
        )
        expectEqual(
            RadioPresentation.speakerMicName(model: nil, isBS22: false),
            "Speaker Mic",
            "unknown accessory uses generic copy"
        )
        expectEqual(
            PFEffectType.toggleOffline.displayName,
            "Toggle Talk Around",
            "talk-around effect uses radio terminology"
        )
        expectEqual(
            PFEffectType.prevRegion.displayName,
            "Previous Group",
            "group navigation is not labeled as a region"
        )

        if failures > 0 {
            exit(1)
        }

        print("RadioPresentationTests passed")
    }
}
