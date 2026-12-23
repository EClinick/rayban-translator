# Phase 0 report: phone-free translator for Ray-Ban Meta Gen 2

Written December 23, 2026. Nothing here has been tested on the real glasses, a real ChatGPT account or a real Mac yet. Latency and accuracy figures marked **VM** come from a virtual Apple M5 Pro (6 cores, 10 GB) without a usable Neural Engine or Bluetooth.

## Verdict

| Question | Answer |
|---|---|
| Can the glasses be a plain Bluetooth headset for a Mac? | **Likely yes.** Meta documents it and others do it with Gen 2. Confirm with the scripts below. |
| Can the glasses' mic hear the other person? | **Probably poorly.** In headset mode it is tuned to the wearer. This is the biggest product risk. |
| Is there a protocol-level fallback? | Conceivable, but risky and hard. Not worth building on. |
| Can translation run on a ChatGPT plan without an API key? | **Yes for text, on paper.** OpenAI documents a flow for open-source, locally run apps. This repo is private and has no licence, so settle that first. |
| Will it reach about 1 s end to end? | **Probably not yet.** Local stages take about 0.35 s. OpenAI's fastest model has a published first-token time of about 1.1 s, so expect roughly 1.6 to 1.8 s in the glasses. |

**Recommended design:** Typhoon ASR Edge (Thai) or Nemotron Streaming (English) on the Mac, GPT-6 Luna through Sign in with ChatGPT, and Apple's built-in voices. Use the glasses' mic for the wearer and the Mac's mic, or a clip-on, for the partner.

## (a) Glasses as a Bluetooth headset

### What the evidence says

- Meta gives [laptop pairing steps](https://www.meta.com/help/ai-glasses/1583046390009022/) and allows [up to five extra devices](https://www.meta.com/help/ai-glasses/4729805403975897/).
- [metaglasshack](https://github.com/gabrielxreis/metaglasshack) uses Gen 2 glasses with macOS 27, where they appear as `RB Meta ...`. [glasscode](https://github.com/charlie-robison/glasscode) is another Mac project.
- Against: one Apple forum user could not select them as headphones. I only have that [second-hand](https://getmightymouse.com/blog/ray-ban-meta-bluetooth-laptop/). The fixes given were to forget the glasses on the phone and pair again.
- First-time setup still needs the [Meta AI app](https://www.meta.com/help/ai-glasses/268269592726432/) once. Daily use as a headset does not.

### The mic problem

Meta's [developer docs](https://wearables.developer.meta.com/docs/develop/dat/microphones-and-speakers/) say the headset mic is mono at 8 or 16 kHz, beamformed to the wearer, and suppresses other speakers. Meta staff [confirm](https://github.com/meta/meta-wearables-dat-ios/discussions/104) that people facing the wearer come through much quieter.

It also cannot be used together with high-quality playback. When the mic opens, macOS moves the headset to a [lower-quality call mode](https://support.apple.com/en-us/102217). If the partner's speech comes from the Mac's mic and the glasses' mic stays closed, playback stays in high quality.

### Pair the glasses with the Mac

1. Finish normal setup in the Meta AI app if you have not already. Then turn **off** Bluetooth on the phone so it cannot take the connection back.
2. Put the glasses on and fold both arms closed.
3. Hold the capture button for about 5 seconds. Release it when the LED pulses quickly. Meta's pages disagree on whether it is white or blue.
4. On the Mac, open System Settings > Bluetooth and connect the `RB Meta` or `Ray-Ban Meta` device.
5. Open the arms, put the glasses on, and run `scripts/probe_devices.sh`.

If they do not appear, hold the button for about 12 seconds, or put them in the case and hold the case's back button for 5 to 8 seconds. Those two are from metaglasshack, not Meta. If they appear but will not connect, forget them on both devices and pair again.

### Still unknown until the Mac run

- Call-mode sample rate and codec, and how long the mode switch takes.
- Bluetooth delay. None is published for the glasses. AirPods measure about 126 to 178 ms.
- Partner loudness through the glasses' mic.
- What a tap does while a Mac app is using the mic. Do not depend on it for start and stop.

## (b) Protocol-level fallback

[Visor](https://visor.macedonga.com/) documents the glasses' private protocol: an encrypted link over Bluetooth or Wi-Fi using a key tied to the owner's Meta account.

- **What it could offer:** a live stream with 48 kHz stereo audio over Wi-Fi, with about 190 ms of receiver delay. The assistant mic route only works during follow-up questions, not continuously.
- **Why not:** getting the key needs a Meta login and replaces the current owner key, which would probably disrupt the official app. Visor's own desktop app goes through a phone. A firmware update could break it, Meta's [developer terms](https://wearables.developer.meta.com/terms) prohibit reverse engineering, and Visor's code is AGPL-3.0.
- **Official SDK:** [iOS and Android only](https://developers.meta.com/wearables/faq/), and it depends on the Meta AI app.

If the headset mic fails, use an external mic. That costs far less than this route.

## (c) Translation pipeline

### Speech to text

Accuracy is on real speech from Google's FLEURS test set, first 60 clips unless noted. **VM** figures.

| Engine | Language | Error rate | Speed | Verdict |
|---|---|---|---|---|
| **Typhoon ASR Edge** (33M) | Thai | 13.8% of characters | 47 ms per 13.8 s clip | **Use** |
| WhisperKit large-v3 turbo, 626 MB | Thai | 15.5% (Typhoon: 13.7% on the same 20 clips) | 1.5x real time | Too slow here; should be faster on a real Mac. Turned "nearest" into "far" in the test phrase |
| FluidAudio Nemotron 3.5 multilingual | Thai | 99% (20 clips), mostly blank | 9x real time | Unusable, although `th-TH` is listed. The same model handled English correctly |
| FluidAudio Parakeet v3 | Thai | n/a | n/a | No Thai |
| Apple SpeechAnalyzer | Thai | n/a | n/a | No Thai in its 20 dictation locales; the newer transcriber is unavailable on the VM. The older recognizer has Thai, but not on-device |
| **Nemotron Streaming 0.6B**, 160 ms | English | 13.8% of words | 4 to 5x real time | **Use** |
| Kroko Zipformer | English | 19.3% of words | 59x real time | Backup for a Raspberry Pi |
| Apple dictation | English | not scored | final 5.7 s after speech | Retest on a real Mac |

- Thai error rates are inflated by spelling differences such as digits versus words. Typhoon's [model card](https://huggingface.co/typhoon-ai/typhoon-asr-edge) reports 6.6 to 7.4% after normalizing those.
- Typhoon is not a streaming model. It is small enough to run again on the growing phrase every 0.3 s, which gives partial text.
- Its weights are CC BY-SA 4.0 plus OpenTyphoon terms. Read those before distributing the app.
- Spanish speech input has no engine yet. Spanish output works.

### Text to speech

Time from text to first audible sound, for the five short clips in the bench. **VM** figures.

| Engine | Language | Median | p90 | Notes |
|---|---|---|---|---|
| **Apple Kanya** | Thai | 8 ms | 21 ms | Default. The first call after launch took about 0.25 s |
| Kokoro-Thai ([AWS fine-tune](https://github.com/awslabs/FastThaiG2P), Apache-2.0) | Thai | 586 ms | 779 ms | Best local neural Thai voice I found |
| MMS-TTS | Thai | 132 to 609 ms | n/a | Separate test, by clause length |
| **Apple Samantha** | English | 12 ms | 16 ms | Default |
| Kokoro v1.0 | English | 732 ms | 798 ms | |

Nobody has judged how natural these sound. Listen before accepting the default, because Kokoro would add about 0.6 to 0.7 s here. Standard Kokoro has no Thai.

### Latency budget

**VM, synthetic:** ten clips made with macOS voices, replayed at real-time speed, three rounds (22 Thai and 16 English phrases after splitting at pauses). **Translation was skipped** because the VM is not signed in, so prepared translations stood in. Output went to a virtual device.

| Stage | Thai to English, median / p90 | English to Thai, median / p90 |
|---|---|---|
| Speech end to final text | 274 / 278 ms | 302 / 334 ms |
| First clause to first TTS audio | 9 / 11 ms | 5 / 5 ms |
| TTS audio to output device | 18 / 1048 ms | 19 / 25 ms |
| **Speech end to output, without translation** | 299 / 1333 ms | 334 / 367 ms |

- Speech end to final text includes the 250 ms of silence that marks the end of a phrase.
- These use the pipeline's own estimate of when speech ended. Measured against the clips' true end, final text took 342 / 423 ms (median / p90) for Thai and 358 / 397 ms for English.
- A high p90 for output means a phrase waited for the previous one to finish playing. Pausing mid-sentence splits it in two.

**Projected total:**

| Part | Time | Basis |
|---|---|---|
| Speech end to final text | 0.35 s | Measured, VM |
| First translated token | 1.1 s | [Published](https://artificialanalysis.ai/models/gpt-6-luna) for GPT-6 Luna without reasoning; 1.86 s at low effort |
| Rest of the first clause, TTS, output | 0.05 to 0.15 s | Part measured, part estimate |
| Bluetooth to the ear | 0.15 to 0.2 s | Estimate from AirPods |
| **Total** | **about 1.6 to 1.8 s** | about 2.4 to 2.6 s if only low effort is offered |

The published figure comes from longer prompts over the paid API. Yours may differ in either direction, so the first real bench decides this. For comparison, Meta cited [2.7 s](https://www.meta.com/blog/live-translation-ai-glasses-deep-dive/) for its own feature in November 2025. Meta now supports Thai too, but needs the phone.

Ways to get closer to 1 s, in order:

1. Start translating stable partial text before the speaker stops, and discard it if the text changes. This attacks the largest part, but uses more of the plan.
2. Use the WebSocket connection OpenAI mentions for this flow.
3. Shorten the end-of-phrase silence. This saves up to about 0.1 s and splits more sentences.
4. Switch to a speech-to-speech service, which needs an API key.

### Sign in with ChatGPT

Everything below follows OpenAI's [documentation](https://developers.openai.com/siwc/token-sharing-open-source). The code does not use the Codex client ID, `chatgpt.com/backend-api`, or any Codex voice endpoint.

**No app registration is needed in advance.** The first sign-in registers a client that belongs to you, and the app reuses it. There is no client secret.

What you must do:

1. **Settle eligibility.** The flow covers [open-source and locally hosted apps](https://developers.openai.com/siwc/token-sharing-open-source). This repo is private without a licence. Add an open-source licence and make it public, or ask OpenAI whether private personal use qualifies. A paid or hosted version needs their interest form.
2. Run `.venv/bin/python scripts/chatgpt_login.py` and approve plan use in the browser.
3. Check any limit for the app under ChatGPT Settings > Usage.

How it behaves:

- Tokens are stored in `~/.config/rayban-translator/chatgpt.json`, readable only by your user. `--sign-out` revokes them.
- `model = "auto"` picks the newest small model on the account and its lowest reasoning effort. `latency_bench.py translate --models all` compares them all.
- Each request's token usage goes in the latency log.
- It has only been tested against a local stand-in server, never against OpenAI.

### Can a ChatGPT subscription be used from code?

- **Text: yes, through this flow only.** Usage is shared with Codex and other connected apps. On Plus it counts toward a [five-hour limit](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations); that limit does not apply to Pro.
- **Voice: no.** Audio input and transcription are [not supported](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference).
- **The normal API is [billed separately](https://help.openai.com/en/articles/9039756-managing-billing-for-chatgpt-and-the-api-platform).** Pro and Business can claim [monthly API credits](https://help.openai.com/en/articles/20001626-api-credits-benefit-for-eligible-chatgpt-subscriptions); Plus cannot.

### Fallback services

These have entries in `config.toml` and are not implemented. Choosing one explains that and stops.

| Service | Thai to English | English to Thai | Notes |
|---|---|---|---|
| [Gemini Live Translate](https://aistudio.google.com/docs/live-api/live-translate) | Yes | Yes | Google says it starts "in under two seconds" |
| [Soniox](https://docs.soniox.com/translation/stt-translation/rt-translation) translation and TTS | Yes | Yes | About $0.18 per hour, plus $0.70 per hour of generated speech |
| [gpt-realtime-translate](https://developers.openai.com/api/docs/guides/realtime-translation) | Yes | **No Thai output** | $0.034 per minute |

## Proposed Phase 1 architecture

```text
partner: Mac or clip-on mic --+                                      +-- glasses speakers
                              +-> Backend.run(audio, out, log) ------+
wearer:  glasses mic ---------+        |                             +-- Mac speaker
                                       |
              local-pipeline: SpeechToText -> Translator -> TextToSpeech
              or one speech-to-speech service in place of all three
```

- Interfaces are in `translator/interfaces.py`. Each stage can be swapped in `config.toml`, and a speech-to-speech service replaces `Backend` as a whole.
- Phase 1 would add both directions at once, early translation of partial text, echo protection, reconnecting after a Bluetooth drop, and a menu bar start/stop control.
- A Raspberry Pi can come later through PipeWire's headset support. The Apple voices would need replacing, and the English model may be too heavy.

## Open risks

1. **Partner pickup** through the glasses' mic. Test this first.
2. **First-token time** on the plan, which decides whether 1 s is possible.
3. **Eligibility** of a private repo for plan sharing.
4. **Plan limits** shared with Codex during long conversations.
5. **Echo.** The prototype has no guard. If a mic hears the translated speech, it may translate it again.
6. **Thai accuracy** on noisy streets and low-rate headset audio is untested.
7. **Audio device changes.** The live script reopens its streams when a sample rate changes at startup. It stops with a message if a device drops out later.

## Commands for the owner's Mac

You need an Apple Silicon Mac with Apple's command line tools (`xcode-select --install`). Nothing runs as root. If the Mac is not a MacBook, replace `MacBook` with part of its speaker or mic name from `scripts/probe_devices.sh`. Allow microphone access when macOS asks.

**Without the glasses**

```bash
git clone https://github.com/EClinick/rayban-translator.git && cd rayban-translator
git checkout phase0-spike
scripts/setup.sh
.venv/bin/python scripts/latency_bench.py --output MacBook
.venv/bin/python scripts/chatgpt_login.py
.venv/bin/python scripts/latency_bench.py translate --runs 5
.venv/bin/python scripts/latency_bench.py pipeline --output MacBook
```

The first bench downloads the speech models. It skips translation until you sign in.

**Pair the glasses as described above, then wear them with the arms open**

```bash
scripts/probe_devices.sh
.venv/bin/python scripts/record_test.py
.venv/bin/python scripts/record_test.py --duplex
.venv/bin/python scripts/record_test.py --label partner
```

For the last one, stay silent while someone speaks from about 1 m away. Compare its speech level with the first recording.

**Take the glasses off, keep the arms open, and hold them next to the Mac's mic**

```bash
.venv/bin/python scripts/record_test.py --latency
.venv/bin/python scripts/record_test.py --latency --output MacBook
```

The difference between the two is the Bluetooth delay.

**Wear the glasses again for the live run; Ctrl-C stops each one**

```bash
.venv/bin/python scripts/translate_live.py --from en --to th --output MacBook
.venv/bin/python scripts/translate_live.py --from th --to en --input MacBook
.venv/bin/python scripts/latency_report.py
```

The first uses the glasses' mic for you and the Mac's speaker for your partner. The second uses the Mac's mic for your partner and plays in your glasses.

Send back the terminal output, `logs/`, and the two recordings in `probe_output/`. Logs contain no speech or text unless you set `log_text = true`. The recordings are your voices.
