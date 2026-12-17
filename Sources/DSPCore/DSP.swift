import Foundation

public enum DSP {
    public static let coefficientScale = 4_194_304.0
    public static let rates: [(code: Int32, hz: Double)] = [(4, 44100), (5, 48000), (6, 96000), (7, 192000), (8, 384000)]

    public static func rbj(_ b: Band, fs: Double) -> [Double] {
        let a = pow(10, b.gain / 40), w0 = 2 * Double.pi * b.freq / fs
        let cw = cos(w0), sw = sin(w0), al = sw / (2 * b.q)
        switch b.type {
        case .peak:
            return [1 + al * a, -2 * cw, 1 - al * a, 1 + al / a, -2 * cw, 1 - al / a]
        case .lowShelf:
            let t = shelfTerm(a, sw, b.q)
            return [a * ((a + 1) - (a - 1) * cw + t), 2 * a * ((a - 1) - (a + 1) * cw), a * ((a + 1) - (a - 1) * cw - t),
                    (a + 1) + (a - 1) * cw + t, -2 * ((a - 1) + (a + 1) * cw), (a + 1) + (a - 1) * cw - t]
        case .highShelf:
            let t = shelfTerm(a, sw, b.q)
            return [a * ((a + 1) + (a - 1) * cw + t), -2 * a * ((a - 1) + (a + 1) * cw), a * ((a + 1) + (a - 1) * cw - t),
                    (a + 1) - (a - 1) * cw + t, 2 * ((a - 1) - (a + 1) * cw), (a + 1) - (a - 1) * cw - t]
        }
    }

    private static func shelfTerm(_ a: Double, _ sw: Double, _ q: Double) -> Double {
        2 * sqrt(a) * (sw / 2) * sqrt((a + 1 / a) * (1 / q - 1) + 2)
    }

    public static func coefficients(_ b: Band, fs: Double) -> [Int32] {
        let c = rbj(b, fs: fs), a0 = c[3]
        return [c[0], c[1], c[2], -c[4], -c[5]].map { Int32(($0 / a0 * coefficientScale).rounded()) }
    }

    public static func magnitude(_ b: Band, at f: Double) -> Double {
        let c = rbj(b, fs: 48000), w = 2 * Double.pi * f / 48000
        let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
        let nr = c[0] + c[1] * c1 + c[2] * c2, ni = -(c[1] * s1 + c[2] * s2)
        let dr = c[3] + c[4] * c1 + c[5] * c2, di = -(c[4] * s1 + c[5] * s2)
        return 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di))
    }

    public static func response(_ bands: [Band], at f: Double) -> Double {
        bands.reduce(0) { $1.gain == 0 ? $0 : $0 + magnitude($1, at: f) }
    }

    public static func peak(_ bands: [Band]) -> (db: Double, freq: Double) {
        var best = (db: -Double.infinity, freq: 0.0)
        for i in 0...240 {
            let f = 20 * pow(1000, Double(i) / 240)
            let v = response(bands, at: f)
            if v > best.db { best = (v, f) }
        }
        return best
    }

    public static func truePeak(_ bands: [Band]) -> Double {
        (0...4000).map { response(bands, at: 20 * pow(1000, Double($0) / 4000)) }.max() ?? 0
    }

    public static let margin = 1.0

    public static func storedResponse(_ bands: [Band], at f: Double, fs: Double) -> Double {
        let w = 2 * Double.pi * f / fs
        let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
        return bands.reduce(0) { sum, b in
            guard b.gain != 0 else { return sum }
            let c = coefficients(b, fs: fs).map { Double($0) / coefficientScale }
            let nr = c[0] + c[1] * c1 + c[2] * c2, ni = -(c[1] * s1 + c[2] * s2)
            let dr = 1 - c[3] * c1 - c[4] * c2, di = c[3] * s1 + c[4] * s2
            return sum + 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di))
        }
    }

    public static func storedPeak(_ bands: [Band]) -> Double {
        rates.map { rate in
            let top = min(20000, rate.hz / 2)
            return (0...4000).map { storedResponse(bands, at: 20 * pow(top / 20, Double($0) / 4000), fs: rate.hz) }.max() ?? 0
        }.max() ?? 0
    }

    public static func preamp(_ bands: [Band]) -> Double {
        guard bands.contains(where: { $0.gain != 0 }) else { return 0 }
        return headroom(max(0, storedPeak(bands)) + margin)
    }

    public static func headroom(_ peak: Double) -> Double {
        guard peak > 0 else { return 0 }
        return -(peak * 10 - 1e-9).rounded(.up) / 10
    }
}
