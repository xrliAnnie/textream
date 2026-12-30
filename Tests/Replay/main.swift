import AVFoundation
import Foundation
import SwiftUI

// Plays a recorded file through the production recognizer and tracker at
// real-time speed and prints one JSON line for every change of position.
// With a snapshot folder it also renders the prompter's scrolling text once a
// second at the default notch size, in a window that is never shown.
// usage: replay <model.gguf> <script.txt> <audio.wav> <speech locale> [snapshots]

guard (5...6).contains(CommandLine.arguments.count) else {
    print("usage: replay <model> <script> <audio> <locale> [snapshots]")
    exit(2)
}
let arguments = CommandLine.arguments
let script = try String(contentsOfFile: arguments[2], encoding: .utf8)
let file = try AVAudioFile(forReading: URL(fileURLWithPath: arguments[3]))

// Volatile overrides: the replay must not write the reader's saved settings.
UserDefaults.standard.setVolatileDomain([
    "speechLocale": arguments[4],
    "speechEngine": "local",
    "listeningMode": "wordTracking",
], forName: UserDefaults.argumentDomain)

let recognizer = SpeechRecognizer()
let words = splitTextIntoWords(script)
let total = words.joined(separator: " ").count
let frames = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
var fedSeconds = 0.0
var lastCount = -1
var lastText = ""
var silentTail = 30 // 3 s after the recording so late results are included

func emit(_ values: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
}

func finish(_ code: Int32) -> Never {
    recognizer.stop()
    LocalSpeechEngine.shared.unloadModelSynchronously()
    exit(code)
}

struct ReplayPrompt: View {
    let recognizer: SpeechRecognizer
    let words: [String]

    var body: some View {
        SpeechScrollView(
            words: words,
            highlightedCharCount: recognizer.recognizedCharCount,
            font: NotchSettings.shared.font,
            isListening: true
        )
        .background(.black)
    }
}

let snapshotFolder = arguments.count == 6 ? URL(fileURLWithPath: arguments[5]) : nil
var window: NSWindow?
if snapshotFolder != nil {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let frame = NSRect(
        x: 0, y: 0, width: NotchSettings.defaultWidth - 32, height: NotchSettings.defaultHeight - 40
    )
    let hidden = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    hidden.contentView = NSHostingView(rootView: ReplayPrompt(recognizer: recognizer, words: words))
    window = hidden
}

func snapshot(at second: Int) {
    guard let snapshotFolder, let view = window?.contentView else { return }
    view.layoutSubtreeIfNeeded()
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: image)
    let name = String(format: "%03d-%d.png", second, recognizer.recognizedCharCount)
    do {
        try image.representation(using: .png, properties: [:])!
            .write(to: snapshotFolder.appendingPathComponent(name))
    } catch {
        print("snapshot failed: \(error)")
        finish(1)
    }
}

LocalSpeechEngine.shared.loadModel(at: arguments[1]) { result in
    guard case .success(let info) = result else {
        print("model failed to load: \(result)")
        finish(1)
    }
    emit(["model": info.variant, "arch": info.arch, "streaming": info.supportsStreaming, "total": total])
    recognizer.beginReplay(text: script, info: info)

    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        if file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: frames) } catch {
                print("audio read failed: \(error)")
                finish(1)
            }
        } else {
            silentTail -= 1
            buffer.frameLength = frames
            for channel in 0..<Int(buffer.format.channelCount) {
                buffer.floatChannelData![channel].update(repeating: 0, count: Int(frames))
            }
        }
        recognizer.replay(buffer)
        fedSeconds += 0.1
        let tenths = Int((fedSeconds * 10).rounded())
        if tenths % 10 == 0 { snapshot(at: tenths / 10) }

        if recognizer.recognizedCharCount != lastCount || recognizer.lastSpokenText != lastText {
            lastCount = recognizer.recognizedCharCount
            lastText = recognizer.lastSpokenText
            emit(["t": (fedSeconds * 10).rounded() / 10, "count": lastCount, "heard": lastText])
        }
        if let error = recognizer.error {
            print("recognizer failed: \(error)")
            finish(1)
        }
        if silentTail <= 0 { finish(0) }
    }
}
RunLoop.main.run()
