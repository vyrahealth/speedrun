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
profile runs out, a year at most. Run it again then, for a new iPhone, and for a new version of the
helper. It uses only profiles already on the Mac. To let Xcode ask Apple for an app id and a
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
| `setLocation`, `travel` | Work, and end with the run |
| `setAirplaneMode`, `toggleAirplaneMode` | Not possible. Marked as not done |
| `addMedia`, `startRecording` | Not possible. The step fails |
| Animations | At their normal speed. `--animations fast` runs UIKit's 10x faster, as on simulators |
| Typing | iOS hides its keyboard while keys come from outside and brings it back 1.5 to 2 s later. The next step waits for it |

An alert that iOS leaves over the app when a test build opens while the phone is offline ("Unable to
Verify App") is closed with its only button, Cancel.
