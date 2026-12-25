# Live Translator for iPhone

The iPhone's mic hears the other person. The app recognizes the speech, translates it, and speaks the translation through your Meta glasses. English is recognized on the phone. Thai audio goes to Apple. See [Privacy](#privacy).

- **Languages:** Thai and English, or Spanish and English. One direction at a time; the arrows button swaps it.
- **Glasses:** any that connect as a Bluetooth headset with a mic, including Meta Ray-Ban Display and Ray-Ban Meta. The app never checks the model or name. [Captions in the lens](#captions-on-ray-ban-display) need Meta Ray-Ban Display and a one-time setup.
- **Needs:** an iPhone with iOS 26 or later. Thai speech needs an internet connection. A free Apple ID is enough for the cable install.

What has and has not been tested is listed [below](#tested-so-far).

There are two ways to install it: [TestFlight](#install-with-testflight-paid-account) with a paid Apple Developer account, or [a cable and a free Apple ID](#install-with-a-cable-free-apple-id).

## Install with TestFlight (paid account)

No cable or Developer Mode, and each build lasts 90 days. Do steps [1](#1-prepare-the-mac) and [2](#2-get-the-code) below first, signing in to Xcode with the Apple ID of the paid team.

Meta says apps with its captions toolkit cannot be published on the App Store yet. Whether TestFlight accepts one is untested; if not, use the cable.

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
git checkout phase1-display-captions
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
2. **Speech recognition.** In the app, tap the gear. Under **Speech recognition**, Thai shows **Online (Apple)** and needs no download. Tap **Download** for English, on Wi-Fi, and keep the app open until the check mark appears.
   For Thai, also check that **Enable Dictation** is on in the iPhone's **Settings > General > Keyboard**. Apple's online recognition can refuse to work without it.
3. **Offline translation.** In the same screen, tap **Download** next to **Offline Thai and English**. The app uses it when ChatGPT is unavailable.
4. **ChatGPT.** Tap **Continue with ChatGPT**, then **Continue**, and sign in. Allow the app to use your ChatGPT plan. Nothing has to be registered first. This plan usage is shared with Codex.
5. Tap **Done**, then **Start**. Allow the **microphone** and **speech recognition**. iOS says that speech data is sent to Apple; the app does that for Thai only, unless your iPhone cannot recognize another language itself.

To use the app without ChatGPT, set **Translator** to **Apple Translation (offline)** in Settings.

## Translate

1. Wear the glasses and put the iPhone near the other person, mic uncovered.
2. Check **They speak** and **You hear**. The arrows button swaps them.
3. Tap **Start**. The status card should name the iPhone's mic and your **glasses**.
   If it names the iPhone's speaker, take the glasses out and put them on again, or choose them under the audio output button in Control Center.
   For Thai it also says **Thai speech is processed by Apple**.
4. Lock the screen if you like. Start always has to be tapped with the app open.
5. After a call or Siri, the app continues by itself when iOS allows it. Otherwise tap **Resume**.

To let the other person hear your translation, swap the direction and turn on **Always play through the iPhone** in Settings. While the iPhone's own speaker talks, the app mutes the mic so it does not translate itself. Anything said during that time is missed.

## Captions on Ray-Ban Display

Shows the translation in the lens while the glasses speak it, with Meta's [Wearables Device Access Toolkit](https://wearables.developer.meta.com/docs/develop/dat/display-overview/) (a developer preview). Captions are optional. Without this setup, or when captions fail, translation and sound work as before.

**Cost:** nothing here asks for a payment, and Meta's setup pages mention no fee. The app installs with a free Apple ID as described above.

**You have to do every step below yourself.** They need your Meta account, your ID and face, your iPhone and your glasses.

### Try captions without glasses

Meta's toolkit can simulate Ray-Ban Display. This needs no Meta account, Meta AI app, Developer Mode or glasses. Only the version you run from Xcode has it; TestFlight builds leave it out.

1. Run the app from Xcode, on your iPhone or in a simulator.
2. Tap the gear and turn on **Mock glasses**, below **Captions**. Allow **Bluetooth** if the iPhone asks. **Captions on glasses** turns on too.
3. Tap **Done**. The black square on the main screen is the simulated lens. Meta's toolkit draws what this app sent it.
4. Tap **Start** and let someone speak. The simulator has no speech recognition, so it needs the launch argument `-demo` (in Xcode under **Product > Scheme > Edit Scheme > Run > Arguments**), which plays a scripted conversation.
5. Try **Fold**, **Unfold**, **Disconnect**, **Reconnect** and **Stop**. Captions close and open again as on real glasses.

**Mock glasses** is off each time the app starts. Turn it off, or tap **Disconnect from Meta AI**, before you connect real glasses. The simulated lens does not show how readable the text is in daylight, how fast Bluetooth delivers it, or when the glasses switch the display off.

### 1. Verify a Meta developer account

Since December 9, 2026, Meta lets only [verified developer accounts](https://wearables.developer.meta.com/docs/develop/verification/) use Developer Mode. Business **or** identity verification is enough. As a private person, choose identity verification; you do not need a business.

1. On a computer, open the [Wearables Developer Center](https://wearables.developer.meta.com) and sign in or register. It uses a *managed Meta account*, separate from your personal one, and guides you through creating it. The name must match your ID.
2. Accept the terms and create an organization. Any name works.
3. Open **Team > Verification > Individual Verification** and click **Verify my identity**. You need a government photo ID and a live selfie, and must be 18 or older. Meta says most decisions take a few minutes.
4. Open **Team > Members** and click **Connect** in your own row. Enter the email of the **personal Meta account you use in the Meta AI app**, then click **Get link**. Open the link while signed in to that personal account and accept. The row then says **Connected**.

You do not need to create a project, an app ID or a client token for your own use.

### 2. Prepare Meta AI and the glasses

1. Update the **Meta AI** app to version 302 or later, and the glasses to version 130 or later. The glasses' version is in Meta AI under **Devices > your glasses > gear > General > About > Version**. ([Meta's version list](https://wearables.developer.meta.com/docs/develop/dat/version-dependencies/))
2. In Meta AI, open **Settings > App Info** and tap the **App version** number five times. Turn on **Developer Mode** and tap **Enable**.
3. Put the glasses on, charged above 10%. On the same screen, tap the **install** button to put the Device Access Toolkit on the glasses. Allow the Wi-Fi prompt and keep Meta AI open until it finishes, about 10 seconds.

### 3. Install this version and connect it

1. Get the code and run the app as in [Install with a cable](#install-with-a-cable-free-apple-id). If you already have the folder:

```bash
cd rayban-translator
git fetch origin
git checkout phase1-display-captions
git pull
open ios/RayBanTranslator.xcodeproj
```

   Check that you have the right version. The first command prints `phase1-display-captions`, the second shows `raybantranslator://`. If the second prints nothing, this is another branch, which has no captions.

```bash
git branch --show-current
grep -A2 AppLinkURLScheme ios/App/Info.plist
```

   Xcode downloads Meta's toolkit the first time. Keep your `Local.xcconfig`; it needs no new lines.
2. With the glasses on and the iPhone online, open the app, tap the gear, and under **Captions** tap **Connect with Meta AI**. Allow **Bluetooth**.
3. Meta AI opens. Approve **Live Translator**. The app comes back, and **Captions on glasses** turns on.
4. Turn on **Also show what they said** if you want the original text above the translation.

Developer Mode allows **one** connected app of this kind at a time. Connecting another one disconnects this one; tap **Connect with Meta AI** again.

### What to expect

- **Start** opens captions on the glasses, first with "Captions on". **Stop** closes them.
- The lens shows the newest three short lines, with the phrase before in grey. It is redrawn at most twice a second.
- After about 25 seconds without a change, the glasses turn the display off by themselves.
- Folding the glasses or losing Bluetooth closes captions. They open again when the glasses are back.
- Going back with two fingers on the touchpad closes captions until you tap **Show** in the app. The sound continues.
- The main screen always says what captions are doing.

| The app says | Do this |
| --- | --- |
| Not connected to Meta AI | Tap **Connect with Meta AI** in Settings |
| Meta AI refused this app | Check step 1, and that Developer Mode is still on in Meta AI |
| No glasses found | Open Meta AI and check that the glasses are connected there |
| Meta's Device Access Toolkit is missing or outdated on the glasses | Repeat step 2.3 |
| Update the glasses in the Meta AI app | Repeat step 2.1 |
| These glasses have no display | Captions need Meta Ray-Ban Display |

### Retest

1. **Captions:** tap **Start** and have someone say a few Thai sentences. English captions should appear in the lens, and you should hear them as before.
2. **Stop and Start:** captions close, then open again.
3. **Reconnect:** while it runs, fold the glasses for 10 seconds, then put them on again. Captions should return without a tap.
4. **Locked screen:** lock the iPhone and let them speak for a minute.
5. **Display off:** let nobody speak for 30 seconds, then speak. Note whether the lens lights up by itself. Meta does not document this.
6. **Without captions:** turn off **Captions on glasses** and check that the sound is unchanged.
7. **Delay:** share the latency file from the chart button. `caption_shown` next to `audio_out` shows which came first.

If something fails, note the text under **Captions on glasses**.

### Values in Local.xcconfig

Leave `META_APP_ID` and `CLIENT_TOKEN` out, or set both to `0`, while you use Developer Mode. It needs no project in the Wearables Developer Center, no **Universal link** there and no associated domain. Without Developer Mode, the app must be registered as a project in the Wearables Developer Center, which also asks for an HTTPS link that this app does not have.

| Name | Value |
| --- | --- |
| `META_APP_ID`, `CLIENT_TOKEN` | From the project's **Configuration** page. Set both or neither. Never commit them |
| `DEVELOPMENT_TEAM`, `APP_BUNDLE_ID` | Must match the project if you have one |

## Export latency numbers

Tap the chart button for the median and 90th percentile of each stage, then the share button. The same files are in the **Files** app under **On My iPhone > Live Translator**, named `latency-YYYYMMDD.jsonl`.

They hold times and token counts. They hold what was said only if you turn on **Include what was said in the latency log**. On a Mac, `python3 scripts/latency_report.py FILE` prints the same table, so the numbers compare directly with Phase 0.

Each line says how speech was recognized: `stt` and `stt_mode` (`on-device` or `server`). For server recognition, `stt_rolls` counts the requests finished since you tapped Start. The report lists each recognizer separately.

`caption_shown` is when the glasses accepted the first caption of a phrase. It is missing when captions were off or too late.

End to end runs from the end of speech to the moment sound should leave the speaker. The Bluetooth part is the delay that iOS reports, not a measurement.

## Thai speech recognition

**Thai is recognized by Apple's servers.** The iPhone this was tested on offers apps no on-device Thai model, although Thai dictation on the keyboard works. An earlier version of this page said that **Download** installs one. That was wrong: it came from the simulator, which lists Thai, while that iPhone does not.

The app asks the iPhone about each language separately. A language it can recognize itself stays on the iPhone, and a missing download is never replaced by the server.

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
| Thai speech | Apple's servers, while the app runs with **They speak: Thai** and in the Thai microphone test. Apple may use it to improve its recognition |
| English speech | Stays on the iPhone |
| Another language | On the iPhone, unless Settings shows **Online (Apple)** for it |
| Text to translate | OpenAI, with your ChatGPT plan. With **Apple Translation (offline)** it stays on the iPhone |
| Captions | The glasses, over Bluetooth, through Meta's toolkit. Its usage reports are turned off in the app. Connecting goes through the Meta AI app |
| Recordings and latency logs | Stay on the iPhone until you share them |

Tell the other person before you use it.

## Compare the three mic positions

This shows which mic hears the other person best. You need a Thai speaker standing 1 m away, and their permission to record.

**Hold the iPhone itself. Do not use iPhone Mirroring:** [Apple blocks the mic](https://support.apple.com/en-us/120421) while it is on.

1. Check that the iPhone is online, because [Thai is recognized by Apple](#thai-speech-recognition). English needs its model from Settings instead.
2. Tap **Stop**, then the gear, then **Three-way microphone test**. Leave **Spoken language** on **Thai**, or choose **English** if English will be read.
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
| English to Thai, heard through Ray-Ban Display | Works on an iPhone |
| Thai through Apple's servers, with the app's recognizer code | Works on macOS with a synthetic voice, including cuts at pauses and in mid-speech |
| English recognition with the app's recognizer code | Works on macOS |
| Captions, with the glasses that Meta's toolkit simulates | Work in the simulator, including folding, disconnecting and an outdated toolkit |
| ChatGPT sign-in page | Opens from the app; a complete sign-in is not confirmed |

**Not tested yet:** captions on real glasses, **Mock glasses** on an iPhone, connecting through Meta AI, captions while sound plays or the screen is locked, a TestFlight upload with Meta's toolkit, Thai to English on an iPhone, Apple's rate limit and a real network outage (both only simulated), a locked screen, and calls and Siri. The simulator lists Thai as an on-device language, which the tested iPhone does not.

Not implemented, listed in Settings as such: gpt-realtime-translate, Soniox and Gemini Live Translate.

## For developers

```bash
cd ios
xcodebuild test -project RayBanTranslator.xcodeproj -scheme RayBanTranslator \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

- A simulator on a Mac without a mic hears only silence, so the app says the microphone is unavailable.
- Use a simulator you have; `xcrun simctl list devices` lists them. Allow the Mac's microphone prompt for the simulator, or speech playback stalls.
- Captions are in `App/Captions`. Only `MWDATCaptionDisplay.swift` and the Debug-only `SimulatedGlasses.swift` use Meta's toolkit; everything else depends on the `CaptionDisplay` protocol. The toolkit adds the URL scheme `raybantranslator`, the `bluetooth-central` background mode, a Bluetooth permission text and the `MWDAT` entry in `project.yml`. It needs no entitlements.
- `MWDATMockDevice` simulates the glasses, for **Mock glasses** and the tests. Xcode cannot link a package in Debug only, so `EXCLUDED_SOURCE_FILE_NAMES` in `project.yml` keeps it out of Release. Import it only inside `#if DEBUG`.
- After adding or removing files, run `xcodegen` (`brew install xcodegen`) and commit the project.
- The launch argument `-demo` plays a scripted conversation. `-noOnDeviceSpeech th` makes the simulator treat Thai as an iPhone does.
- Engines implement the protocols in `App/Providers/Protocols.swift`. `SpeechToSpeech` can replace all three stages. A recognizer such as Soniox implements `SpeechToText`, or `ServerSpeechService` if it also works in limited requests.
- The place for a two-mic mode is marked `PHASE 2 HOOK: dualRoute` in `App/Audio/AudioRoute.swift`.
