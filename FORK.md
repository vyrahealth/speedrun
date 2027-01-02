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
- `Sways.kt`: on Android a small thing that sways by a pixel or two no longer keeps a screen from counting as at
  rest. Taps on a page with one waited up to 10 s. An element counts as still while it moves inside the range it has
  already covered, 1.5 dp at most, and a list that creeps on does not. Tested without a phone, like `Drag.kt`.

## Known limit

- A list its app draws upside down (React Native's `inverted`) says its ends the other way round, so
  `scrollUntilVisible` does not turn round at them.
