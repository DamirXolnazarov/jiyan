// Prototype: listens to the mic and prints a line on each double clap.
// A clap = short loud burst well above the running noise floor, then quiet.
// Double clap = two bursts 0.15s-0.7s apart.
import AVFoundation
import Accelerate

final class ClapDetector {
    var onDoubleClap: (() -> Void)?
    var onLevel: ((Float) -> Void)?
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?   // raw mic buffers, used by the voice recorder
    var wantSpectrum = false       // the FFT only runs while the window is visible: near-zero CPU when idle
    var onSpectrum: (([Float]) -> Void)?   // 32 log-spaced bands, 0...1 (dB-scaled)
    private let fftN = 1024, bandCount = 32
    private lazy var fftSetup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private lazy var hann: [Float] = (0..<fftN).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(fftN - 1)) }
    private var acc: [Float] = []
    private var sampleRate: Float = 48000
    private var floor: Float = 0.01          // running noise floor (RMS)
    private var lastClap: TimeInterval = 0
    private var lastPeak: TimeInterval = 0   // refractory so one clap isn't counted twice
    private let engine = AVAudioEngine()

    func start() throws {
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        sampleRate = Float(fmt.sampleRate)
        input.installTap(onBus: 0, bufferSize: 512, format: fmt) { [weak self] buf, _ in
            self?.process(buf)
        }
        try engine.start()
    }

    private func process(_ buf: AVAudioPCMBuffer) {
        onBuffer?(buf)
        guard let ch = buf.floatChannelData?[0] else { return }
        let n = Int(buf.frameLength)
        var sum: Float = 0, peak: Float = 0
        for i in 0..<n { let s = ch[i]; sum += s * s; peak = max(peak, abs(s)) }
        let rms = (sum / Float(n)).squareRoot()
        let now = Date().timeIntervalSince1970
        if wantSpectrum { onLevel?(min(1, rms * 12)) }
        if wantSpectrum { acc.append(contentsOf: UnsafeBufferPointer(start: ch, count: n)) } else if !acc.isEmpty { acc.removeAll() }
        if wantSpectrum, acc.count >= fftN { onSpectrum?(spectrum(Array(acc.suffix(fftN)))); acc = Array(acc.suffix(fftN / 2)) }
        let isClap = rms > max(floor * 10, 0.09) && peak > 0.45 && now - lastPeak > 0.1   // strict: keyboard and voice must not count
        if isClap {
            lastPeak = now
            let gap = now - lastClap
            if gap > 0.18 && gap < 0.6 { lastClap = 0; onDoubleClap?() } else { lastClap = now }
        } else {
            floor = floor * 0.995 + rms * 0.005
        }
    }

    private func spectrum(_ x: [Float]) -> [Float] {
        var w = [Float](repeating: 0, count: fftN)
        vDSP_vmul(x, 1, hann, 1, &w, 1, vDSP_Length(fftN))
        var re = [Float](repeating: 0, count: fftN / 2), im = [Float](repeating: 0, count: fftN / 2)
        var mags = [Float](repeating: 0, count: fftN / 2)
        re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
            var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            w.withUnsafeBufferPointer { wp in
                wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftN / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftN / 2)) }
            }
            vDSP_fft_zrip(fftSetup, &split, 1, 10, FFTDirection(FFT_FORWARD))
            vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(fftN / 2))
        } }
        let binHz = sampleRate / Float(fftN)
        let lo: Float = 70, hi: Float = 7000
        return (0..<bandCount).map { b in
            let f0 = lo * pow(hi / lo, Float(b) / Float(bandCount)), f1 = lo * pow(hi / lo, Float(b + 1) / Float(bandCount))
            let i0 = max(1, Int(f0 / binHz)), i1 = min(fftN / 2 - 1, max(i0, Int(f1 / binHz)))
            let peak = mags[i0...i1].max() ?? 0 / 1
            let db = 20 * log10(peak / Float(fftN) * 4 + 1e-7)     // full-scale sine ≈ 0 dB
            return max(0, min(1, (db + 62) / 40))
        }
    }

    private(set) var paused = false
    /// Mute: really stop the audio engine so the macOS microphone indicator goes off.
    func pause() { paused = true; engine.pause() }
    func resume() { paused = false; try? engine.start() }
}
