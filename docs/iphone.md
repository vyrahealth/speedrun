# Real iPhones

Fork only: the original Speedrun runs on iOS simulators. This fork also runs the same flow files on
an iPhone connected by USB, from Linux or macOS. A Mac is needed once, to sign the helper.

## What you need

- An iPhone with iOS 17.4 or later, on USB, unlocked and without a passcode. In Settings: Developer
  Mode on (Privacy & Security), and Enable UI Automation on (Developer). Tap Trust when it asks.
- On the computer: `speedrun` and `speedrun-iphone` in the same folder, and `usbmuxd` on Linux.
- The phone's developer disk image mounted. Opening the phone once in Xcode does it, and so does
  `ios image auto` from [go-ios](https://github.com/danielpaulus/go-ios). A restart unmounts it.
- An Apple developer team, and the iPhone registered in it.
- Your app's `.ipa`, signed for development or ad hoc for that iPhone.

## Sign the helper, once, on a Mac

```
SPEEDRUN_IPHONE_TEAM=ABCDE12345 SPEEDRUN_IPHONE_BUNDLE_ID=com.example.speedrun agent/ios/build-iphone.sh
```

It makes `dist/speedrun-iphone-helper.zip` and prints until when it works: until its provisioning
profile runs out, a year at most. Run it again then, for a new iPhone, and for each version of
speedrun that changed the agent: a helper from another version is refused at the start. It uses only profiles already on the Mac. To let Xcode ask Apple for an app id and a
profile, add `SPEEDRUN_IPHONE_XCODE_ARGS=-allowProvisioningUpdates`.

## Run

```
speedrun test --platform ios --device <iPhone id> \
  --iphone-helper speedrun-iphone-helper.zip --app-file MyApp.ipa flows/
```

`speedrun-iphone list` prints the ids. `SPEEDRUN_IPHONE_HELPER` and `SPEEDRUN_APP_FILE` do the same as
the two options. The helper is installed when the phone does not have this one, and stays there:
`speedrun-iphone remove --udid <id> --helper speedrun-iphone-helper.zip` takes it off.

## What differs from a simulator

| | On a real iPhone |
|---|---|
| `clearState` | The app is removed and installed again from `--app-file`, about 7 s |
| `clearKeychain` | Not possible, and an app's keychain entries outlive its removal. The step is marked as not done, and the run says so at its end |
| Permissions | Cannot be set from outside. Each prompt is answered when iOS shows it, as `permissions:` say. One they do not name is answered like the ones they do, when those agree. English only, and only iOS's own: an alert of the app's is left to the flow. One the app already has an answer for stays as it is until `clearState` |
| `openLink` | Opened by the app registered for it |
| `setLocation`, `travel` | Sent to iOS, and end with the run. They need Location Services on |
| `setAirplaneMode`, `toggleAirplaneMode` | Not possible. Marked as not done |
| `addMedia`, `startRecording` | Not possible. The step fails |
| Animations | At their normal speed. `--animations fast` runs UIKit's 10x faster, as on simulators |
| Taps on iOS's own controls | Held 100 ms, not 20: a switch on a phone now and then ignores a shorter touch |
| Typing | iOS hides its keyboard while keys come from outside and brings it back 1.5 to 2 s later. The next step waits for it |

## Alerts from before a flow

An alert of iOS's that is over the screen when a flow begins takes every touch, in that flow and the ones
after it. Speedrun closes it with Cancel, Not Now, Close, Later, Dismiss, Remind Me Later or Ignore, and
says so at the run's end. It never touches one about trust, a password, an account, paying, installing or
deleting. An alert that comes up during a flow is that flow's, and fails it if the flow does not expect it.

## A screen no tool can read

iOS can switch off the reading of an app's screen once the app was installed again, for every test tool.
The app is in order, and each flow fails on its first step. Only a restart of the phone has been seen to
help. Speedrun looks again for about half a minute. Then every flow left fails at once with an error that
starts with "Not run:".

Speedrun never restarts your iPhone on its own. Only with `--restart-phone` does it, in this one case: it
takes about a minute, happens twice in a run at most, and the run goes on with the next flow. The phone
must come back without a passcode.

## "Unable to Verify App"

iOS asks Apple about a freshly installed test build at its first start, so after every `clearState`.
When the phone cannot reach Apple, iOS refuses the start and leaves this alert over every app. Speedrun
closes it with its only button, Cancel, which trusts nothing, and starts the app again for up to 2
minutes. The step then carries a warning, and the run counts such starts at its end. An app iOS refuses
to the end fails with an error that starts with "Not run:". It is the phone's connection, not your app.
