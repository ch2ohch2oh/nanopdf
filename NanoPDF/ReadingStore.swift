import Foundation

/// Remembers where the reader left off in each file.
struct ReadingStore {
    struct Place: Codable, Equatable {
        var page: Int
        var pageCount: Int
        /// Top-left corner of the view, in page coordinates.
        var x: Double?
        var y: Double?
        var fit: String?
        var scale: Double?
        var twoPages: Bool?
        var date = Date()
    }

    static let shared = ReadingStore(defaults: .standard)
    let defaults: UserDefaults
    private let key = "readingPlaces"
    private let clearedKey = "recentFilesCleared"
    private let limit = 300

    func place(for url: URL) -> Place? { all()[url.standardizedFileURL.path] }

    /// The files read most recently, newest first. macOS keeps a list too, but empties it whenever an app
    /// without a developer certificate is updated.
    func recent(_ count: Int) -> [(url: URL, place: Place)] {
        let cleared = defaults.object(forKey: clearedKey) as? Date ?? .distantPast
        return Array(all().lazy.filter { $0.value.date > cleared }
            .sorted { $0.value.date > $1.value.date }.lazy
            .filter { FileManager.default.fileExists(atPath: $0.key) }
            .map { (URL(fileURLWithPath: $0.key), $0.value) }
            .prefix(count))
    }

    /// Empties the recent files, but still remembers the place in each.
    func clearRecent() { defaults.set(Date(), forKey: clearedKey) }

    func save(_ place: Place, for url: URL) {
        var places = all()
        places[url.standardizedFileURL.path] = place
        if places.count > limit {
            for old in places.sorted(by: { $0.value.date < $1.value.date }).prefix(places.count - limit) {
                places[old.key] = nil
            }
        }
        defaults.set(try? JSONEncoder().encode(places), forKey: key)
    }

    private func all() -> [String: Place] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Place].self, from: data)) ?? [:]
    }
}
