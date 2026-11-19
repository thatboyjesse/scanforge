import Foundation

/// How the web viewer lights a product. Same fields, ranges and presets as the bench
/// (web/app/scan/.../Bench.js) and viewer/viewer.js; stored in capture.json and the Mac's manifest.json.
struct Lighting: Codable, Equatable {
    /// "neutral" (soft studio) or "legacy" (bright room, stronger reflections).
    var environment: String
    /// Brightness, 0.3...2.5 here (the viewer accepts 0.2...3).
    var exposure: Double
    var shadowIntensity: Double
    var shadowSoftness: Double
    /// "neutral" (true colour), "agx" (soft highlights) or "aces" (punchy contrast).
    var toneMapping: String

    static let standard = Lighting(environment: "neutral", exposure: 1, shadowIntensity: 1, shadowSoftness: 0.8, toneMapping: "neutral")

    static let presets: [(name: String, lighting: Lighting)] = [
        ("Studio", .standard),
        ("Bright", Lighting(environment: "neutral", exposure: 1.35, shadowIntensity: 0.5, shadowSoftness: 1, toneMapping: "neutral")),
        ("Soft", Lighting(environment: "neutral", exposure: 1.1, shadowIntensity: 0.6, shadowSoftness: 1, toneMapping: "agx")),
        ("Contrast", Lighting(environment: "legacy", exposure: 1, shadowIntensity: 1, shadowSoftness: 0.3, toneMapping: "aces")),
        ("Showroom", Lighting(environment: "legacy", exposure: 1.15, shadowIntensity: 0.8, shadowSoftness: 0.6, toneMapping: "agx")),
    ]

    /// Two decimals, like the bench, so presets compare equal after a round trip.
    var rounded: Lighting {
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return Lighting(environment: environment, exposure: r(exposure), shadowIntensity: r(shadowIntensity),
                        shadowSoftness: r(shadowSoftness), toneMapping: toneMapping)
    }

    var json: String {
        (try? String(decoding: JSONEncoder().encode(self), as: UTF8.self)) ?? "{}"
    }
}
