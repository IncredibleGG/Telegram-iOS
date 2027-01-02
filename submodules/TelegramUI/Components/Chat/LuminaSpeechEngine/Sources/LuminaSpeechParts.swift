import Foundation

/// Long recordings are written in parts, one after the other: the library keeps its own copy of the audio it is given,
/// so an hour at once would need twice its samples. A part ends where it is quietest, so no word is cut.
public enum LuminaSpeechParts {
    public static func ranges(of samples: [Float], sampleRate: Int, longest: Double, search: Double = 30.0) -> [Range<Int>] {
        let longestCount = max(1, Int(longest * Double(sampleRate)))
        let searchCount = min(longestCount - 1, Int(search * Double(sampleRate)))
        var ranges: [Range<Int>] = []
        var start = 0
        while samples.count - start > longestCount {
            let end = start + longestCount
            let cut = LuminaSpeechParts.quietest(in: samples, from: end - searchCount, to: end, sampleRate: sampleRate)
            ranges.append(start ..< cut)
            start = cut
        }
        if start < samples.count {
            ranges.append(start ..< samples.count)
        }
        return ranges
    }

    /// How many samples of silence `part` needs before it: when it starts in the middle of a word, the library loses that
    /// word, or writes one that wasn't said, unless there is some. The same rule as in our Android and desktop apps.
    public static func leadingSilence(before part: ArraySlice<Float>, sampleRate: Int) -> Int {
        let startsWithSound = part.prefix(sampleRate * 20 / 1000).contains(where: { abs($0) >= 400.0 / 32768.0 })
        return startsWithSound ? sampleRate * 160 / 1000 : 0
    }

    /// `part` after that much silence. A whole recording that needs none isn't copied: ten minutes of it are 40 MB.
    public static func samples(of part: ArraySlice<Float>, after silence: Int) -> [Float] {
        return silence == 0 ? Array(part) : [Float](repeating: 0.0, count: silence) + part
    }

    /// The middle of the quietest half second; always after `from` and not after `to`.
    private static func quietest(in samples: [Float], from: Int, to: Int, sampleRate: Int) -> Int {
        let frame = max(1, sampleRate / 20)
        var energies: [Float] = []
        var offset = from
        while offset + frame <= to {
            var energy: Float = 0.0
            for index in offset ..< offset + frame {
                energy += samples[index] * samples[index]
            }
            energies.append(energy)
            offset += frame
        }
        let width = 10
        guard energies.count >= width else {
            return to
        }
        var sum = energies[0 ..< width].reduce(0.0, +)
        var lowest = sum
        var best = 0
        for index in 1 ..< energies.count - width + 1 {
            // From the energies, not from the last sum: a running sum of floats drifts, and after a loud stretch it
            // would hide how quiet it has become.
            sum = energies[index ..< index + width].reduce(0.0, +)
            if sum < lowest {
                lowest = sum
                best = index
            }
        }
        return from + (best + width / 2) * frame
    }
}
