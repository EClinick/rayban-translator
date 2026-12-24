# Live Translator for iPhone

The iPhone's mic hears the other person. The app recognizes the speech on the phone, translates it, and speaks the translation through your Ray-Ban Meta glasses. Only the text to translate leaves the phone.

- **Languages:** Thai and English, or Spanish and English. One direction at a time; the arrows button swaps it.
- **Needs:** an iPhone with iOS 26 or later. A free Apple ID is enough.

What has and has not been tested is listed [below](#tested-so-far).

## Install it

### 1. Prepare the Mac

1. Update macOS to 26.6 or later, which Xcode 27.2 needs.
2. Install **Xcode 27.2** or later from the App Store. Xcode 26.6 also works if your iPhone runs iOS 26; an iPhone on iOS 27 needs Xcode 27.
3. Open Xcode once, accept the license, and leave **iOS** selected when it offers platforms.
4. In Xcode, choose **Xcode > Settings > Apple Accounts**, click **+**, and sign in with your Apple ID.

### 2. Get the code

In Terminal:

```bash
git clone https://github.com/EClinick/rayban-translator.git
cd rayban-translator
git checkout phase1-ios
cp ios/Config/Local.example.xcconfig ios/Config/Local.xcconfig
open -e ios/Config/Local.xcconfig
```

In the file that opens, change `com.yourname.raybantranslator` to something nobody else uses, such as `com.` + your name + `.raybantranslator`. Save and close it. Then:

```bash
open ios/RayBanTranslator.xcodeproj
```

### 3. Choose your team

1. In Xcode's left sidebar, click the blue **RayBanTranslator** icon at the top.
2. Under **Targets**, select **RayBanTranslator**, then the **Signing & Capabilities** tab.
3. Keep **Automatically manage signing** on. For **Team**, choose **Your Name (Personal Team)**.
4. Check that **Bundle Identifier** shows the value from step 2. If Xcode says it is not available, choose another one in `Local.xcconfig`.

### 4. Prepare the iPhone

1. Connect the iPhone to the Mac with a cable, unlock it, and tap **Trust**.
2. Select the iPhone in the device menu at the top of the Xcode window.
3. On the iPhone, open **Settings > Privacy & Security > Developer Mode**, turn it on, and restart when asked. After the restart, unlock it and confirm. The setting appears only after the iPhone has been connected to Xcode.

### 5. Build and run

1. In Xcode, press **Command-R**. If macOS asks for your password so that `codesign` can use a key, enter your Mac login password and click **Always Allow**.
2. The first time, the iPhone refuses to open the app. On the iPhone, open **Settings > General > VPN & Device Management**, tap your Apple ID under **Developer App**, and tap **Trust**. This needs an internet connection.
3. Press **Command-R** again, or open **Live Translator** on the iPhone. The cable is no longer needed.

**With a free Apple ID the app stops opening after 7 days.** Connect the iPhone and press Command-R again. Your settings, sign-in and logs stay, as long as you do not delete the app.

## First run

1. **Glasses.** Pair them in the Meta AI app as usual. Put them on, and check that they show as connected in the iPhone's **Settings > Bluetooth**.
2. **Speech models.** In the app, tap the gear. Under **Speech recognition**, tap **Download** for Thai and English. Use Wi-Fi.
3. **Offline translation.** In the same screen, tap **Download** next to **Offline Thai and English**. The app uses it when ChatGPT is unavailable.
4. **ChatGPT.** Tap **Continue with ChatGPT**, then **Continue**, and sign in. Allow the app to use your ChatGPT plan. Nothing has to be registered first. This plan usage is shared with Codex.
5. Tap **Done**, then **Start**. Allow the **microphone** and **speech recognition**.

To use the app without ChatGPT, set **Translator** to **Apple Translation (offline)** in Settings.

## Translate

1. Wear the glasses and put the iPhone near the other person, mic uncovered.
2. Check **They speak** and **You hear**. The arrows button swaps them.
3. Tap **Start**. The status card should name the iPhone's mic and your **glasses**.
   If it names the iPhone's speaker, take the glasses out and put them on again, or choose them under the audio output button in Control Center.
4. Lock the screen if you like. Start always has to be tapped with the app open.
5. After a call or Siri, the app continues by itself when iOS allows it. Otherwise tap **Resume**.

To let the other person hear your translation, swap the direction and turn on **Always play through the iPhone** in Settings. While the iPhone's own speaker talks, the app mutes the mic so it does not translate itself. Anything said during that time is missed.

## Export latency numbers

Tap the chart button for the median and 90th percentile of each stage, then the share button. The same files are in the **Files** app under **On My iPhone > Live Translator**, named `latency-YYYYMMDD.jsonl`.

They hold times and token counts. They hold what was said only if you turn on **Include what was said in the latency log**. On a Mac, `python3 scripts/latency_report.py FILE` prints the same table, so the numbers compare directly with Phase 0.

End to end runs from the end of speech to the moment sound should leave the speaker. The Bluetooth part is the delay that iOS reports, not a measurement.

## Compare the three mic positions

This shows which mic hears the other person best. You need a Thai speaker standing 1 m away, and their permission to record.

1. Tap **Stop**, then the gear, then **Three-way microphone test**.
2. **Glasses mic:** wear the glasses and stay silent. Tap **Record**. After the 3-second countdown your partner reads the Thai text on screen; recording lasts 10 seconds.
3. **iPhone on a table:** put the iPhone face up, 1 m from your partner. Tap **Record**; your partner reads the same text.
4. **iPhone in a pocket:** tap **Record**, pocket the iPhone during the countdown, and have the text read again.
5. Compare the transcripts with the text. Word count and confidence are hints only; a wrong transcript can have many words.
6. Tap the share button to export the recordings and the comparison.

Recordings stay on the iPhone, in **Files > On My iPhone > Live Translator > MicTest**, and are left out of backups. Delete them there. Do not commit them.

## ChatGPT sign-in options

**Default, nothing to set up.** The app uses OpenAI's [open-source flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in). At your first sign-in OpenAI issues a client ID for this installation, which the app keeps in the Keychain with the tokens. The sign-in page returns to a local address inside the app. OpenAI documents this for open-source apps but does not mention phones, so it could change.

**Registered client, optional.** OpenAI's [native mobile flow](https://developers.openai.com/siwc/native-mobile) needs a client ID that OpenAI issues, and a paid Apple account:

1. Ask for access with the [interest form](https://openai.com/form/sign-in-with-chatgpt-interest/). Once accepted, create a client at [platform.openai.com/oauth-apps](https://platform.openai.com/oauth-apps).
2. Register a callback such as `https://yourdomain.com/chatgpt/callback`, on a domain you control.
3. Serve `https://yourdomain.com/.well-known/apple-app-site-association` with a `webcredentials` entry for `TEAMID.your.bundle.id`.
4. In Xcode, add the **Associated Domains** capability with `webcredentials:yourdomain.com`.
5. Set these in `Local.xcconfig`:

```
CHATGPT_CLIENT_ID = the client ID
CHATGPT_REDIRECT_HOST = yourdomain.com
CHATGPT_REDIRECT_PATH = /chatgpt/callback
```

Ask OpenAI whether that client may use ChatGPT plan usage (`chatgpt.tokens.use.direct`). Their documentation does not say, and translation needs it.

## When you need a paid Apple account

| For | Why |
| --- | --- |
| Running longer than 7 days without reinstalling | Free profiles expire after 7 days; paid ones last a year |
| TestFlight or the App Store | Paid only |
| The registered ChatGPT client | Associated Domains is not available to Personal Teams |
| Possibly, translating with the screen locked on iOS 27 | See below |

iOS 27 requires the entitlement `com.apple.developer.background-tasks.continued-processing.inference` for an app that runs its own model on the Neural Engine in the background. Apple does not say whether this covers its Speech framework. **Test it early:** start, lock the screen, and let someone speak for a minute. If translation stops, keep the app open and tell the developer.

## Tested so far

| Tested | Result |
| --- | --- |
| Unit tests, iOS 26.5 and 27.2 simulators | Pass |
| Interface, Apple voice, latency log, mic recording, Thai model download | Work in the simulator |
| English recognition with the app's recognizer code | Works on macOS |
| ChatGPT sign-in page | Opens from the app; nobody has signed in |

**Not tested, because it needs your iPhone, glasses or account:** Thai recognition, Bluetooth routing, a locked screen, calls and Siri, Apple Translation, and a real ChatGPT translation. The simulator lists Thai and downloads it but cannot run recognition.

Not implemented, listed in Settings as such: gpt-realtime-translate, Soniox and Gemini Live Translate.

## For developers

```bash
cd ios
xcodebuild test -project RayBanTranslator.xcodeproj -scheme RayBanTranslator \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

- Use a simulator you have; `xcrun simctl list devices` lists them. Allow the Mac's microphone prompt for the simulator, or speech playback stalls.
- After adding or removing files, run `xcodegen` (`brew install xcodegen`) and commit the project.
- The launch argument `-demo` plays a scripted conversation.
- Engines implement the protocols in `App/Providers/Protocols.swift`. `SpeechToSpeech` can replace all three stages.
- The place for a two-mic mode is marked `PHASE 2 HOOK: dualRoute` in `App/Audio/AudioRoute.swift`.
