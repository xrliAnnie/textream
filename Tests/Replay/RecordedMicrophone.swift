import AVFoundation

// Stand-ins for the system types that open the microphone. Declared in the test
// module, they take the place of the framework types everywhere in the app
// sources compiled with them, so the test program contains no way to record.
// Tests/run-replay.sh checks that in the built program before running it.

final class AVCaptureDevice {
    enum AuthorizationStatus { case notDetermined, restricted, denied, authorized }

    static func authorizationStatus(for type: AVMediaType) -> AuthorizationStatus { .authorized }

    static func requestAccess(for type: AVMediaType, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}

// There is no audio unit either, so selecting an input device does nothing.
typealias AudioUnit = OpaquePointer

@discardableResult
func AudioUnitSetProperty(
    _ unit: AudioUnit, _ property: UInt32, _ scope: UInt32, _ element: UInt32,
    _ data: UnsafeRawPointer?, _ size: UInt32
) -> OSStatus { noErr }

@discardableResult
func AudioUnitInitialize(_ unit: AudioUnit) -> OSStatus { noErr }

@discardableResult
func AudioUnitUninitialize(_ unit: AudioUnit) -> OSStatus { noErr }

extension NSNotification.Name {
    static let AVAudioEngineConfigurationChange = NSNotification.Name("RecordedMicrophoneChange")
}

final class AVAudioInputNode {
    fileprivate var tap: AVAudioNodeTapBlock?

    var audioUnit: AudioUnit? { nil }

    func outputFormat(forBus bus: AVAudioNodeBus) -> AVAudioFormat { AVAudioEngine.recordingFormat }

    func installTap(
        onBus bus: AVAudioNodeBus, bufferSize: AVAudioFrameCount,
        format: AVAudioFormat?, block: @escaping AVAudioNodeTapBlock
    ) {
        tap = block
    }

    func removeTap(onBus bus: AVAudioNodeBus) { tap = nil }
}

final class AVAudioEngine {
    /// Format of the recording being replayed.
    static var recordingFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    /// The engine the app most recently started.
    private(set) static weak var running: AVAudioEngine?
    private(set) static var startCount = 0

    /// How often the app reached for the microphone, started or not.
    private(set) static var inputNodeUses = 0

    private let node = AVAudioInputNode()
    var inputNode: AVAudioInputNode {
        Self.inputNodeUses += 1
        return node
    }
    private(set) var isRunning = false

    func prepare() {}

    func start() throws {
        isRunning = true
        Self.running = self
        Self.startCount += 1
    }

    func stop() { isRunning = false }

    /// What the system posts when the microphone is switched or unplugged.
    static func reportDeviceChange() {
        guard let running else { return }
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: running)
    }

    /// Audio arrives on a thread of its own, as it does from the system.
    private static let audioThread = DispatchQueue(label: "recorded-microphone")

    /// Hands a piece of the recording to the app as if it had been captured.
    static func deliver(_ buffer: AVAudioPCMBuffer) {
        guard let running, running.isRunning, let tap = running.node.tap else { return }
        audioThread.async {
            tap(buffer, AVAudioTime(sampleTime: 0, atRate: buffer.format.sampleRate))
        }
    }
}
