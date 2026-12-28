import Foundation

final class StorageStore {
    private let defaults = UserDefaults.standard
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private enum Keys {
        static let favorites = "ios_gps_self_favorites_v1"
        static let routes = "ios_gps_self_routes_v1"
        static let targetIP = "ios_gps_self_target_ip_v1"
        static let pairingFilename = "ios_gps_self_pairing_name_v1"
    }

    var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var ddiCacheDir: URL {
        let url = documentsDir.appendingPathComponent("ddi", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var savedPairingFileURL: URL {
        documentsDir.appendingPathComponent("pairing.plist")
    }

    func loadTargetIP() -> String {
        defaults.string(forKey: Keys.targetIP)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? "10.7.0.1"
    }

    func saveTargetIP(_ ip: String) {
        defaults.set(ip.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.targetIP)
    }

    func loadPairingFilename() -> String {
        defaults.string(forKey: Keys.pairingFilename) ?? "pairing.plist"
    }

    func savePairingFile(data: Data, originalName: String) throws {
        try data.write(to: savedPairingFileURL, options: .atomic)
        defaults.set(originalName, forKey: Keys.pairingFilename)
    }

    func loadSavedPairingData() -> (Data, String)? {
        guard let data = try? Data(contentsOf: savedPairingFileURL), !data.isEmpty else {
            return nil
        }
        return (data, loadPairingFilename())
    }

    func deleteSavedPairing() {
        try? FileManager.default.removeItem(at: savedPairingFileURL)
        defaults.removeObject(forKey: Keys.pairingFilename)
    }

    func loadFavorites() -> [SavedPlace] {
        guard let data = defaults.data(forKey: Keys.favorites),
              let list = try? decoder.decode([SavedPlace].self, from: data)
        else { return Self.defaultFavorites }
        return list
    }

    func saveFavorites(_ list: [SavedPlace]) {
        if let data = try? encoder.encode(list) {
            defaults.set(data, forKey: Keys.favorites)
        }
    }

    func loadRoutes() -> [SavedRoute] {
        guard let data = defaults.data(forKey: Keys.routes),
              let list = try? decoder.decode([SavedRoute].self, from: data)
        else { return [] }
        return list
    }

    func saveRoutes(_ routes: [SavedRoute]) {
        if let data = try? encoder.encode(routes) {
            defaults.set(data, forKey: Keys.routes)
        }
    }

    /// Generates a ready-to-import Clash Mi / Clash Meta loopback VPN profile for 10.7.0.1.
    func writeLoopbackClashProfile() -> URL? {
        let yaml = """
        # Loopback VPN profile for iOS GPS Self (Clash Mi / Clash Meta)
        # Routes ONLY 10.7.0.1 back to this iPhone so CoreDeviceProxy works without a PC or Android.
        mixed-port: 7890
        allow-lan: false
        mode: rule
        log-level: warning
        tun:
          enable: true
          stack: system
          inet4-address:
            - 10.7.1.1/32
          inet4-route-address:
            - 10.7.0.1/32
          auto-route: false
          auto-detect-interface: false
          loopback-address:
            - 10.7.0.1
        rules:
          - MATCH,DIRECT
        """
        let url = documentsDir.appendingPathComponent("Loopback.yaml")
        do {
            try yaml.data(using: .utf8)?.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static let defaultFavorites: [SavedPlace] = [
        SavedPlace(name: "Алматы (Центр)", point: GeoPoint(lat: 43.238949, lon: 76.889709)),
        SavedPlace(name: "Астана (Байтерек)", point: GeoPoint(lat: 51.128220, lon: 71.430429)),
        SavedPlace(name: "Москва (Красная площадь)", point: GeoPoint(lat: 55.753930, lon: 37.620795)),
        SavedPlace(name: "Токио (Сибуя)", point: GeoPoint(lat: 35.659495, lon: 139.700553)),
        SavedPlace(name: "Нью-Йорк (Таймс-сквер)", point: GeoPoint(lat: 40.758000, lon: -73.985500)),
    ]
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
