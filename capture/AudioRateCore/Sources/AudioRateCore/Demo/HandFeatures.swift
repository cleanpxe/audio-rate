import Accelerate
import Foundation

/// The four audio measurements the FR1201R inputs use, from one 10 s window. NaN = not found.
public struct HandMeasurements: Equatable {
    public var breathsPerMin: Double
    public var modulationDb: Double
    public var centroidHz: Double
    public var highBandDbfs: Double

    public init(breathsPerMin: Double, modulationDb: Double, centroidHz: Double, highBandDbfs: Double) {
        self.breathsPerMin = breathsPerMin
        self.modulationDb = modulationDb
        self.centroidHz = centroidHz
        self.highBandDbfs = highBandDbfs
    }
}

public enum HandFeaturesError: Error, Equatable {
    case unsupportedRate(Int)
    case wrongLength(Int)
}

/// A Double port of `features/hand.py::extract_window`, outputs 0 (breaths_per_min), 2 (modulation_db),
/// 3 (centroid_hz) and 5 (high_band_dbfs). Step by step:
///
/// - x = PCM16 / 32768, cut into 200 frames (50 ms each);
/// - per frame, the power of its 300–3000 Hz part: Python zeroes the other rFFT bins and inverts; by Parseval the
///   mean square of that inverse is 2/L² · Σ|X_k|² over the kept bins (all interior, so each counts twice). The kept
///   bins' DFT is a matrix product with a cached cos/sin table (the frame length 2400 or 800 has no vDSP FFT);
/// - level = 10·log10(max(power, 1e-12)); envelope = level − mean; autocorrelation at lags 0…151; the peaks in lags
///   20…150 (positive, > left neighbour, ≥ right neighbour); the first peak ≥ 0.85 × the strongest gives 1200 / lag;
/// - modulation = 90th − 10th percentile of the level (numpy's linear interpolation);
/// - Welch spectrum as scipy's default for nperseg 1024: periodic Hann, 512 overlap, each segment's mean removed,
///   density scaling, one-sided (bins 1…511 doubled), mean over segments. Centroid over 300–3000 Hz; high band =
///   10·log10(max(Σ psd[4000 ≤ f < 8000] · Δf, 1e-12)).
///
/// Band edges are tested on frequencies computed the way numpy's `rfftfreq` computes them (k · 1/(n · (1/rate))).
public enum HandFeatures {
    static let frameCount = 200
    static let welchLength = 1024
    static let welchHop = 512

    public static func extract(pcm: [Int16], sampleRate: Int) throws -> HandMeasurements {
        let plan: Plan
        switch sampleRate {
        case 48000: plan = plan48
        case 16000: plan = plan16
        default: throw HandFeaturesError.unsupportedRate(sampleRate)
        }
        guard pcm.count == 10 * sampleRate else { throw HandFeaturesError.wrongLength(pcm.count) }

        var x = [Double](repeating: 0, count: pcm.count)
        vDSP.convertElements(of: pcm, to: &x)
        vDSP.divide(x, 32768, result: &x)   // exact: a power of two

        let level = plan.frameLevels(x)
        let spectrum = plan.welch(x)
        return HandMeasurements(breathsPerMin: breathsPerMin(level: level),
                                modulationDb: percentile(level, 90) - percentile(level, 10),
                                centroidHz: spectrum.centroid, highBandDbfs: spectrum.highBand)
    }

    // MARK: - Breathing rate

    static func breathsPerMin(level: [Double]) -> Double {
        let n = level.count
        let mean = numpySum(level) / Double(n)
        let env = level.map { $0 - mean }
        var corr = [Double](repeating: 0, count: 152)
        for lag in 0..<152 {
            var s = 0.0
            for i in 0..<(n - lag) { s += env[i] * env[i + lag] }
            corr[lag] = s
        }
        guard corr[0] > 1e-9 else { return .nan }
        let peaks = (20...150).filter { corr[$0] > 0 && corr[$0] > corr[$0 - 1] && corr[$0] >= corr[$0 + 1] }
        guard let strongest = peaks.map({ corr[$0] }).max(),
              let lag = peaks.first(where: { corr[$0] >= 0.85 * strongest }) else { return .nan }
        return 1200 / Double(lag)
    }

    // MARK: - numpy mirrors

    /// `np.percentile(a, q)` with the default linear method, including numpy's two-sided lerp.
    static func percentile(_ a: [Double], _ q: Double) -> Double {
        let s = a.sorted()
        let virtual = Double(s.count - 1) * (q / 100)
        let lo = Int(virtual.rounded(.down))
        let hi = min(lo + 1, s.count - 1)
        let t = virtual - Double(lo)
        let (va, vb) = (s[lo], s[hi])
        let diff = vb - va
        return t >= 0.5 ? vb - diff * (1 - t) : va + diff * t
    }

    /// numpy's pairwise summation of a contiguous float64 array (blocks of 128, eight accumulators).
    static func numpySum(_ a: [Double]) -> Double {
        a.withUnsafeBufferPointer { pairwise($0.baseAddress!, $0.count) }
    }

    private static func pairwise(_ a: UnsafePointer<Double>, _ n: Int) -> Double {
        if n < 8 {
            var res = 0.0
            for i in 0..<n { res += a[i] }
            return res
        } else if n <= 128 {
            var r = (0..<8).map { a[$0] }
            var i = 8
            while i < n - (n % 8) {
                for j in 0..<8 { r[j] += a[i + j] }
                i += 8
            }
            var res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]))
            while i < n { res += a[i]; i += 1 }
            return res
        } else {
            var n2 = n / 2
            n2 -= n2 % 8
            return pairwise(a, n2) + pairwise(a + n2, n - n2)
        }
    }

    /// `np.fft.rfftfreq(n, 1 / rate)` bin k.
    static func rfftFreq(_ k: Int, n: Int, rate: Int) -> Double {
        Double(k) * (1.0 / (Double(n) * (1.0 / Double(rate))))
    }

    // MARK: - Cached per-rate plan

    private static let plan48 = Plan(rate: 48000)
    private static let plan16 = Plan(rate: 16000)

    final class Plan: @unchecked Sendable {   // immutable after init; the DFT setup is read-only during execution
        let rate: Int
        let frameLength: Int
        let bandBins: [Int]
        /// frameLength × (2 · bandBins.count), row-major: cos columns then sin columns.
        let twiddles: [Double]
        let hann: [Double]
        let welchScale: Double
        let welchBreathBins: [Int]
        let welchHighBins: [Int]
        let welchFreq: [Double]
        let dft: vDSP_DFT_SetupD

        init(rate: Int) {
            self.rate = rate
            frameLength = 10 * rate / HandFeatures.frameCount
            let L = frameLength
            bandBins = (0...(L / 2)).filter {
                let f = HandFeatures.rfftFreq($0, n: L, rate: rate)
                return !(f < 300 || f > 3000)
            }
            precondition(bandBins.allSatisfy { $0 > 0 && $0 < L / 2 }, "band bins must be interior for Parseval")
            let K = bandBins.count
            var tw = [Double](repeating: 0, count: L * 2 * K)
            for n in 0..<L {
                for (j, k) in bandBins.enumerated() {
                    let angle = 2 * Double.pi * Double((k * n) % L) / Double(L)
                    tw[n * 2 * K + j] = cos(angle)
                    tw[n * 2 * K + K + j] = sin(angle)
                }
            }
            twiddles = tw

            let N = HandFeatures.welchLength
            // scipy get_window('hann', N) (periodic): general_cosine on linspace(-pi, pi, N + 1), first N points.
            let step = 2 * Double.pi / Double(N)
            hann = (0..<N).map { 0.5 + 0.5 * cos(-Double.pi + Double($0) * step) }
            welchScale = 1.0 / (Double(rate) * hann.reduce(0) { $0 + $1 * $1 })
            let freq = (0...(N / 2)).map { HandFeatures.rfftFreq($0, n: N, rate: rate) }
            welchFreq = freq
            welchBreathBins = freq.indices.filter { freq[$0] >= 300 && freq[$0] <= 3000 }
            welchHighBins = freq.indices.filter { freq[$0] >= 4000 && freq[$0] < 8000 }
            dft = vDSP_DFT_zrop_CreateSetupD(nil, vDSP_Length(N), .FORWARD)!
        }

        deinit { vDSP_DFT_DestroySetupD(dft) }

        /// Per-frame level in dB (floor 1e-12) of the 300–3000 Hz part.
        func frameLevels(_ x: [Double]) -> [Double] {
            let M = HandFeatures.frameCount, L = frameLength, K = bandBins.count
            var spec = [Double](repeating: 0, count: M * 2 * K)
            x.withUnsafeBufferPointer { xp in
                twiddles.withUnsafeBufferPointer { tp in
                    spec.withUnsafeMutableBufferPointer { sp in
                        vDSP_mmulD(xp.baseAddress!, 1, tp.baseAddress!, 1, sp.baseAddress!, 1,
                                   vDSP_Length(M), vDSP_Length(2 * K), vDSP_Length(L))
                    }
                }
            }
            let scale = 2 / (Double(L) * Double(L))
            return (0..<M).map { i in
                var s = 0.0
                for j in 0..<(2 * K) { let v = spec[i * 2 * K + j]; s += v * v }
                return 10 * log10(max(s * scale, 1e-12))
            }
        }

        /// (centroid Hz, high band dBFS) from the Welch spectrum.
        func welch(_ x: [Double]) -> (centroid: Double, highBand: Double) {
            let N = HandFeatures.welchLength, H = HandFeatures.welchHop, half = N / 2
            let segments = (x.count - N) / H + 1
            // Σ over segments of |2·X_k|² for k = 0…half−1 (zrop output is twice the DFT), and of |2·X_half|².
            var acc = [Double](repeating: 0, count: half)
            var nyquist = 0.0
            var seg = [Double](repeating: 0, count: N)
            var ir = [Double](repeating: 0, count: half), ii = ir, or = ir, oi = ir, mags = ir
            x.withUnsafeBufferPointer { xp in
                for s in 0..<segments {
                    let slice = UnsafeBufferPointer(rebasing: xp[(s * H)..<(s * H + N)])
                    vDSP.add(-vDSP.mean(slice), slice, result: &seg)   // detrend 'constant'
                    vDSP.multiply(seg, hann, result: &seg)
                    // Even samples to ir, odd to ii: the split layout zrop expects.
                    seg.withUnsafeBytes { raw in
                        ir.withUnsafeMutableBufferPointer { r in
                            ii.withUnsafeMutableBufferPointer { i in
                                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                                vDSP_ctozD(raw.bindMemory(to: DSPDoubleComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                            }
                        }
                    }
                    vDSP_DFT_ExecuteD(dft, ir, ii, &or, &oi)
                    or.withUnsafeMutableBufferPointer { r in
                        oi.withUnsafeMutableBufferPointer { i in
                            var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                            vDSP_zvmagsD(&split, 1, &mags, 1, vDSP_Length(half))
                        }
                    }
                    // Bin 0 is packed: or[0] = 2·DC, oi[0] = 2·Nyquist (both real).
                    mags[0] = or[0] * or[0]
                    nyquist += oi[0] * oi[0]
                    vDSP.add(acc, mags, result: &acc)
                }
            }
            let perSegment = welchScale / (4 * Double(segments))
            var psd = acc.map { 2 * $0 * perSegment }   // one-sided: bins 1…half−1 doubled
            psd[0] = acc[0] * perSegment
            psd.append(nyquist * perSegment)
            var breathPower = 0.0, moment = 0.0
            for k in welchBreathBins { breathPower += psd[k]; moment += welchFreq[k] * psd[k] }
            let centroid = breathPower != 0 ? moment / breathPower : .nan
            let high = welchHighBins.reduce(0.0) { $0 + psd[$1] } * (welchFreq[1] - welchFreq[0])
            return (centroid, 10 * log10(max(high, 1e-12)))
        }
    }
}
