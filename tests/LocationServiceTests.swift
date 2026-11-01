import CoreLocation
import Foundation

@main
private struct LocationServiceTests {
    @MainActor
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocationStore(url: directory.appendingPathComponent("location.env"))
        let coordinate = CLLocationCoordinate2D(latitude: 1.29, longitude: 103.85)
        precondition(store.read().mode == .system && store.read().needsRefresh())
        precondition(LocationSettings(values: ["SOURCE": "manual"]).mode == .manual)
        precondition(LocationSettings(values: ["SOURCE": "ipwho.is", "LATITUDE": "39.96", "LONGITUDE": "-83"]).coordinate == nil)

        // Permission denial and provider failure leave the last trusted location untouched.
        try store.save(coordinate, mode: .system, now: Date().addingTimeInterval(-90_000))
        let original = store.read()
        let denied = LocationService(store: store) { allowPrompt in
            precondition(!allowPrompt)
            throw LocationError.denied
        }
        guard case .failed = await denied.refresh(allowPrompt: false) else { fatalError("Expected failure") }
        precondition(store.read() == original)

        // A successful refresh persists system mode, coordinates, timestamp and time zone.
        var requests = 0
        let success = LocationService(store: store) { _ in
            requests += 1
            return coordinate
        }
        let updated = await success.refresh(allowPrompt: true)
        precondition(updated == .updated && requests == 1)
        precondition(store.read().coordinate?.latitude == coordinate.latitude)
        precondition(!store.read().needsRefresh())
        precondition(store.read().needsRefresh(timeZone: "Europe/London"))
        precondition(store.read().needsRefresh(now: Date().addingTimeInterval(90_000)))
        let unchanged = await success.refresh(allowPrompt: false)
        precondition(unchanged == .unchanged && requests == 1)

        // Neither explicit manual mode nor IP mode should request system location.
        for mode in [LocationMode.manual, .ip] {
            try store.setMode(mode)
            let outcome = await success.refresh(allowPrompt: true, force: true)
            precondition(outcome == .unchanged && requests == 1)
        }

        // A pending result must not overwrite a newer selection (including manual coordinates).
        try store.setMode(.system)
        let superseded = LocationService(store: store) { _ in
            try store.save(CLLocationCoordinate2D(latitude: 31.23, longitude: 121.47), mode: .manual)
            return coordinate
        }
        let supersededResult = await superseded.refresh(allowPrompt: true, force: true)
        precondition(supersededResult == .unchanged)
        precondition(store.read().mode == .manual && store.read().coordinate?.latitude == 31.23)

        // A failed first request must not create a bogus location or opt into IP lookup.
        try FileManager.default.removeItem(at: store.url)
        _ = await denied.refresh(allowPrompt: false)
        precondition(!FileManager.default.fileExists(atPath: store.url.path))
        precondition(store.read().mode == .system && store.read().coordinate == nil)
        print("Location policy and persistence checks passed")
    }
}
