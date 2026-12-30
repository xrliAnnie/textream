import Foundation

// Every way the app starts or restarts listening must go through the recorded
// microphone. Needs no speech model: voice-activated mode opens the microphone
// the same way without recognizing words.

private func wait(seconds: TimeInterval = 3, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        guard Date() < deadline else { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return true
}

func runMicrophoneChecks() -> Never {
    UserDefaults.standard.setVolatileDomain([
        "listeningMode": "silencePaused",
        "selectedMicUID": "",
    ], forName: UserDefaults.argumentDomain)

    var failures = 0
    func expect(_ condition: Bool, _ label: String) {
        print("\(condition ? "ok  " : "FAIL") \(label)")
        if !condition { failures += 1 }
    }

    let unused = SpeechRecognizer()
    unused.forceStop()
    unused.forceStop()
    expect(
        !unused.isListening && !unused.isStarting && AVAudioEngine.inputNodeUses == 0,
        "stopping before ever listening does not touch the microphone"
    )

    let recognizer = SpeechRecognizer()
    func restarted(_ count: Int) -> Bool {
        wait { AVAudioEngine.startCount == count && recognizer.isListening }
    }

    recognizer.start(with: String(repeating: "清晨的阳光照进房间。", count: 80))
    expect(restarted(1), "starting uses the recorded microphone")

    recognizer.jumpTo(charOffset: 40)
    expect(!wait(seconds: 1) { AVAudioEngine.startCount != 1 }, "a nearby tap does not restart")

    recognizer.jumpTo(charOffset: 900)
    expect(restarted(2), "a far tap restarts on the recorded microphone")

    AVAudioEngine.running?.stop()
    recognizer.jumpTo(charOffset: recognizer.recognizedCharCount)
    expect(restarted(3), "a tap after the engine died restarts on the recorded microphone")

    AVAudioEngine.reportDeviceChange()
    expect(restarted(4), "a changed microphone restarts on the recorded microphone")

    recognizer.stop()
    recognizer.resume()
    expect(restarted(5), "resuming uses the recorded microphone")

    recognizer.stop()
    expect(AVAudioEngine.running?.isRunning != true, "stopping stops the recorded microphone")

    // Once stopped, only the reader may start it again. Longer than any delayed restart.
    let uses = AVAudioEngine.inputNodeUses
    func staysOff() -> Bool {
        !wait(seconds: 2) {
            AVAudioEngine.startCount != 5 || AVAudioEngine.inputNodeUses != uses
                || recognizer.isListening || recognizer.isStarting
        }
    }
    let place = recognizer.recognizedCharCount
    recognizer.jumpTo(charOffset: place - 20)
    expect(staysOff() && recognizer.recognizedCharCount == place - 20, "a nearby tap while stopped only moves the text")
    recognizer.jumpTo(charOffset: 40)
    expect(staysOff() && recognizer.recognizedCharCount == 40, "a far tap while stopped only moves the text")
    AVAudioEngine.reportDeviceChange()
    expect(staysOff(), "a changed microphone while stopped does not start listening")

    // Pages. Every way of turning a page ends in one of these calls: the next and
    // previous buttons, the automatic countdown, the page picker and "beginning".
    let service = TextreamService.shared
    let reader = service.overlayController.speechRecognizer
    service.pages = (1...3).map { "第\($0)页，清晨的阳光照进房间。" }
    let turns: [(name: String, page: Int, turn: () -> Void)] = [
        ("next page or countdown", 1, { service.advanceToNextPage() }),
        ("page picker", 2, { service.jumpToPage(index: 2) }),
        ("previous page", 1, { service.goToPreviousPage() }),
        ("beginning", 0, { service.jumpToPage(index: 0) }),
    ]
    // Outlasts the 0.3 s start after a page turn and the 0.5 s restart delay.
    func settledStarts() -> Int {
        _ = wait(seconds: 1.2) { false }
        return AVAudioEngine.startCount
    }

    reader.start(with: service.currentPageText)
    for (name, page, turn) in turns {
        let before = settledStarts()
        turn()
        expect(
            settledStarts() > before && reader.isListening && service.currentPageIndex == page,
            "\(name) keeps listening"
        )
    }

    reader.stop() // What the app does by itself at the end of a page.
    let atPageEnd = settledStarts()
    service.advanceToNextPage()
    expect(settledStarts() > atPageEnd && reader.isListening, "a page finished by the app continues on the next one")

    service.jumpToPage(index: 0)
    _ = settledStarts()
    reader.toggleListening()
    let whenStopped = settledStarts()
    for (name, page, turn) in turns {
        turn()
        expect(
            settledStarts() == whenStopped && !reader.isListening && !reader.isStarting
                && service.currentPageIndex == page && reader.recognizedCharCount == 0,
            "\(name) after the reader stopped only changes the text"
        )
    }
    reader.toggleListening()
    expect(settledStarts() == whenStopped + 1 && reader.isListening, "the reader can start again after turning pages")

    service.advanceToNextPage()
    _ = wait(seconds: 0.1) { false }
    reader.toggleListening()
    let stoppedEarly = AVAudioEngine.startCount
    expect(settledStarts() == stoppedEarly && !reader.isListening, "stopping right after a page turn wins")

    reader.start(with: service.currentPageText)
    expect(settledStarts() == stoppedEarly + 1 && reader.isListening && !reader.isStoppedByReader, "opening a script again listens")
    reader.stop()

    print(failures == 0 ? "Microphone checks passed" : "\(failures) microphone checks failed")
    exit(failures == 0 ? 0 : 1)
}
