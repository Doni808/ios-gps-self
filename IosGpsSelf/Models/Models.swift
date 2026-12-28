import CoreLocation
import Foundation

struct GeoPoint: Codable, Equatable, Hashable, Identifiable {
    var id: String { "\(lat),\(lon)" }
    var lat: Double
    var lon: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    init(_ coord: CLLocationCoordinate2D) {
        self.lat = coord.latitude
        self.lon = coord.longitude
    }
}

struct SavedPlace: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var point: GeoPoint
    var createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
}

struct SavedRoute: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var points: [GeoPoint]
    var speedKmh: Double = 30.0
    var createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
}

enum SimulationMode: Int, CaseIterable, Identifiable {
    case teleport = 0
    case joystick = 1
    case route = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .teleport: return "Точка"
        case .joystick: return "Джойстик"
        case .route: return "Маршрут"
        }
    }

    var systemImage: String {
        switch self {
        case .teleport: return "location.fill"
        case .joystick: return "gamecontroller.fill"
        case .route: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        }
    }
}

enum MapLayerChoice: String, CaseIterable, Identifiable {
    case standard = "Карта"
    case hybrid = "Спутник"
    case imagery = "Снимки"

    var id: String { rawValue }
}

enum ConnectionStage: Equatable {
    case idle
    case connecting
    case ready
    case error
}

struct CoreLogEntry: Codable, Identifiable, Equatable {
    var id: String { "\(timestamp)-\(level)-\(message)" }
    let timestamp: String
    let level: String
    let message: String
}

struct CoreDeviceInfo: Codable, Equatable {
    let udid: String
    let name: String
    let productType: String
    let productVersion: String
    let mode: String
}

struct CorePairingMeta: Codable, Equatable {
    let udid: String
    let systemBuid: String
    let hostId: String
    let wifiMac: String
}

struct CoreResponse: Codable {
    let ok: Bool
    let code: String?
    let message: String?
    let version: String?
    let device: CoreDeviceInfo?
    let pairing: CorePairingMeta?
    let connected: Bool?
    let lat: Double?
    let lon: Double?
}

enum GeoMath {
    private static let earthRadiusMeters: Double = 6_371_000.0

    static func distanceMeters(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let dLat = (b.lat - a.lat) * .pi / 180.0
        let dLon = (b.lon - a.lon) * .pi / 180.0
        let lat1 = a.lat * .pi / 180.0
        let lat2 = b.lat * .pi / 180.0
        let sinLat = sin(dLat / 2.0)
        let sinLon = sin(dLon / 2.0)
        let h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLon * sinLon
        return 2.0 * earthRadiusMeters * asin(min(1.0, sqrt(h)))
    }

    static func totalRouteDistanceMeters(_ points: [GeoPoint]) -> Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for i in 0..<(points.count - 1) {
            total += distanceMeters(points[i], points[i + 1])
        }
        return total
    }

    static func pointAlongRoute(_ points: [GeoPoint], traveledMeters: Double) -> (GeoPoint, Double) {
        guard let first = points.first else { return (GeoPoint(lat: 0, lon: 0), 0) }
        guard points.count >= 2 else { return (first, 1) }

        let total = totalRouteDistanceMeters(points)
        if total <= 0.01 { return (points.last ?? first, 1) }
        let clamped = max(0, min(traveledMeters, total))
        var remaining = clamped

        for i in 0..<(points.count - 1) {
            let seg = distanceMeters(points[i], points[i + 1])
            if seg <= 0.01 { continue }
            if remaining <= seg {
                let frac = remaining / seg
                let lat = points[i].lat + (points[i + 1].lat - points[i].lat) * frac
                let lon = points[i].lon + (points[i + 1].lon - points[i].lon) * frac
                return (GeoPoint(lat: lat, lon: lon), clamped / total)
            }
            remaining -= seg
        }
        return (points.last ?? first, 1.0)
    }

    static func moveByBearing(from: GeoPoint, distanceMeters: Double, bearingDegrees: Double) -> GeoPoint {
        let angDist = distanceMeters / earthRadiusMeters
        let bearing = bearingDegrees * .pi / 180.0
        let lat1 = from.lat * .pi / 180.0
        let lon1 = from.lon * .pi / 180.0

        let lat2 = asin(sin(lat1) * cos(angDist) + cos(lat1) * sin(angDist) * cos(bearing))
        let lon2 = lon1 + atan2(
            sin(bearing) * sin(angDist) * cos(lat1),
            cos(angDist) - sin(lat1) * sin(lat2)
        )
        return GeoPoint(
            lat: max(-89.9999, min(89.9999, lat2 * 180.0 / .pi)),
            lon: ((lon2 * 180.0 / .pi + 540.0).truncatingRemainder(dividingBy: 360.0)) - 180.0
        )
    }

    static func joystickVectorToBearingAndStrength(dx: Double, dy: Double) -> (Double, Double) {
        let mag = min(1.0, hypot(dx, dy))
        guard mag > 0.001 else { return (0, 0) }
        // Screen dy is downward, north is -dy
        let radians = atan2(dx, -dy)
        let deg = (radians * 180.0 / .pi + 360.0).truncatingRemainder(dividingBy: 360.0)
        return (deg, mag)
    }

    static func parseDirectCoordinates(_ input: String) -> GeoPoint? {
        let parts = input
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split { $0 == "," || $0 == ";" || $0.isWhitespace }
            .map(String.init)
        guard parts.count == 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]),
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon)
        else { return nil }
        return GeoPoint(lat: lat, lon: lon)
    }
}
