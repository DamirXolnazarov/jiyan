// Prototype: listens to the mic and prints a line on each double clap.
// A clap = short loud burst well above the running noise floor, then quiet.
// Double clap = two bursts 0.15s-0.7s apart.
import AVFoundation

final class ClapDetector {
    var onDoubleClap: (() -> Void)?
    private var floor: Float = 0.01          // running noise floor (RMS)
    private var lastClap: TimeInterval = 0
    private var lastPeak: TimeInterval = 0   // refractory so one clap isn't counted twice
    private let engine = AVAudioEngine()

    func start() throws {
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 512, format: fmt) { [weak self] buf, _ in
            self?.process(buf)
        }
        try engine.start()
    }

    private func process(_ buf: AVAudioPCMBuffer) {
        guard let ch = buf.floatChannelData?[0] else { return }
        let n = Int(buf.frameLength)
        var sum: Float = 0, peak: Float = 0
        for i in 0..<n { let s = ch[i]; sum += s * s; peak = max(peak, abs(s)) }
        let rms = (sum / Float(n)).squareRoot()
        let now = Date().timeIntervalSince1970
        let isClap = rms > max(floor * 6, 0.05) && peak > 0.25 && now - lastPeak > 0.08
        if isClap {
            lastPeak = now
            let gap = now - lastClap
            if gap > 0.15 && gap < 0.7 { lastClap = 0; onDoubleClap?() } else { lastClap = now }
        } else {
            floor = floor * 0.995 + rms * 0.005
        }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let d = ClapDetector()
d.onDoubleClap = { print("👏👏 double clap", Date()) }
AVCaptureDevice.requestAccess(for: .audio) { ok in
    guard ok else { print("mic denied"); exit(1) }
    do { try d.start(); print("listening… clap twice (ctrl-c to quit)") } catch { print(error); exit(1) }
}
RunLoop.main.run()
