import Foundation

var failures = 0
var checks = 0
func expect(_ condition: Bool, _ message: @autoclosure () -> String, line: UInt = #line) {
    checks += 1
    if !condition { failures += 1; print("FAIL line \(line): \(message())") }
}

/// Mirrors the prompter's displayed text: one space around every Chinese
/// character and bracketed cue. Tests/run-replay.sh covers the real splitter.
func display(_ text: String) -> String {
    var spaced = ""
    for character in text {
        let isolated = character.unicodeScalars.first.map { (0x3040...0x9FFF).contains($0.value) } ?? false
        if isolated { spaced += " \(character) " }
        else if character == "[" { spaced += " [" }
        else if character == "]" { spaced += "] " }
        else { spaced.append(character) }
    }
    return spaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

/// Feeds a growing transcript character by character, as a live recognizer would.
struct Reader {
    let text: String
    let tracker: ChineseReadingTracker
    var position = 0
    var heard = ""
    var furthestStep = 0

    init(_ script: String) {
        text = display(script)
        tracker = ChineseReadingTracker(
            text: text, annotationRanges: SpeechTextAlignment.annotationRanges(in: text)
        )
    }

    mutating func say(_ speech: String, chunk: Int = 3) {
        var rest = Substring(speech)
        while !rest.isEmpty {
            heard += rest.prefix(chunk)
            rest = rest.dropFirst(chunk)
            let next = tracker.position(spoken: heard, from: position)
            expect(next >= position, "moved backwards")
            furthestStep = max(furthestStep, next - position)
            position = next
        }
    }

    /// Offset just after `phrase` in the displayed text (nth occurrence).
    func end(of phrase: String, occurrence: Int = 1) -> Int {
        var from = text.startIndex
        var found: Range<String.Index>?
        for _ in 0..<occurrence {
            found = text.range(of: display(phrase), range: from..<text.endIndex)
            from = found!.upperBound
        }
        return text.distance(from: text.startIndex, to: found!.upperBound)
    }

    /// True when the position is at `phrase`'s end, allowing for `slack` characters.
    func isAt(_ phrase: String, occurrence: Int = 1, slack: Int = 4) -> Bool {
        abs(position - end(of: phrase, occurrence: occurrence)) <= slack
    }
}

func canFollow(_ text: String) -> Bool {
    ChineseReadingTracker.canFollow(text, annotationRanges: SpeechTextAlignment.annotationRanges(in: text))
}

let script = """
春天到了，公园里的花都开了。
早上有人在湖边跑步，也有人坐在长椅上看书。
中午太阳很好，孩子们在草地上放风筝。
傍晚下了一点小雨，大家就慢慢走回家。
晚上风停了，街上只剩下路灯和几只猫。
"""

// Reading the script as written reaches the end and never runs ahead.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了")
    expect(r.isAt("花都开了"), "at \(r.position)")
    r.say("早上有人在湖边跑步")
    expect(r.isAt("湖边跑步"), "at \(r.position)")
    r.say("也有人坐在长椅上看书中午太阳很好孩子们在草地上放风筝傍晚下了一点小雨大家就慢慢走回家晚上风停了街上只剩下路灯和几只猫")
    expect(r.position == r.text.count, "finished at \(r.position) of \(r.text.count)")
    expect(r.furthestStep <= 12, "largest step \(r.furthestStep)")
}

// Same-sounding characters from the recognizer count as read.
do {
    var r = Reader(script)
    r.say("春天道了公园理的花都开乐早尚有人再胡边跑布")
    expect(r.isAt("湖边跑步"), "at \(r.position)")
}

// Flat/retroflex and front/back nasal confusions still count.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了早上有人在湖边跑步也有人坐在藏椅桑看苏")
    expect(r.isAt("长椅上看书"), "at \(r.position)")
}

// Traditional output from the recognizer matches a simplified script.
do {
    var r = Reader(script)
    r.say("春天到了公園裡的花都開了")
    expect(r.isAt("花都开了"), "at \(r.position)")
}

// Dropped characters, wrong characters and filler words.
do {
    var r = Reader(script)
    r.say("春天到了公园的花开了")
    expect(r.isAt("花都开了"), "dropped: \(r.position)")
    r.say("就是那个早上有人在湖边散步")
    expect(r.isAt("湖边跑步", slack: 6), "wrong word: \(r.position)")
    r.say("嗯也有人那个坐在长椅上看书")
    expect(r.isAt("长椅上看书"), "filler: \(r.position)")
}

// Filler words alone never move the prompt more than a character or two.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了")
    let before = r.position
    r.say("就是那个然后嗯就是说呢")
    expect(r.position - before <= 4, "filler moved \(r.position - before)")
}

// No new words, no movement: repeated or revised results keep the position.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了早上有人在湖边")
    let before = r.position
    for _ in 0..<50 { r.position = r.tracker.position(spoken: r.heard, from: r.position) }
    expect(r.position == before, "drifted")
    r.position = r.tracker.position(spoken: r.heard + "。", from: r.position)
    r.position = r.tracker.position(spoken: "", from: r.position)
    expect(r.position == before, "punctuation moved the prompt")
}

// An improvised sentence holds the prompt; returning picks it up again.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了早上有人在湖边跑步也有人坐在长椅上看书")
    let before = r.position
    r.say("其实我自己平时很懒周末基本不出门")
    expect(r.position - before <= 4, "improvising moved \(r.position - before)")
    r.say("傍晚下了一点小雨大家")
    expect(r.isAt("小雨，大家", slack: 6), "rejoined at \(r.position)")
}

// Skipping a whole sentence without improvising.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了")
    r.say("中午太阳很好孩子们")
    expect(r.isAt("孩子们", slack: 6), "at \(r.position)")
}

// A phrase that appears twice must not pull the prompt to the later copy.
do {
    var r = Reader("我们先看第一张图，然后再说结论。\n我们先看第二张图，然后再说结论。\n我们先看第三张图，然后再说结论。")
    r.say("我们先看")
    expect(r.isAt("我们先看"), "at \(r.position)")
    r.say("第一张图然后再说结论")
    expect(r.isAt("然后再说结论", occurrence: 1), "at \(r.position)")
    r.say("我们先看第二张图然后再说结论")
    expect(r.isAt("然后再说结论", occurrence: 2), "at \(r.position)")
}

// Saying the same sentence again keeps the place, then carries on.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了")
    let before = r.position
    r.say("春天到了公园里的花都开了")
    expect(r.position == before, "repeat moved \(r.position - before)")
    r.say("早上有人在湖边跑步")
    expect(r.isAt("湖边跑步"), "at \(r.position)")
}

// Latin words inside Chinese: spelled out, misheard, or missing altogether.
do {
    let mixed = "我们用 Python 写脚本，再让 AI 检查一遍，最后发到 GitHub 上面。"
    for speech in [
        "我们用python写脚本再让AI检查一遍最后发到github上面",
        "我们用派森写脚本再让 A I 检查一遍最后发到 git hub 上面",
        "我们用写脚本再让爱检查一遍最后发到给他哈布上面",
    ] {
        var r = Reader(mixed)
        r.say(speech)
        expect(r.position == r.text.count, "\(speech): \(r.position) of \(r.text.count)")
    }
}

// Digits in the script match spoken numerals and the other way round.
do {
    var r = Reader("这个月有 3 个新人，去年只有二个，2026 年会更多。")
    r.say("这个月有三个新人去年只有2个二零二六年会更多")
    expect(r.position == r.text.count, "at \(r.position) of \(r.text.count)")
}

// Bracketed cues are never expected to be spoken.
do {
    var r = Reader("大家好，[微笑] 今天聊聊天气。[停一下] 明天有雨。")
    r.say("大家好")
    expect(r.position >= r.end(of: "[微笑]"), "cue not skipped: \(r.position)")
    r.say("今天聊聊天气明天有雨")
    expect(r.position == r.text.count, "at \(r.position) of \(r.text.count)")
}

// A transcript window that restarts from scratch keeps following.
do {
    var r = Reader(script)
    r.say("春天到了公园里的花都开了早上有人在湖边跑步")
    r.heard = ""
    r.say("湖边跑步也有人坐在长椅上")
    expect(r.isAt("坐在长椅上"), "at \(r.position)")
}

// Starting in the middle, as after tapping a word.
do {
    var r = Reader(script)
    r.position = r.end(of: "放风筝。")
    r.say("傍晚下了一点小雨")
    expect(r.isAt("一点小雨"), "at \(r.position)")
}

// Only Chinese scripts use this tracker; other languages keep the existing one.
expect(canFollow(display(script)), "Chinese script")
expect(canFollow(display("我每天用 Swift 和 Python 写 code。")), "mixed script")
expect(!canFollow(display("Spring is here and the park is full of flowers.")), "English script")
expect(!canFollow(display("We visited 北京 last spring and stayed for two weeks near the old town.")), "English with a name")
expect(!canFollow(display("春が来て、公園の花が咲きました。")), "Japanese script")
expect(!canFollow(""), "empty script")
expect(!canFollow(display("Hello world [请微笑然后停一下]")), "English with a Chinese cue")
expect(canFollow(display("大家好 [smile and wait for the applause]")), "Chinese with an English cue")

// A long script stays fast enough for live results.
do {
    let long = Array(repeating: script, count: 60).joined(separator: "\n")
    var r = Reader(long)
    let started = Date()
    r.say("春天到了公园里的花都开了早上有人在湖边跑步也有人坐在长椅上看书", chunk: 1)
    let perResult = Date().timeIntervalSince(started) / 31
    expect(perResult < 0.05, "\(perResult) s per result")
}

print("\(checks) Chinese reading checks; \(failures) failed")
exit(failures == 0 ? 0 : 1)
