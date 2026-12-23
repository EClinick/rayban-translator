// Streams AVSpeechSynthesizer output to stdout so the caller can choose the output device.
// Usage: apple_tts <language>. Each stdin line is spoken. Reply frames are a little-endian
// Int32 sample count followed by that many Float32 samples; a count of 0 ends the utterance.
// The first frame holds only the sample rate, as a count.

import AVFoundation

setvbuf(stdout, nil, _IONBF, 0)

func send(_ count: Int, _ samples: UnsafePointer<Float>? = nil) {
    var header = Int32(count).littleEndian
    fwrite(&header, 4, 1, stdout)
    if let samples { fwrite(samples, 4, count, stdout) }
}

let language = CommandLine.arguments.dropFirst().first ?? "en"
let voices = AVSpeechSynthesisVoice.speechVoices().filter {
    $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice)
}
// Prefer Premium, then Enhanced, then the stock voice for the language.
let stock = AVSpeechSynthesisVoice(language: language == "en" ? "en-US" : language)
let best = voices.max { $0.quality.rawValue < $1.quality.rawValue }
guard let voice = (best?.quality ?? .default) != .default ? best : stock ?? best else {
    FileHandle.standardError.write(Data("No macOS voice installed for '\(language)'.\n".utf8))
    exit(1)
}
FileHandle.standardError.write(Data("voice: \(voice.name) (\(voice.language))\n".utf8))

let synthesizer = AVSpeechSynthesizer()

func speak(_ text: String, onAudio: @escaping (AVAudioPCMBuffer) -> Void) {
    let finished = DispatchSemaphore(value: 0)
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    var ended = false
    synthesizer.write(utterance) { buffer in
        guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
            if !ended { ended = true; finished.signal() }
            return
        }
        onAudio(pcm)
    }
    finished.wait()
}

DispatchQueue.global(qos: .userInteractive).async {
    // The first utterance loads the voice, so spend it before reporting ready.
    var rate = 22050
    speak(language == "th" ? "ครับ" : "ok") { rate = Int($0.format.sampleRate) }
    send(rate)
    while let line = readLine() {
        if !line.isEmpty {
            speak(line) { pcm in
                let count = Int(pcm.frameLength)
                if let floats = pcm.floatChannelData {
                    send(count, floats[0])
                } else if let ints = pcm.int16ChannelData {
                    let converted = (0..<count).map { Float(ints[0][$0]) / 32768 }
                    converted.withUnsafeBufferPointer { send(count, $0.baseAddress) }
                }
            }
        }
        send(0)
    }
    exit(0)
}
dispatchMain()
