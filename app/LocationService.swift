import CoreLocation
import Foundation

enum LocationMode: String {
    case system, manual, ip
}

/// Shared with the background script. IP results are never saved as trusted coordinates.
struct LocationSettings: Equatable {
    var values: [String: String]

    var mode: LocationMode {
        if let raw = values["MODE"], !raw.isEmpty { return LocationMode(rawValue: raw) ?? .system }
        return values["SOURCE"] == "manual" ? .manual : .system
    }

    var coordinate: CLLocationCoordinate2D? {
        guard ["manual", "corelocation"].contains(values["SOURCE"] ?? ""),
              let latitude = values["LATITUDE"].flatMap(Double.init),
              let longitude = values["LONGITUDE"].flatMap(Double.init) else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }

    func needsRefresh(now: Date = Date(), timeZone: String = TimeZone.current.identifier) -> Bool {
        guard mode == .system else { return false }
        guard coordinate != nil, values["SOURCE"] == "corelocation",
              values["UPDATED_TZ"] == timeZone,
              let timestamp = values["UPDATED_AT"].flatMap(Double.init) else { return true }
        let age = now.timeIntervalSince1970 - timestamp
        return !age.isFinite || age < 0 || age >= 24 * 60 * 60
    }
}

struct LocationStore {
    let url: URL

    func read() -> LocationSettings {
        let content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var values: [String: String] = [:]
        for line in content.split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        return LocationSettings(values: values)
    }

    func write(_ settings: LocationSettings) throws {
        let keys = ["MODE", "LATITUDE", "LONGITUDE", "SOURCE", "UPDATED_AT", "UPDATED_TZ"]
        let content = keys.compactMap { key in settings.values[key].map { "\(key)=\($0)\n" } }.joined()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    func setMode(_ mode: LocationMode) throws {
        var settings = read()
        settings.values["MODE"] = mode.rawValue
        try write(settings)
    }

    func save(_ coordinate: CLLocationCoordinate2D, mode: LocationMode, now: Date = Date()) throws {
        guard CLLocationCoordinate2DIsValid(coordinate) else { throw LocationError.unavailable }
        try write(LocationSettings(values: [
            "MODE": mode.rawValue,
            "LATITUDE": String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), coordinate.latitude),
            "LONGITUDE": String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), coordinate.longitude),
            "SOURCE": mode == .manual ? "manual" : "corelocation",
            "UPDATED_AT": String(now.timeIntervalSince1970),
            "UPDATED_TZ": TimeZone.current.identifier
        ]))
    }
}

enum LocationError: LocalizedError {
    case denied, unavailable, permissionRequired

    var errorDescription: String? {
        switch self {
        case .denied: return "没有定位权限，请在“系统设置 › 隐私与安全性 › 定位服务”中允许 Lakelight"
        case .unavailable: return "暂时无法获取当前位置"
        case .permissionRequired: return "请打开 Lakelight 授予定位权限"
        }
    }
}

@MainActor
final class LocationFetcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocationCoordinate2D, Error>?
    private var timeout: Task<Void, Never>?
    private var allowPrompt = false
    private var receivedAuthorization = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func request(allowPrompt: Bool) async throws -> CLLocationCoordinate2D {
        guard continuation == nil else { throw LocationError.unavailable }
        self.allowPrompt = allowPrompt
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            timeout = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
                self?.finish(.failure(LocationError.unavailable))
            }
            // A new macOS process can initially report notDetermined before locationd
            // delivers the existing grant. Background requests wait for that callback.
            if receivedAuthorization || allowPrompt || manager.authorizationStatus != .notDetermined {
                handleAuthorization(manager.authorizationStatus)
            }
        }
    }

    private func handleAuthorization(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:
            if allowPrompt { manager.requestWhenInUseAuthorization() }
            else { finish(.failure(LocationError.permissionRequired)) }
        case .denied, .restricted: finish(.failure(LocationError.denied))
        default: manager.requestLocation()
        }
    }

    private func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
        timeout?.cancel()
        timeout = nil
        manager.stopUpdatingLocation()
        continuation?.resume(with: result)
        continuation = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.receivedAuthorization = true
            if self.continuation != nil { self.handleAuthorization(status) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor in
            guard let location, location.horizontalAccuracy >= 0,
                  abs(location.timestamp.timeIntervalSinceNow) <= 300,
                  CLLocationCoordinate2DIsValid(location.coordinate) else {
                self.finish(.failure(LocationError.unavailable))
                return
            }
            self.finish(.success(location.coordinate))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(LocationError.unavailable)) }
    }
}

@MainActor
final class LocationService {
    enum Outcome: Equatable { case unchanged, updated, failed(String) }
    let store: LocationStore
    private let request: (Bool) async throws -> CLLocationCoordinate2D

    init(store: LocationStore, request: ((Bool) async throws -> CLLocationCoordinate2D)? = nil) {
        self.store = store
        if let request { self.request = request }
        else {
            let fetcher = LocationFetcher()
            self.request = { try await fetcher.request(allowPrompt: $0) }
        }
    }

    func refresh(allowPrompt: Bool, force: Bool = false) async -> Outcome {
        let original = store.read()
        guard original.mode == .system, force || original.needsRefresh() else { return .unchanged }
        do {
            let coordinate = try await request(allowPrompt)
            // A request must not overwrite a location/mode selected while it was waiting.
            guard store.read() == original else { return .unchanged }
            try store.save(coordinate, mode: .system)
            return .updated
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
