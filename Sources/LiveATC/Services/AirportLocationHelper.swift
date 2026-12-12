import Foundation

public struct AirportCoordinate: Sendable {
    public let latitude: Double
    public let longitude: Double
    
    public init(_ latitude: Double, _ longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct AirportLocationHelper: Sendable {
    /// Coordinate table for major worldwide/US airports for high-precision proximity
    private static let airportCoordinates: [String: AirportCoordinate] = [
        // Southern California
        "KLAX": AirportCoordinate(33.9425, -118.4081),
        "KSMO": AirportCoordinate(34.0158, -118.4513),
        "KHHR": AirportCoordinate(33.9228, -118.3352),
        "KBUR": AirportCoordinate(34.2007, -118.3590),
        "KLGB": AirportCoordinate(33.8177, -118.1516),
        "KSNA": AirportCoordinate(33.6757, -117.8682),
        "KONT": AirportCoordinate(34.0560, -117.6012),
        "KVNY": AirportCoordinate(34.2098, -118.4899),
        "KPSP": AirportCoordinate(33.8297, -116.5067),
        "KSAN": AirportCoordinate(32.7336, -117.1897),
        
        // Northern California
        "KSFO": AirportCoordinate(37.6190, -122.3749),
        "KOAK": AirportCoordinate(37.7213, -122.2208),
        "KSJC": AirportCoordinate(37.3626, -121.9290),
        "KSMF": AirportCoordinate(38.6954, -121.5908),
        
        // Western US
        "KLAS": AirportCoordinate(36.0840, -115.1537),
        "KPHX": AirportCoordinate(33.4342, -112.0116),
        "KTUS": AirportCoordinate(32.1161, -110.9410),
        "KDEN": AirportCoordinate(39.8561, -104.6737),
        "KSLC": AirportCoordinate(40.7884, -111.9778),
        "KSEA": AirportCoordinate(47.4489, -122.3094),
        "KBFI": AirportCoordinate(47.5300, -122.3019),
        "KPDX": AirportCoordinate(45.5898, -122.5951),
        
        // Central & Southern US
        "KDFW": AirportCoordinate(32.8998, -97.0403),
        "KDAL": AirportCoordinate(32.8471, -96.8518),
        "KIAH": AirportCoordinate(29.9844, -95.3414),
        "KHOU": AirportCoordinate(29.6454, -95.2789),
        "KAUS": AirportCoordinate(30.1945, -97.6699),
        "KSAT": AirportCoordinate(29.5337, -98.4698),
        "KMSY": AirportCoordinate(29.9934, -90.2580),
        "KMEM": AirportCoordinate(35.0424, -89.9767),
        "KBNA": AirportCoordinate(36.1245, -86.6782),
        "KATL": AirportCoordinate(33.6407, -84.4277),
        
        // Midwest US
        "KORD": AirportCoordinate(41.9742, -87.9073),
        "KMDW": AirportCoordinate(41.7868, -87.7522),
        "KMSP": AirportCoordinate(44.8848, -93.2223),
        "KDTW": AirportCoordinate(42.2124, -83.3534),
        "KCLE": AirportCoordinate(41.4117, -81.8498),
        "KMKE": AirportCoordinate(42.9472, -87.8966),
        "KSTL": AirportCoordinate(38.7487, -90.3700),
        "KMCI": AirportCoordinate(39.2976, -94.7139),
        "KIND": AirportCoordinate(39.7173, -86.2944),
        
        // East Coast & Florida
        "KJFK": AirportCoordinate(40.6413, -73.7781),
        "KLGA": AirportCoordinate(40.7769, -73.8740),
        "KEWR": AirportCoordinate(40.6895, -74.1745),
        "KBOS": AirportCoordinate(42.3656, -71.0096),
        "KIAD": AirportCoordinate(38.9531, -77.4565),
        "KDCA": AirportCoordinate(38.8512, -77.0377),
        "KBWI": AirportCoordinate(39.1754, -76.6683),
        "KPHL": AirportCoordinate(39.8729, -75.2437),
        "KCLT": AirportCoordinate(35.2140, -80.9431),
        "KRDU": AirportCoordinate(35.8776, -78.7875),
        "KMIA": AirportCoordinate(25.7959, -80.2870),
        "KFLL": AirportCoordinate(26.0742, -80.1506),
        "KMCO": AirportCoordinate(28.4312, -81.3081),
        "KTPA": AirportCoordinate(27.9755, -82.5332),
        
        // Canada
        "CYYZ": AirportCoordinate(43.6777, -79.6248),
        "CYVR": AirportCoordinate(49.1967, -123.1815),
        "CYUL": AirportCoordinate(45.4706, -73.7408),
        "CYOW": AirportCoordinate(45.3225, -75.6692),
        "CYYC": AirportCoordinate(51.1215, -114.0076),
        
        // Europe & International
        "EGLL": AirportCoordinate(51.4700, -0.4543),
        "EGKK": AirportCoordinate(51.1537, -0.1821),
        "EHAM": AirportCoordinate(52.3105, 4.7683),
        "LFPG": AirportCoordinate(49.0097, 2.5479),
        "EDDF": AirportCoordinate(50.0379, 8.5622),
        "EDDM": AirportCoordinate(48.3537, 11.7750),
        "LSZH": AirportCoordinate(47.4582, 8.5555),
        "LEMD": AirportCoordinate(40.4839, -3.5680),
        "LEBL": AirportCoordinate(41.2974, 2.0833),
        "LIRF": AirportCoordinate(41.8003, 12.2389),
        "YSSY": AirportCoordinate(-33.9461, 151.1772),
        "YMML": AirportCoordinate(-37.6733, 144.8433),
        "RJTT": AirportCoordinate(35.5494, 139.7798),
        "RJAA": AirportCoordinate(35.7647, 140.3863),
        "VHHH": AirportCoordinate(22.3080, 113.9185),
        "WSSS": AirportCoordinate(1.3644, 103.9915)
    ]
    
    /// Geographic centers of US States & regions for fallback proximity estimation
    private static let stateCoordinates: [String: AirportCoordinate] = [
        "california": AirportCoordinate(36.7783, -119.4179),
        "nevada": AirportCoordinate(38.8026, -116.4194),
        "arizona": AirportCoordinate(34.0489, -111.0937),
        "utah": AirportCoordinate(39.3210, -111.0937),
        "oregon": AirportCoordinate(43.8041, -120.5542),
        "washington": AirportCoordinate(47.7511, -120.7401),
        "idaho": AirportCoordinate(44.0682, -114.7420),
        "colorado": AirportCoordinate(39.5501, -105.7821),
        "new mexico": AirportCoordinate(34.5199, -105.8701),
        "texas": AirportCoordinate(31.9686, -99.9018),
        "florida": AirportCoordinate(27.6648, -81.5158),
        "new york": AirportCoordinate(43.2994, -74.2179),
        "illinois": AirportCoordinate(40.6331, -89.3985),
        "georgia": AirportCoordinate(32.1656, -82.9001),
        "north carolina": AirportCoordinate(35.7596, -79.0193),
        "south carolina": AirportCoordinate(33.8361, -81.1637),
        "virginia": AirportCoordinate(37.4316, -78.6569),
        "pennsylvania": AirportCoordinate(41.2033, -77.1945),
        "massachusetts": AirportCoordinate(42.4072, -71.3824),
        "ohio": AirportCoordinate(40.4173, -82.9071),
        "michigan": AirportCoordinate(44.3148, -85.6024),
        "indiana": AirportCoordinate(40.2672, -86.1349),
        "wisconsin": AirportCoordinate(43.7844, -88.7879),
        "minnesota": AirportCoordinate(46.7296, -94.6859),
        "missouri": AirportCoordinate(37.9643, -91.8318),
        "tennessee": AirportCoordinate(35.5175, -86.5804),
        "louisiana": AirportCoordinate(30.9843, -91.9623),
        "hawaii": AirportCoordinate(19.8968, -155.5828),
        "alaska": AirportCoordinate(64.2008, -149.4937)
    ]
    
    /// Coordinate only when the airport itself is in the table (no state-center fallback).
    public static func exactCoordinate(for airport: Airport) -> AirportCoordinate? {
        airportCoordinates[airport.icao.uppercased()]
    }

    /// Resolve coordinate for an airport (first exact, then state/region center)
    public static func coordinate(for airport: Airport) -> AirportCoordinate? {
        let cleanIcao = airport.icao.uppercased()
        if let exact = airportCoordinates[cleanIcao] {
            return exact
        }
        
        let cityLower = airport.city.lowercased()
        for (state, coord) in stateCoordinates {
            if cityLower.contains(state) {
                return coord
            }
        }
        
        return nil
    }
    
    /// Calculate great-circle distance in kilometers between two airports
    public static func distance(from: Airport, to: Airport) -> Double {
        if from.icao == to.icao { return 0.0 }
        
        let c1 = coordinate(for: from)
        let c2 = coordinate(for: to)
        
        if let p1 = c1, let p2 = c2 {
            let r = 6371.0 // Earth radius in km
            let dLat = (p2.latitude - p1.latitude) * .pi / 180.0
            let dLon = (p2.longitude - p1.longitude) * .pi / 180.0
            let lat1 = p1.latitude * .pi / 180.0
            let lat2 = p2.latitude * .pi / 180.0
            
            let a = sin(dLat / 2) * sin(dLat / 2) + sin(dLon / 2) * sin(dLon / 2) * cos(lat1) * cos(lat2)
            let c = 2 * atan2(sqrt(a), sqrt(1 - a))
            return r * c
        }
        
        // Fallback: If in same country or state text match
        if from.city.lowercased() == to.city.lowercased() && !from.city.isEmpty {
            return 25.0
        }
        if from.country.lowercased() == to.country.lowercased() && !from.country.isEmpty {
            return 1500.0
        }
        
        // Fallback: ICAO prefix
        if from.icao.prefix(1) == to.icao.prefix(1) {
            return 2500.0
        }
        
        return 10000.0
    }
}
