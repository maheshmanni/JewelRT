import simd

enum MaterialType: Int, Identifiable {
    case gold       = 0
    case silver     = 1
    case roseGold   = 2
    case whiteStone = 3   // diamond / white topaz
    case greenStone = 4   // emerald

    var id: Int { rawValue }

    // Grouped for the UI
    static let metalCases: [MaterialType] = [.gold, .silver, .roseGold]
    static let stoneCases: [MaterialType] = [.whiteStone, .greenStone]

    var displayName: String {
        switch self {
        case .gold:       return "Gold"
        case .silver:     return "Silver"
        case .roseGold:   return "Rose Gold"
        case .whiteStone: return "White Stone"
        case .greenStone: return "Green Stone"
        }
    }

    var isStone: Bool {
        switch self {
        case .whiteStone, .greenStone: return true
        default: return false
        }
    }

    // ── Base colour (linear sRGB) ────────────────────────────────────────────
    var baseColor: SIMD3<Float> {
        switch self {
        case .gold:       return SIMD3(1.000, 0.766, 0.336)
        case .silver:     return SIMD3(0.972, 0.960, 0.915)
        case .roseGold:   return SIMD3(0.910, 0.510, 0.390)
        case .whiteStone: return SIMD3(0.980, 0.980, 0.996)  // near-colourless → minimal absorption → dispersion dominates
        case .greenStone: return SIMD3(0.012, 0.940, 0.035)  // emerald: near-opaque to red/blue, highly transparent to green (84% green ratio)
        }
    }

    // 1.0 for metals; 0.0 for dielectric stones
    var metallic: Float {
        switch self {
        case .whiteStone, .greenStone: return 0.0
        default: return 1.0
        }
    }

    // ── Micro-surface roughness ──────────────────────────────────────────────
    var roughness: Float {
        switch self {
        case .gold:       return 0.18
        case .silver:     return 0.08
        case .roseGold:   return 0.15
        case .whiteStone: return 0.02   // gem-quality diamond polish — near-mirror
        case .greenStone: return 0.04   // polished emerald — very tight highlights
        }
    }

    // ── IOR — metals use approximate κ for informational F0 reference;
    //         stones use the real refractive index to derive dielectric F0.
    var ior: Float {
        switch self {
        case .gold:       return 0.47
        case .silver:     return 0.18
        case .roseGold:   return 0.42
        case .whiteStone: return 2.42   // diamond → F0 ≈ 0.172
        case .greenStone: return 1.58   // emerald  → F0 ≈ 0.050
        }
    }

    // ── Clearcoat (thin dielectric layer, IOR 1.5) ───────────────────────────
    var clearcoat: Float {
        switch self {
        case .gold:       return 0.30
        case .silver:     return 0.20
        case .roseGold:   return 0.35
        case .whiteStone: return 0.0    // stone's own high F0 provides the highlight
        case .greenStone: return 0.0
        }
    }

    var clearcoatRoughness: Float { 0.04 }
}
