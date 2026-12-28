import Accelerate
import AVFoundation

enum Inspector {
    enum Verdict: Codable, Equatable {
        case fine
        case inflated(Int)
        case lossy(Int)
        case padded
        case unclear

        var isSuspect: Bool { self != .fine && self != .unclear }

        var text: String {
            switch self {
            case .fine: "Nothing suspicious found"
            case .inflated(let hertz): "Likely inflated: nothing above \(Track.kHz(hertz))"
            case .lossy(let hertz): "Likely made from a lossy file: stops at \(Track.kHz(hertz))"
            case .padded: "Really 16-bit, saved as 24-bit"
            case .unclear: "Too quiet or short to tell"
            }
        }
    }

    private static let size = 8192
    private static let windows = 200

    @concurrent static func check(_ url: URL) async throws -> Verdict {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        let length = Int(file.length)
        guard length > size * 20, rate >= 44100, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(size)),
              let setup = vDSP_DFT_zrop_CreateSetupD(nil, vDSP_Length(size), .FORWARD) else { return .unclear }
        defer { vDSP_DFT_DestroySetupD(setup) }

        let half = size / 2
        let channels = Int(file.processingFormat.channelCount)
        let window = vDSP.window(ofType: Double.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        var power = [[Double]](repeating: [Double](repeating: 0, count: half), count: channels)
        var usedBits: Int32 = 0
        var (even, odd) = ([Double](repeating: 0, count: half), [Double](repeating: 0, count: half))
        var (real, imaginary) = (even, odd)
        let step = max(1, length / size / windows)
        var measured = 0
        // Jumping to a position crashes on some FLAC files, so this reads straight through.
        for index in 0..<length / size {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(size))
            guard buffer.frameLength == size else { break }
            guard index % step == 0, let samples = buffer.int32ChannelData else { continue }
            measured += 1
            for channel in 0..<channels {
                let samples = samples[channel]
                for position in 0..<half {
                    let (first, second) = (samples[position * 2], samples[position * 2 + 1])
                    usedBits |= first | second
                    even[position] = Double(first) / 2_147_483_648 * window[position * 2]
                    odd[position] = Double(second) / 2_147_483_648 * window[position * 2 + 1]
                }
                vDSP_DFT_ExecuteD(setup, even, odd, &real, &imaginary)
                for bin in 1..<half { power[channel][bin] += real[bin] * real[bin] + imaginary[bin] * imaginary[bin] }
            }
        }

        // A silent channel would lower the average, and the thresholds with it.
        let heard = power.filter { $0.contains { $0 > 0 } }
        guard measured > 0, !heard.isEmpty else { return .unclear }
        let average = (0..<half).map { bin in heard.reduce(0) { $0 + $1[bin] } / Double(heard.count) }
        let scale = pow(2 / Double(size), 2) / Double(measured)
        let bands = (0..<Int(rate / 2 / 250)).map { band -> Double in
            let bins = max(1, Int(Double(band) * 250 / rate * Double(size)))..<min(half, Int(Double(band + 1) * 250 / rate * Double(size)) + 1)
            return 10 * log10(average[bins].reduce(0, +) / Double(bins.count) * scale + 1e-30)
        }
        let verdict = judge(bands, rate: Int(rate))
        let bits = Int(file.fileFormat.streamDescription.pointee.mBitsPerChannel)
        let isDeep = bits > 16 || [3, 4].contains(file.fileFormat.streamDescription.pointee.mFormatFlags)
        if verdict == .fine, isDeep, usedBits != 0, usedBits & 0xFFFF == 0 { return .padded }
        return verdict
    }

    static func judge(_ bands: [Double], rate: Int) -> Verdict {
        guard bands.count >= 80, (bands[..<40].max() ?? -300) > -90 else { return .unclear }
        func level(_ range: Range<Int>) -> Double {
            let part = bands[range.clamped(to: 0..<bands.count)]
            return part.reduce(0, +) / Double(max(part.count, 1))
        }
        let falls = (56..<min(bands.count - 3, 99)).map { band in (band: band, drop: level(band - 3..<band - 1) - level(band + 1..<band + 3)) }
        if let steepest = falls.max(by: { $0.drop < $1.drop }) {
            let staysLow = (bands[(steepest.band + 2)...].max() ?? 0) < level(steepest.band - 3..<steepest.band - 1) - 15
            if steepest.band * 250 <= 19750, steepest.drop > 20, staysLow { return .lossy(steepest.band * 250) }
            if rate > 48000, steepest.band * 250 >= 19750, steepest.drop > 30, staysLow { return .inflated(steepest.band * 250) }
        }
        // Real recordings always carry some noise up here. Rough converters leak a little up to 28 kHz.
        if rate > 48000, bands.count > 160, bands[120...].sorted()[(bands.count - 120) / 2] < -150 {
            let top = (80..<120).first { bands[$0..<$0 + 4].max()! < -140 } ?? 120
            return .inflated(top * 250)
        }
        return .fine
    }
}
