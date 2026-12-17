import Foundation

/// Estimates the remote server's fit, never the tablet's. This mirrors Android's
/// ranking heuristic. Scores are for comparison, not measured synthesis rates.
public struct ServerFit: Sendable {
    public let score: Int
    public let label: String
    public let sizeMB: Int
    public let estimatedSize: Bool
    public let release: String?
    public let estimatedRelease: Bool

    init(id: String, name: String, backend: String, memoryMB: Int?, sizeMB: Int?, release: String?) {
        let id = id.lowercased()
        let key = id + " " + name.lowercased()
        let device = backend.lowercased().split(separator: ":").first.map(String.init) ?? ""
        let gpu = ["cuda", "metal", "mps", "mlx", "rocm", "vulkan"].contains(device)
        let budget = memoryMB ?? (["metal", "mps", "mlx"].contains(device) ? 16384 : gpu ? 12288 : 8192)
        self.sizeMB = sizeMB ?? Self.estimatedMB(id: id, key: key)
        estimatedSize = sizeMB == nil
        self.release = release ?? Self.familyRelease(id)
        estimatedRelease = release == nil
        let ratio = (Double(self.sizeMB) * 1.28 + 180) / Double(max(1024, budget))
        if (key.contains("rk3588") || key.contains("rknn")) && !device.contains("rk3588") && !device.contains("rknn") {
            score = 15
            label = "NPU only"
        } else if ["vocos_mel_24khz", "auk_vae_f32"].contains(id) {
            score = 58
            label = "Vocoder"
        } else if ratio > 1.05 {
            score = Int(max(12, 34 - (ratio - 1.05) * 22))
            label = "Low memory"
        } else {
            let tiers = [95, 220, 550, 950, 1650, 2600, 4600, 7200]
            let scores = gpu ? [98,95,91,88,83,79,73,63,54] : [92,87,78,71,61,52,39,39,39]
            let size = self.sizeMB
            var raw = Double(scores[tiers.firstIndex { size <= $0 } ?? tiers.count])
            if ["phonon_31m", "gradium/phonon-31m-en", "turbo", "flash", "nano"].contains(where: id.contains) { raw += 1.5 }
            if ["q8", "q4", "q3", "q2", "iq3", "ptq"].contains(where: id.contains) { raw += gpu ? 1.5 : 2.5 }
            if ratio > 0.78 { raw -= (ratio - 0.78) * 65 + 8 }
            else if ratio > 0.55 { raw -= (ratio - 0.55) * 32 }
            score = min(99, max(18, Int(raw.rounded(.toNearestOrEven))))
            switch score {
            case 93...: label = "Instant"
            case 84...: label = "Fast"
            case 75...: label = "Smooth"
            case 62...: label = "Good"
            case 42...: label = "Heavy"
            default: label = "Low memory"
            }
        }
    }

    private static func estimatedMB(id: String, key: String) -> Int {
        if id == "naklecha/caramel-2" { return 2280 }
        let params: Double
        if let match = key.firstMatch(of: #/(?:^|[^a-z0-9])([0-9]{1,4}(?:[._][0-9]{1,2})?)([bmk])(?![a-z0-9])/#),
           let value = Double(match.1.replacingOccurrences(of: "_", with: ".")) {
            params = value * (match.2 == "b" ? 1000 : match.2 == "k" ? 0.001 : 1)
        } else {
            let defaults: [(String, Double)] = [
                ("sanotts", 2), ("kokoro", 82), ("magpie", 357), ("kitten_tts", 42),
                ("pocket_tts", 100), ("piper_", 36), ("mms-tts", 36), ("xtts_v2", 470),
                ("fish_drama3_small", 900), ("fish_drama3", 2800), ("minimax_h3", 2800),
                ("fish_audio_s2", 1100), ("voxcpm2", 1100), ("moss_tts", 1100), ("zonos2", 1100)
            ]
            params = defaults.first { id.contains($0.0) }?.1 ?? 550
        }
        let precision = [("iq3",0.48), ("q2_",0.48), ("q3_",0.48), ("q4",0.65), ("ptq",0.65),
                         ("q8",1.12), ("f16",2.05), ("f32",3.95), ("fp32",3.95)]
        let bpp = precision.first { key.contains($0.0) }?.1 ?? 2.15
        return Int((params * bpp + (params < 120 ? 28 : 95)).rounded())
    }

    // Android catalog family estimates. Prefer explicit package metadata and
    // leave unknown models undated rather than assigning a default release.
    private static func familyRelease(_ id: String) -> String? {
        let dates: [(String, [String])] = [
            ("Dec 2026", ["naklecha/caramel-2"]),
            ("Jul 2026", ["vietneu_tts_v3", "vieneu_v3"]),
            ("May 2026", ["lfm3_audio"]),
            ("Apr 2026", ["fish_drama3", "irodori_tts_v4", "kitten_tts2", "kitten_tts_2", "minimax_h3"]),
            ("Mar 2026", ["voxtral_", "voxcpm2", "ming3_", "ming_3_0", "dots_tts"]),
            ("Feb 2026", ["audio8_tts", "confucius4_tts", "firered", "index_tts2_5", "kugelaudio", "miotts", "omnivoice", "pocket_tts_small", "supertonic_3", "voxmel_tts", "zonos3"]),
            ("Jan 2026", ["auk_", "fish_audio_s2", "inflect_micro", "kale_tts", "libra_tts", "moss_tts", "plapre_3", "qwen3_tts", "soprano_1_1", "sopro_v2"]),
            ("Dec 2025", ["cosyvoice3", "gigaedge_tts", "irodori_tts_500m", "irodori_tts_600m", "m5_tts", "pocket_tts"]),
            ("Nov 2025", ["phonon_31m", "phonon_40m", "gradium/phonon", "dramabox", "echo_tts", "habibi_", "lfm2_audio", "neutts_2e", "voicetut_tts"]),
            ("Oct 2025", ["maya1", "reverb_tts", "sanotts_", "vevo2"]),
            ("Sep 2025", ["chatterbox_turbo", "index_tts2", "tiny_voca", "vibevoice", "voxcpm1"]),
            ("Aug 2025", ["kitten_tts_mini", "zipvoice", "zonos2"]),
            ("Jul 2025", ["breeze_tts_2", "higgs_audio"]),
            ("Jun 2025", ["magpie_tts"]),
            ("May 2025", ["chatterbox", "glm_tts"]),
            ("Apr 2025", ["outetts"]),
            ("Mar 2025", ["orpheus"]),
            ("Jan 2025", ["kokoro"]),
            ("Nov 2023", ["xtts"]),
            ("Sep 2023", ["piper_"]),
            ("Jun 2023", ["vocos_mel_24khz"]),
            ("May 2023", ["mms-tts"]),
        ]
        return dates.first { $0.1.contains(where: id.contains) }?.0
    }
}
