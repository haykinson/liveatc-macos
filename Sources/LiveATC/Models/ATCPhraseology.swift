import Foundation

/// Curated dictionary of Air Traffic Control phraseology, aircraft types, and airline callsigns
/// used to bias speech recognition engines (Apple Speech contextual strings and Whisper decoding prompts).
public enum ATCPhraseology {
    
    // MARK: - Common Aircraft Manufacturers & Models
    public static let aircraftTypes: [String] = [
        // Cessna
        "Cessna", "Skyhawk", "172", "Skylane", "182", "Stationair", "206",
        "Centurion", "210", "Caravan", "208", "Citation", "Citation X",
        "Latitude", "Longitude", "CJ3", "CJ4", "Mustang", "Golden Eagle",
        
        // Piper
        "Piper", "Cherokee", "Archer", "Arrow", "Warrior", "Seminole",
        "Seneca", "Saratoga", "Navajo", "Chieftain", "Meridian", "Malibu",
        "Cheyenne", "Super Cub", "Cub",
        
        // Beechcraft
        "Beech", "Beechcraft", "Bonanza", "Baron", "King Air", "Super King Air",
        "Queen Air", "1900", "Premier", "Starship", "Duke",
        
        // Cirrus, Mooney, Diamond
        "Cirrus", "SR20", "SR22", "SR22T", "Vision Jet", "SF50",
        "Mooney", "Acclaim", "Ovation", "M20",
        "Diamond", "DA20", "DA40", "DA42", "DA62", "Star", "Twinstar",
        
        // Business Jets & Turboprops
        "Learjet", "Gulfstream", "G450", "G550", "G650", "G700",
        "Falcon", "Dassault", "Challenger", "Global Express", "Global 7500",
        "Hawker", "Pilatus", "PC-12", "PC-24", "TBM", "Daher",
        "Embraer", "Phenom", "Phenom 100", "Phenom 300", "Praetor", "Legacy",
        "ERJ", "E-Jet", "E175", "E190", "Bombardier", "CRJ", "CRJ200", "CRJ700", "CRJ900",
        
        // Commercial Airliners
        "Boeing", "737", "737 Max", "747", "757", "767", "777", "777X", "787", "Dreamliner",
        "Airbus", "A220", "A319", "A320", "A320neo", "A321", "A330", "A340", "A350", "A380",
        "MD-11", "MD-80", "Super 80",
        
        // Rotorcraft & Emergency
        "Helicopter", "Robinson", "R22", "R44", "R66", "Bell", "JetRanger",
        "Eurocopter", "Airbus Helicopters", "Sikorsky", "Blackhawk",
        "Lifeflight", "Medevac", "Coast Guard", "Air Force", "Navy", "Army"
    ]
    
    // MARK: - Airline Telephony Callsigns
    public static let airlineCallsigns: [String] = [
        // US & Canadian Airlines
        "Delta", "United", "American", "Southwest", "Alaska", "JetBlue",
        "Spirit", "Frontier", "Allegiant", "Sun Country", "Breeze", "Avelo", "Hawaiian",
        "Air Canada", "Rouge", "Jazz", "WestJet",
        
        // US Regional Affiliates
        "SkyWest", "Endeavor", "Envoy", "Republic", "Brickyard", "Piedmont",
        "Blue Streak", "Horizon", "Compass", "Mesa", "Air Shuttle", "GoJet",
        "Lindbergh", "Silver", "Cape Air", "Cair", "CommutAir",
        
        // Cargo & Freight
        "FedEx", "UPS", "Giant", "Polar", "Southern", "Western Global",
        "Kalitta", "Connie", "Prime Air", "Mountain", "Ameriflight", "Amflight",
        
        // International Flag Carriers & Well-Known Callsigns
        "Speedbird", "Shuttle", "Cactus", "Dynasty", "Shamrock", "Springbok",
        "Air France", "Lufthansa", "KLM", "Swiss", "Austrian", "Iberia",
        "Scandinavian", "Ryanair", "EasyJet", "Wizz Air", "Aeroflot", "Turkish",
        "Emirates", "Qatar", "Qatari", "Etihad", "Saudia", "Gulf Air",
        "Qantas", "Air New Zealand", "Virgin", "Velocity", "Singapore",
        "Cathay", "All Nippon", "ANA", "Japan Air", "JAL", "Korean Air", "Asiana",
        "Air China", "China Southern", "China Eastern", "EVA", "Garuda", "Thai",
        "Malaysia", "Air India", "Aeromexico", "Volaris", "Viva", "Copa", "Avianca", "LATAM"
    ]
    
    // MARK: - ATC Clearances, Maneuvers & Procedures
    public static let clearancesAndProcedures: [String] = [
        // Takeoff & Departure
        "cleared for takeoff", "cleared immediate takeoff", "line up and wait",
        "hold short", "hold short of runway", "position and hold",
        "fly runway heading", "climb via SID", "departure frequency", "contact departure",
        "radar contact", "climb and maintain", "unrestricted climb",
        
        // Approach & Landing
        "cleared to land", "cleared touch and go", "cleared stop and go",
        "cleared for the option", "cleared low approach", "make straight in",
        "make left traffic", "make right traffic", "enter left downwind", "enter right downwind",
        "enter left base", "enter right base", "extend downwind", "i'll call your base",
        "number two behind", "number one", "follow the traffic", "traffic in sight",
        "negative contact", "looking for traffic", "caution wake turbulence",
        "maintain visual separation", "go around", "missed approach", "wind shear alert",
        "cleared ILS approach", "cleared visual approach", "cleared RNAV approach",
        "intercept localizer", "established on localizer", "glideslope",
        
        // Ground & Taxi
        "contact ground", "contact tower", "contact approach", "contact center",
        "taxi via", "taxi to runway", "cross runway", "hold position",
        "give way to", "follow the company", "pushback approved", "push and start approved",
        "ramp control", "progressive taxi", "turn left on", "turn right on",
        "vacate runway", "exit runway",
        
        // Vectoring, Altitude & Speed
        "turn left heading", "turn right heading", "fly heading", "proceed direct",
        "descend and maintain", "descend via", "cross at and maintain", "level off at",
        "flight level", "altimeter", "squawk", "ident", "squawk VFR", "squawk altitude",
        "radar services terminated", "frequency change approved", "say altitude", "say airspeed",
        "expedite climb", "expedite descent", "maintain maximum forward speed", "reduce speed to",
        "traffic alert", "heavy", "super",
        
        // Acknowledgements & Standard Responses
        "roger", "wilco", "affirmative", "negative", "unable", "say again",
        "readback correct", "standby", "correction"
    ]
    
    // MARK: - NATO Phonetics & Numbers
    public static let phoneticsAndNumbers: [String] = [
        "Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf",
        "Hotel", "India", "Juliet", "Kilo", "Lima", "Mike", "November",
        "Oscar", "Papa", "Quebec", "Romeo", "Sierra", "Tango", "Uniform",
        "Victor", "Whiskey", "Xray", "Yankee", "Zulu",
        "zero", "one", "two", "three", "tree", "four", "five", "fife",
        "six", "seven", "eight", "nine", "niner", "decimal", "point",
        "hundred", "thousand", "knots", "degrees"
    ]
    
    // MARK: - Weather & ATIS Vocabulary
    public static let weatherAndATIS: [String] = [
        "automated weather observation", "automated surface observing system", "ASOS", "AWOS",
        "ATIS", "automated weather",
        "information Alpha", "information Bravo", "information Charlie", "information Delta",
        "information Echo", "information Foxtrot", "information Golf", "information Hotel",
        "information India", "information Juliet", "information Kilo", "information Lima",
        "information Mike", "information November", "information Oscar", "information Papa",
        "information Quebec", "information Romeo", "information Sierra", "information Tango",
        "information Uniform", "information Victor", "information Whiskey", "information Xray",
        "information Yankee", "information Zulu",
        "wind calm", "variable", "gusting", "gusts", "visibility", "statute miles",
        "sky condition clear", "clear below", "few clouds", "scattered clouds",
        "broken ceiling", "overcast", "temperature", "dewpoint", "altimeter two niner",
        "three zero", "remarks", "density altitude", "NOTAMs", "hazardous weather",
        "PIREP", "braking action", "runway visual range", "RVR"
    ]
    
    // MARK: - Runways
    public static let commonRunways: [String] = [
        "runway 1L", "runway 1R", "runway 1C", "runway 4L", "runway 4R",
        "runway 8L", "runway 8R", "runway 9L", "runway 9R", "runway 10L", "runway 10R",
        "runway 13L", "runway 13R", "runway 16L", "runway 16R", "runway 17L", "runway 17R",
        "runway 18L", "runway 18R", "runway 19L", "runway 19R", "runway 22L", "runway 22R",
        "runway 24L", "runway 24R", "runway 25L", "runway 25R", "runway 26L", "runway 26R",
        "runway 27L", "runway 27R", "runway 28L", "runway 28R", "runway 30L", "runway 30R",
        "runway 31L", "runway 31R", "runway 34L", "runway 34R", "runway 35L", "runway 35R"
    ]
    
    /// Full static list of ATC vocabulary
    public static let allTerms: [String] = {
        var combined: [String] = []
        combined.append(contentsOf: clearancesAndProcedures)
        combined.append(contentsOf: aircraftTypes)
        combined.append(contentsOf: airlineCallsigns)
        combined.append(contentsOf: weatherAndATIS)
        combined.append(contentsOf: commonRunways)
        combined.append(contentsOf: phoneticsAndNumbers)
        return combined
    }()
    
    /// Build tailored contextual strings for a specific station / airport session
    public static func contextualStrings(for feed: ATCFeed?, airport: Airport?) -> [String] {
        var dynamicTerms: [String] = []
        
        if let airport = airport {
            dynamicTerms.append(airport.icao)
            dynamicTerms.append(airport.name)
            if !airport.city.isEmpty {
                dynamicTerms.append(airport.city)
            }
            
            // Extract distinct words from airport name (e.g. "Hawthorne", "Northrop", "Jack")
            let words = airport.name.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count > 2 }
            dynamicTerms.append(contentsOf: words)
        }
        
        if let feed = feed {
            dynamicTerms.append(feed.name)
            if let freq = feed.frequency {
                dynamicTerms.append(freq)
            }
            let feedWords = feed.name.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count > 2 }
            dynamicTerms.append(contentsOf: feedWords)
        }
        
        // Prepend dynamic airport/feed terms first so they receive highest relevance
        var result = dynamicTerms
        result.append(contentsOf: allTerms)
        return result
    }
}
