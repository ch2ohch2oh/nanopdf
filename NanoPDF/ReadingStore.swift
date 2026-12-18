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
    private let limit = 300

    func place(for url: URL) -> Place? { all()[url.standardizedFileURL.path] }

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
