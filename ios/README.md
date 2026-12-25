# Live Translator for iPhone

The iPhone's mic hears the other person. The app recognizes the speech, translates it, and speaks the translation through your Meta glasses. Speech is recognized on the iPhone where it can do the language. For the others, such as Thai, the audio goes to Apple. See [Privacy](#privacy).

- **Languages:** English, French, German, Indonesian, Italian, Japanese, Korean, Mandarin Chinese (Simplified), Portuguese (Brazil), Spanish, Thai and Vietnamese. Choose any two. One direction at a time; the arrows button swaps it.
- **Glasses:** any that connect as a Bluetooth headset with a mic, including Meta Ray-Ban Display and Ray-Ban Meta. The app never checks the model or name.
- **Needs:** an iPhone with iOS 26 or later. Languages marked **Online (Apple)** in Settings, such as Thai, need an internet connection. A free Apple ID is enough for the cable install.

What has and has not been tested is listed [below](#tested-so-far).

There are two ways to install it: [TestFlight](#install-with-testflight-paid-account) with a paid Apple Developer account, or [a cable and a free Apple ID](#install-with-a-cable-free-apple-id).

## Install with TestFlight (paid account)

No cable or Developer Mode, and each build lasts 90 days. Do steps [1](#1-prepare-the-mac) and [2](#2-get-the-code) below first, signing in to Xcode with the Apple ID of the paid team.

1. **Set the team.** In `ios/Config/Local.xcconfig`, set `APP_BUNDLE_ID` to the bundle ID you want. Remove the `//` before `DEVELOPMENT_TEAM` and enter your 10-character Team ID from **Membership details** at [developer.apple.com/account](https://developer.apple.com/account).
2. **Create the app record.** In [App Store Connect](https://appstoreconnect.apple.com), open **My Apps**, click **+**, then **New App**. Choose **iOS**, a name nobody else uses, your language, the bundle ID, and any SKU.
   If the bundle ID is not in the list, register it first under [Identifiers](https://developer.apple.com/account/resources/identifiers/list) (**+ > App IDs > App**, explicit, no capabilities).
3. **Upload.** From the repository folder, run:

```bash
scripts/testflight.sh
```

   Or in Xcode, choose **Any iOS Device** and **Product > Archive**, then **Distribute App > TestFlight Internal Only**. Raise the build number yourself for each upload.
4. **Wait** about 5 to 30 minutes while Apple processes the build.
5. **Add yourself.** In App Store Connect, open the app's **TestFlight** tab, click **+** next to **Internal Testing**, create a group with automatic distribution, and add yourself.
6. **Install.** On the iPhone, install **TestFlight** from the App Store, sign in with the invited Apple ID, accept the invitation, and tap **Install**. Continue with [First run](#first-run).

To update, run the script again. TestFlight then offers the new build.

If the archive fails because your team **has no devices**, add your iPhone once under [Devices](https://developer.apple.com/account/resources/devices/list). To find its UDID, connect it to the Mac, select it in Finder, and click the text under its name.

To upload without an account in Xcode, set `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH` for an App Store Connect API key with the **Admin** role. Keep the `.p8` file out of the repository.

## Install with a cable (free Apple ID)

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
2. **Speech recognition.** In the app, tap the gear. Under **Speech recognition**, Thai shows **Online (Apple)** and needs no download. Tap **Download** for the other languages you want to hear, on Wi-Fi, and keep the app open until the check mark appears.
   For a language marked **Online (Apple)**, also check that **Enable Dictation** is on in the iPhone's **Settings > General > Keyboard**. Apple's online recognition can refuse to work without it.
3. **Offline translation.** In the same screen, tap **Download** next to **Offline** and your two languages. In Apple's sheet, tap **Download** again and wait until both languages are done. The app needs this for **Apple Translation (offline)**, and when ChatGPT is unavailable. Repeat it for each pair you use.
   You can also download them in the iPhone's **Settings > Apps > Translate > Languages**. Closing Apple's sheet early does not install anything by itself: the app then says **Not ready yet**, and checks again each time you come back to it.
4. **ChatGPT.** Tap **Continue with ChatGPT**, then **Continue**, and sign in. Allow the app to use your ChatGPT plan. Nothing has to be registered first. This plan usage is shared with Codex.
5. Tap **Done**, then **Start**. Allow the **microphone** and **speech recognition**. iOS says that speech data is sent to Apple; the app does that only for languages marked **Online (Apple)**.

To use the app without ChatGPT, set **Translator** to **Apple Translation (offline)** in Settings.

## Translate

1. Wear the glasses and put the iPhone near the other person, mic uncovered.
2. Tap **They speak** and **You hear** to choose the languages. The arrows button swaps them, and so does choosing the other side's language. ChatGPT translates directly between the two, not through English.
3. Tap **Start**. The status card should name the iPhone's mic and your **glasses**.
   If it names the iPhone's speaker, take the glasses out and put them on again, or choose them under the audio output button in Control Center.
   For a language marked **Online (Apple)** it also says so, as in **Thai speech is processed by Apple**.
4. Lock the screen if you like. Start always has to be tapped with the app open.
5. After a call or Siri, the app continues by itself when iOS allows it. Otherwise tap **Resume**.

To let the other person hear your translation, swap the direction and turn on **Always play through the iPhone** in Settings. While the iPhone's own speaker talks, the app mutes the mic so it does not translate itself. Anything said during that time is missed.

## Check every language

**Settings > Language check** (the gear, then under **Testing**) shows for each language whether its offline translation and its speech model are on the iPhone, with a **Download** button for what is missing. **Run** or **Run All** then plays a recorded sentence through the real engines:

| Step | Passes when |
| --- | --- |
| Clip | The recording could be read |
| Recognition | The text is at least 60% like the sentence, ignoring punctuation, accents and spaces |
| To English, From English | An answer came back. Read it to judge the quality. Always with Apple Translation, and with ChatGPT too while you are signed in |
| Voice | The voice finished speaking. It is audible; the time is how long it spoke |

Each step shows its time and, if it failed, the exact error and code. The share button exports everything as `language-check.json`, also in **Files > On My iPhone > Live Translator > LanguageCheck**. For a language marked **Online (Apple)**, the recording goes to Apple.

The recordings are not in the repository, because Apple's licence does not allow publishing its voices. Run `scripts/make_language_clips.sh` once on your Mac before you build, to include them (about 260 KB). Without them the iPhone makes the same clips with its own voices.

## Export latency numbers

Tap the chart button for the median and 90th percentile of each stage, then the share button. The same files are in the **Files** app under **On My iPhone > Live Translator**, named `latency-YYYYMMDD.jsonl`.

They hold times and token counts. They hold what was said only if you turn on **Include what was said in the latency log**. On a Mac, `python3 scripts/latency_report.py FILE` prints the same table, so the numbers compare directly with Phase 0.

Each line says how speech was recognized: `stt` and `stt_mode` (`on-device` or `server`). For server recognition, `stt_rolls` counts the requests finished since you tapped Start. The report lists each recognizer separately.

End to end runs from the end of speech to the moment sound should leave the speaker. The Bluetooth part is the delay that iOS reports, not a measurement.

## Speech recognition by Apple's servers

**Thai is recognized by Apple's servers.** The iPhone this was tested on offers apps no on-device Thai model, although Thai dictation on the keyboard works. An earlier version of this page said that **Download** installs one. That was wrong: it came from the simulator, which lists Thai, while that iPhone does not.

The app asks the iPhone about each language separately. A language it can recognize itself stays on the iPhone, and a missing download is never replaced by the server.

On a Mac, Apple also offers no on-device model for Indonesian and Vietnamese, so expect **Online (Apple)** for them. Settings shows what your iPhone says for each language.

Apple limits this service, and the app works around the limits:

| Limit | What the app does |
| --- | --- |
| About one minute per request | Starts a new request at each pause, or after 50 seconds without one. Cuts in mid-speech overlap, and the repeated words are removed |
| One request at a time | The next request waits for the final text of the last one, then catches up |
| [1000 requests per hour](https://developer.apple.com/library/archive/qa/qa1951/_index.html) for each iPhone | Makes requests longer when it nears the limit. If Apple refuses, it says so and tries again after 15 seconds, then less often |
| Needs internet | Says **No internet connection** and continues by itself. Up to the last 10 seconds of missed speech are then recognized. A phrase that had already ended waits up to 5 minutes; after that the app says some speech was lost |

If it says that Apple's recognition needs Dictation, turn on **Enable Dictation** in **Settings > General > Keyboard**.

## Privacy

| Data | Where it goes |
| --- | --- |
| Speech in a language marked **Online (Apple)** in Settings, such as Thai | Apple's servers, while the app runs with that language under **They speak**, and in its microphone test. Apple may use it to improve its recognition |
| Speech in any other language | Stays on the iPhone |
| Text to translate | OpenAI, with your ChatGPT plan. With **Apple Translation (offline)** it stays on the iPhone |
| Recordings and latency logs | Stay on the iPhone until you share them |

Tell the other person before you use it.

## Compare the three mic positions

This shows which mic hears the other person best. You need someone who speaks the language standing 1 m away, and their permission to record.

**Hold the iPhone itself. Do not use iPhone Mirroring:** [Apple blocks the mic](https://support.apple.com/en-us/120421) while it is on.

1. Check that the iPhone is online, because [Thai is recognized by Apple](#speech-recognition-by-apples-servers). Languages recognized on the iPhone need their model from Settings instead.
2. Tap **Stop**, then the gear, then **Three-way microphone test**. Under **Spoken language**, choose the language that will be read.
3. **Glasses mic:** wear the glasses and stay silent. Tap **Record**. After the 3-second countdown your partner reads the text on screen; recording lasts 10 seconds.
4. **iPhone on a table:** put the iPhone face up, 1 m from your partner. Tap **Record**; your partner reads the same text.
5. **iPhone in a pocket:** tap **Record**, wait for the countdown, pocket the iPhone, and have the text read again.
6. Compare the transcripts with the text. Word count and confidence are hints only; a wrong transcript can have many words.
7. Tap the share button to export the recordings and the comparison.

While recording, each position shows its mic, sample rate and a level meter. The iPhone should read `MicrophoneBuiltIn` at 44100 or 48000 Hz, the glasses `BluetoothHFP` at 8000 or 16000 Hz. The countdown starts only when the mic delivers audio.

Each result keeps the mic and the recognizer apart:

| Result | Meaning |
| --- | --- |
| Mic OK (-18 dBFS), 20 words, recognizer Thai, online (Apple) | Both work |
| Mic OK (-18 dBFS), 0 words, recognizer Thai, online (Apple) | The mic works, but nothing sounded like Thai. Check the spoken language |
| Mic OK (-18 dBFS), 0 words, recognizer Thai failed | The mic works, but Apple did not answer. The line below says why, such as no internet connection |
| Mic OK (-18 dBFS), 0 words, recognizer English not installed | The mic works. Download the model in Settings |
| Mic nearly silent (-70 dBFS) | The mic picks up almost nothing |
| Microphone unavailable | No take was saved. The message says why |

**If the glasses fail or stay nearly silent,** read the text yourself while wearing them. Their mic is built to [pick up the wearer and suppress other people](https://wearables.developer.meta.com/docs/develop/dat/microphones-and-speakers/), so a silent wearer and a quiet result can be normal. If your own voice is missing too, check that the glasses are connected in **Settings > Bluetooth** and work in a phone call.

The saved recordings stay on the iPhone, in **Files > On My iPhone > Live Translator > MicTest**, and are left out of backups. Delete them there. Do not commit them.

## ChatGPT sign-in

There is nothing to set up. The app uses OpenAI's [open-source flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in). At your first sign-in OpenAI issues a client ID for this installation, which the app keeps in the Keychain with the tokens. The sign-in page returns to a local address inside the app. OpenAI documents this for open-source apps but does not mention phones, so it could change.

**If this flow fails on your iPhone,** set **Translator** to **Apple Translation (offline)**, which works meanwhile. The fallback for ChatGPT is OpenAI's registered-client [native mobile flow](https://developers.openai.com/siwc/native-mobile). It needs a client ID issued by OpenAI and a paid Apple developer account for Associated Domains. This app does not include it, but it can be added back later.

## When you need a paid Apple account

| For | Why |
| --- | --- |
| Running longer than 7 days without reinstalling | Free profiles expire after 7 days; paid ones last a year |
| [TestFlight](#install-with-testflight-paid-account) or the App Store | Paid only |
| OpenAI's registered-client sign-in, if it is added later | Associated Domains is not available to Personal Teams |
| Possibly, translating with the screen locked on iOS 27 | See below |

iOS 27 requires the entitlement `com.apple.developer.background-tasks.continued-processing.inference` for an app that runs its own model on the Neural Engine in the background. Apple does not say whether this covers its Speech framework. **Test it early:** start, lock the screen, and let someone speak for a minute. If translation stops, keep the app open and tell the developer.

## Tested so far

| Tested | Result |
| --- | --- |
| Unit tests, iOS 26.5 and 27.2 simulators | Pass |
| Interface, Apple voice, latency log, mic recording | Work in the simulator |
| A voice for each of the 12 languages | Found in the simulator |
| English to Thai, heard through Ray-Ban Display | Works on an iPhone |
| Thai through Apple's servers, with the app's recognizer code | Works on macOS with a synthetic voice, including cuts at pauses and in mid-speech |
| English recognition with the app's recognizer code | Works on macOS |
| The Language check's own code with Apple's real engines, all 12 languages | On macOS, translation to and from English works for all 11. On-device recognition works for English, French, German, Italian, Japanese, Korean, Mandarin Chinese and Spanish. Indonesian, Thai and Vietnamese recognition was not part of this |
| Portuguese recognition of the same kind of clip | Fails on macOS: Apple's recognizer returns only the first words, also without the app's code |
| ChatGPT sign-in page | Opens from the app; a complete sign-in is not confirmed |

**Not tested yet:** the Language check on an iPhone, Thai to English on an iPhone, Apple's rate limit and a real network outage (both only simulated), a locked screen, and calls and Siri. The simulator lists Thai as an on-device language, which the tested iPhone does not.

Not implemented, listed in Settings as such: gpt-realtime-translate, Soniox and Gemini Live Translate.

## For developers

```bash
cd ios
xcodebuild test -project RayBanTranslator.xcodeproj -scheme RayBanTranslator \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

- A simulator on a Mac without a mic hears only silence, so the app says the microphone is unavailable.
- `LanguageDeviceTests` runs the Language check on a connected iPhone, silently and with Apple Translation only. The simulator skips it, because Apple Translation does not run there. Before the first run, set `DEVELOPMENT_TEAM` in `Config/Local.xcconfig`, download the languages in the app, allow speech recognition, and keep the iPhone unlocked:

```bash
xcodebuild test -project RayBanTranslator.xcodeproj -scheme RayBanTranslator \
  -destination 'platform=iOS,name=YOUR IPHONE' -allowProvisioningUpdates \
  -only-testing:RayBanTranslatorTests/LanguageDeviceTests
```

  Add `/testChinese` to the last line for one language. `xcrun devicectl list devices` shows the iPhone's name. In Xcode, select the iPhone, press **Command-6**, and click the play button next to **LanguageDeviceTests**. Each result has the texts, times and errors attached.
- Use a simulator you have; `xcrun simctl list devices` lists them. Allow the Mac's microphone prompt for the simulator, or speech playback stalls.
- After adding or removing files, run `xcodegen` (`brew install xcodegen`) and commit the project.
- The launch argument `-demo` plays a scripted conversation. `-noOnDeviceSpeech th` makes the simulator treat Thai as an iPhone does. `-offlineNeedsDownload YES` makes it offer the translation downloads, which it cannot complete.
- Engines implement the protocols in `App/Providers/Protocols.swift`. `SpeechToSpeech` can replace all three stages. A recognizer such as Soniox implements `SpeechToText`, or `ServerSpeechService` if it also works in limited requests.
- The place for a two-mic mode is marked `PHASE 2 HOOK: dualRoute` in `App/Audio/AudioRoute.swift`.
