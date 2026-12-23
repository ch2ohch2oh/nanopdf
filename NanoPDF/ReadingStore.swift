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
        var pinnedAt: Date?
    }

    static let shared = ReadingStore(defaults: .standard)
    let defaults: UserDefaults
    private let key = "readingPlaces"
    private let clearedKey = "recentFilesCleared"
    private let limit = 300

    func place(for url: URL) -> Place? { all()[url.standardizedFileURL.path] }

    /// Pins stay above reading history and survive Clear Menu.
    func recent(_ count: Int = .max) -> [(url: URL, place: Place)] {
        let cleared = defaults.object(forKey: clearedKey) as? Date ?? .distantPast
        let sorted = all().filter { $0.value.pinnedAt != nil || $0.value.date > cleared }
            .sorted { lhs, rhs in
                switch (lhs.value.pinnedAt, rhs.value.pinnedAt) {
                case let (a?, b?): return a > b
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.value.date > rhs.value.date
                }
            }
        return Array(sorted.lazy
            .filter { FileManager.default.fileExists(atPath: $0.key) }
            .map { (URL(fileURLWithPath: $0.key), $0.value) }
            .prefix(count))
    }

    func clearRecent() { defaults.set(Date(), forKey: clearedKey) }

    func togglePin(for url: URL) {
        var places = all()
        let path = url.standardizedFileURL.path
        guard var place = places[path] else { return }
        place.pinnedAt = place.pinnedAt == nil ? Date() : nil
        places[path] = place
        defaults.set(try? JSONEncoder().encode(places), forKey: key)
    }

    func save(_ place: Place, for url: URL) {
        var places = all()
        let path = url.standardizedFileURL.path
        var updated = place
        updated.pinnedAt = places[path]?.pinnedAt
        places[path] = updated
        if places.count > limit {
            for old in places.filter({ $0.value.pinnedAt == nil }).sorted(by: { $0.value.date < $1.value.date }).prefix(places.count - limit) {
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
