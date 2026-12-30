import AVFoundation
import Foundation
import SwiftUI

// Plays a recorded file through the production recognizer and tracker at
// real-time speed and prints one JSON line for every change of position.
// With a snapshot folder it also renders the prompter's scrolling text once a
// second at the default notch size, in a window that is never shown.
// TEXTREAM_REPLAY_EVENTS acts as the reader during the recording, for example
// "12.5 tap 71, 12.7 stop, 20 start": seconds, then one of
//   tap [offset]  tap the word at that character offset, or the current word
//   stop, start   press the listening button
//   page          turn to a page with the same script
//   device        switch the microphone, which makes the app restart listening
//
// The app's own start and restart code runs unchanged; RecordedMicrophone.swift
// replaces the system's microphone types. Start this through run-replay.sh,
// which refuses to run a program that could record.
// usage: replay <model name> <script.txt> <audio.wav> <speech locale> [snapshots]
//        replay --check

let arguments = CommandLine.arguments
if arguments.count == 2, arguments[1] == "--check" { runMicrophoneChecks() }
guard (5...6).contains(arguments.count) else {
    print("usage: replay <model name> <script> <audio> <locale> [snapshots], or replay --check")
    exit(2)
}
let script = try String(contentsOfFile: arguments[2], encoding: .utf8)
let file = try AVAudioFile(forReading: URL(fileURLWithPath: arguments[3]))
guard file.processingFormat.channelCount == 1 else {
    print("the recording must be mono")
    exit(2)
}
AVAudioEngine.recordingFormat = file.processingFormat

// Volatile overrides: the replay must not write the reader's saved settings.
UserDefaults.standard.setVolatileDomain([
    "speechLocale": arguments[4],
    "speechEngine": "local",
    "localModelFilename": arguments[1],
    "selectedMicUID": "",
    "listeningMode": "wordTracking",
], forName: UserDefaults.argumentDomain)

let recognizer = SpeechRecognizer()
let words = splitTextIntoWords(script)
let total = words.joined(separator: " ").count
let frames = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
let events: [(tenths: Int, name: String, offset: Int?)] =
    (ProcessInfo.processInfo.environment["TEXTREAM_REPLAY_EVENTS"] ?? "").split(separator: ",").map { event in
        let parts = event.split(separator: " ")
        guard parts.count >= 2, let seconds = Double(parts[0]),
              ["tap", "stop", "start", "page", "device"].contains(parts[1]) else {
            print("unknown event: \(event)")
            exit(2)
        }
        return (Int((seconds * 10).rounded()), String(parts[1]), parts.count > 2 ? Int(parts[2]) : nil)
    }
var hasStarted = false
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

func playNextTenth() {
    if let error = recognizer.error {
        print("recognizer failed: \(error)")
        finish(1)
    }
    // Loading the model takes a moment; nobody reads before listening begins.
    guard hasStarted || recognizer.isListening else { return }
    if !hasStarted {
        hasStarted = true
        emit(["model": arguments[1], "total": total])
    }

    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
    if file.framePosition < file.length {
        do { try file.read(into: buffer, frameCount: frames) } catch {
            print("audio read failed: \(error)")
            finish(1)
        }
    } else {
        silentTail -= 1
        buffer.frameLength = frames
        buffer.floatChannelData![0].update(repeating: 0, count: Int(frames))
    }
    AVAudioEngine.deliver(buffer)
    fedSeconds += 0.1
    let now = Int((fedSeconds * 10).rounded())
    if now % 10 == 0 { snapshot(at: now / 10) }
    for event in events where event.tenths == now {
        switch event.name {
        case "tap": recognizer.jumpTo(charOffset: event.offset ?? recognizer.recognizedCharCount)
        case "stop" where recognizer.isListening || recognizer.isStarting,
             "start" where !recognizer.isListening && !recognizer.isStarting: recognizer.toggleListening()
        case "page": recognizer.turnPage(to: script)
        case "device": AVAudioEngine.reportDeviceChange()
        default: break
        }
    }

    if recognizer.recognizedCharCount != lastCount || recognizer.lastSpokenText != lastText {
        lastCount = recognizer.recognizedCharCount
        lastText = recognizer.lastSpokenText
        emit([
            "t": (fedSeconds * 10).rounded() / 10, "count": lastCount, "heard": lastText,
            "engineStarts": AVAudioEngine.startCount, "listening": recognizer.isListening,
        ])
    }
    if silentTail <= 0 { finish(0) }
}

recognizer.start(with: script)
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in playNextTenth() }
RunLoop.main.run()
