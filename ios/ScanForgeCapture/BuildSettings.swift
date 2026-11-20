import Foundation

/// What can be changed before an iPhone build. Detail isn't one of them: iOS only offers Apple's
/// `.reduced` detail on device (more detail means Send photos to Mac).
struct BuildSettings: Codable, Equatable {
    /// 0 = off ... 1 = strong unsharp mask on the colour texture after the build (TextureSharpener).
    var sharpness: Double = 0
    /// PhotogrammetrySession featureSensitivity .high: finds more detail in plain, black or shiny products.
    var hardProduct = false
    /// sampleOrdering .sequential: photos were taken in order around the product (guided capture).
    var photosInOrder = false
    /// isObjectMaskingEnabled: separate the product from its surroundings. Off keeps the surface.
    var removeBackground = true

    static let standard = BuildSettings()

    var summary: String {
        var parts = [sharpness == 0 ? "no sharpening" : "sharpness \(Int((sharpness * 100).rounded()))%"]
        if hardProduct { parts.append("hard product") }
        if photosInOrder { parts.append("photos in order") }
        if !removeBackground { parts.append("background kept") }
        return parts.joined(separator: ", ")
    }
}

struct BuildPreset: Codable, Identifiable, Equatable {
    var name: String
    var settings: BuildSettings
    var builtIn = false
    var id: String { name }
}

/// Built-in starting points plus the user's own, saved on the phone.
enum BuildPresets {
    static let builtIn: [BuildPreset] = [
        BuildPreset(name: "Standard", settings: .standard, builtIn: true),
        BuildPreset(name: "Crisp", settings: BuildSettings(sharpness: 0.5), builtIn: true),
        BuildPreset(name: "Hard product", settings: BuildSettings(hardProduct: true, photosInOrder: true), builtIn: true),
        BuildPreset(name: "Hard + crisp", settings: BuildSettings(sharpness: 0.5, hardProduct: true, photosInOrder: true), builtIn: true),
    ]

    private static let savedKey = "buildPresets"
    private static let lastKey = "lastBuildSettings"

    static var saved: [BuildPreset] {
        get {
            guard let data = UserDefaults.standard.data(forKey: savedKey) else { return [] }
            return (try? JSONDecoder().decode([BuildPreset].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: savedKey) }
    }

    static var all: [BuildPreset] { builtIn + saved }

    static func save(_ name: String, _ settings: BuildSettings) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !builtIn.contains(where: { $0.name == name }) else { return }
        saved = saved.filter { $0.name != name } + [BuildPreset(name: name, settings: settings)]
    }

    static func delete(_ name: String) {
        saved = saved.filter { $0.name != name }
    }

    /// Name of the preset these settings match, if any.
    static func name(for settings: BuildSettings) -> String? {
        all.first { $0.settings == settings }?.name
    }

    /// The settings of the last build, offered again next time.
    static var lastUsed: BuildSettings {
        get {
            guard let data = UserDefaults.standard.data(forKey: lastKey) else { return .standard }
            return (try? JSONDecoder().decode(BuildSettings.self, from: data)) ?? .standard
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: lastKey) }
    }
}

/// One iPhone build attempt, kept in capture.json (`builds`) so settings can be compared later.
struct BuildRecord: Codable, Identifiable {
    var date: Date
    var settings: BuildSettings
    var preset: String?
    /// "completed" or "failed".
    var result: String
    var seconds: Int
    var bytes: Int?
    var photos: Int
    var thermal: String
    var error: String?
    /// +1 good, -1 bad, set from the model's ⋯ menu after looking at it.
    var rating: Int?

    var id: Date { date }
}
