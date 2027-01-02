# About this fork

A fork of [Speedrun](https://github.com/hubastard/speedrun) by Hubert Gendron, from v0.4.19, kept
under the same licence (Apache License 2.0, see LICENSE and NOTICE). It is not the original project
and is not supported by its author: for the released tool, go there.

## What is changed

- `.github/workflows/fork-build.yml`: added. Builds the Linux package with every tool pinned.
- `agent/android/gradle/wrapper/gradle-wrapper.properties`: Gradle's SHA-256 added.

Changed files carry a `Fork:` comment where they differ.

- `Agent.kt`, `host/main.odin`, `host/runner.odin`: before a tap on Android, the element's place is
  asked of the app twice, 50 ms apart, and the tap waits until it holds still (a new agent call,
  STEADY). A sheet that slides sends no accessibility events, so taps landed where it had been.
- `Agent.kt`, `host/runner.odin`: a tap waits until the keyboard has been up, or gone, for half a
  second, and after a tap on a text field it gives the keyboard time to come.
- `Agent.kt`: a switch or checkbox is read from the app on every read, not from Android's node
  cache. One that changes without an accessibility event kept its old state.
- `Agent.kt`: a swipe's last MOVE no longer comes together with its lift, as in `adb shell input
  swipe`. On an Android 13 phone a page swiped one way could fling back the other.
- `host/runner.odin`: on Android a swipe ends once the screen has stayed the same for 0.4 s, after 2 s
  at most. A wheel said its new value a moment after it had stopped, and was read in between.
- `host/runner.odin`, `host/js.odin`, `host/js/prelude.js`: a pattern with a look-ahead or
  look-behind is matched by the built-in JavaScript engine. It used to be refused.
- `host/runner.odin`: on Android `scrollUntilVisible` that reached the list's end without finding the
  element waits 1.5 s for more to load, then turns round and looks again on the way back. It used to
  pull at the end until it failed.
- `host/runner.odin`: on Android `scrollUntilVisible` looks for the element until 2 s after the tap,
  key, link or launch before it, and only then drags. A chat was dragged before its messages had loaded.
- `host/runner.odin`: on Android two taps on the same spot come 0.7 s apart at least. Buttons that
  drop a quick second press lost the second one.
- `Agent.kt`, `host/runner.odin`: on Android a scroll's drags end with a finger lift, no longer with
  a CANCEL, when they left the list at an end, and a tap waits until half a second after the last
  drag. A list pulled past its end took the next tap for a touch that stops it, and it was lost.
  A list that had nothing to scroll when the screen was read is asked again: a chat filled meanwhile. The rule is
  in `Drag.kt`, tested without a phone (`./gradlew testDebugUnitTest` in `agent/android`).
- `host/runner.odin`: on Android a card drawn under an element no longer counts as covering it.
- `host/runner.odin`: on Android the first check for an element after an app start looks for it as the screen comes
  up, and no longer waits for the screen to rest first. A welcome page that never stops moving took 3 to 5 s to
  count as at rest, the element in sight since the start. The first command that touches the screen still waits.
- `host/system.odin`: on Android `launchApp` grants the app's runtime permissions in one command, side by side, and
  checks what it got. One at a time they took most of a start: 1.4 s with a dozen of them, now 0.6 s.
- `KeyboardSlide.kt`: on Android a tap waits for a keyboard that is sliding in or out. A sheet's buttons move with
  it, and the tap went where the button had been while the keyboard was up. Tested without a phone, like `Drag.kt`.

- `host/js.odin`: a script's web call that found no address or no connection, so that nothing was
  sent, is made again for up to 30 s. It used to fail the flow at once, and the flows after it.

### Real iPhones

The original drives iOS simulators only. This fork also runs flows on an iPhone over USB, from Linux
or macOS (`docs/iphone.md`). On a simulator and on Android nothing of it runs.

- `iphone/`: added. `speedrun-iphone`, a program in Go on top of go-ios (MIT): finds the phone, opens
  its developer tunnel without root, installs and starts the agent, carries its port, and launches,
  stops and reinstalls apps. `clearState` sends the next copy of the app while a flow runs.
- `host/iphone.odin`, `host/iphone_test.odin`: added. The computer's side: choosing a phone, starting
  the bridge, `launchApp`, `clearState`, `openLink`, permission prompts, alerts left from before a flow,
  and what a phone cannot do.
- `host/device.odin`, `host/runner.odin`, `host/system.odin`, `host/cli.odin`, `host/main.odin`: a
  branch to it where `simctl` was used. Taps, swipes and `scrollUntilVisible` are as careful there as
  on Android (above), and a scroll turns round at the list's end. An element larger than half the
  screen is brought in by a drag of just its length, when its list can show it whole. No drag begins on a
  control that keeps it for itself (a segmented control, a slider, a wheel). Centring an element
  ends once the list does not move any more. Taps on UIKit's controls are held 100 ms.
- `host/cli.odin`: `--iphone-helper`, `--app-file`, `--restart-phone`, and `--env-file` for values that
  belong on no command line.
- `host/iphone.odin`, `Screen.swift`, `iphone/phone.go`: a phone on which iOS lets no tool read an app's
  screen is noticed, and the phone restarted if that was allowed, else the flows left are not run.
- `agent/ios/SpeedrunAgentUITests/Iphone.swift`: added. After typing, the settle waits until the
  phone's keyboard, which iOS hides for keys from outside, is back; whether an element holds still;
  links; frames of views another process draws. After a swipe the settle does not ask XCTest whether
  the app is at rest, it watches the screen: for a flung wheel that answer took 16 to 20 s. Small changes in `Agent`, `Input`, `Ops`, `Screen`
  and `Settle.swift` use them.
- `dev/regressions/iphone.py`: added. Plays a phone whose iOS cannot verify the app, and its alerts.
- `agent/ios/build-iphone.sh`, `agent/ios/source-id.sh`: added. Builds the agent for a phone, signed for
  the user's own team. A helper built from another version of the agent is refused.
- `build.sh`, `package.sh`, `.github/workflows/fork-build.yml`, `NOTICE`: the bridge and its licences.

## Known limit

- A list its app draws upside down (React Native's `inverted`) says its ends the other way round, so
  `scrollUntilVisible` does not turn round at them.
