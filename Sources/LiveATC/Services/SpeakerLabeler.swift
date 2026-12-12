import Foundation

/// Who is talking in a transmission.
public enum SpeakerRole: String, Codable, Sendable {
    case controller
    case pilot
}

/// Labels each transcribed transmission as controller or pilot, and pulls out the callsign.
///
/// Rather than generic speaker clustering (weak on 8 kHz radio clips, and each pilot speaks
/// only a couple of times), it combines two cues that fit ATC:
///  * **Phrasing.** A controller leads with the callsign ("JetBlue 162, turn left...") and
///    gives wind, altimeter, traffic, sequence numbers; a pilot calls the facility first
///    ("Kennedy tower, JetBlue 1388...") or reads back and ends with the callsign.
///  * **Level.** On a scanner feed the controller's transmitter arrives at a steady level,
///    while aircraft vary and are usually quieter or louder as a group (KJFK tower,
///    2026-12-12: controller -15 to -20 dBFS, pilots -25 to -35). Levels of recent
///    transmissions are split into two groups, and the phrasing cues decide which group is
///    the controller, so the level cue adapts to each feed.
public final class SpeakerLabeler {
    public struct Label: Equatable, Sendable {
        public let role: SpeakerRole?
        public let callsign: String?
        /// Positive means controller; for logging and tuning.
        public let textScore: Double
        public let audioScore: Double
    }

    private struct Observation {
        let level: Float
        let textScore: Double
    }

    private var history: [String: [Observation]] = [:]
    private let historyLimit = 80

    public init() {}

    public func reset() { history.removeAll() }

    /// Labels one transmission. `feedKey` separates feeds (and radios) so each gets its own
    /// level model.
    public func label(text: String, levelDb: Float, feedKey: String) -> Label {
        let words = Self.tokenize(text)
        let callsigns = Self.findCallsigns(words)
        let textScore = Self.textScore(words: words, callsigns: callsigns)

        var obs = history[feedKey] ?? []
        let audioScore = Self.audioScore(level: levelDb, history: obs)
        obs.append(Observation(level: levelDb, textScore: textScore))
        if obs.count > historyLimit { obs.removeFirst(obs.count - historyLimit) }
        history[feedKey] = obs

        let total = textScore + audioScore
        let role: SpeakerRole? = total >= 0.9 ? .controller : (total <= -0.9 ? .pilot : nil)
        return Label(role: role, callsign: callsigns.first?.display, textScore: textScore, audioScore: audioScore)
    }

    // MARK: - Level model

    private static func audioScore(level: Float, history: [Observation]) -> Double {
        guard history.count >= 4, level > -80 else { return 0 }
        let levels = history.map { $0.level }.filter { $0 > -80 }
        guard levels.count >= 4, var lo = levels.min(), var hi = levels.max() else { return 0 }
        // Two-means in one dimension.
        for _ in 0..<12 {
            let mid = (lo + hi) / 2
            let low = levels.filter { $0 < mid }, high = levels.filter { $0 >= mid }
            guard !low.isEmpty, !high.isEmpty else { return 0 }
            lo = low.reduce(0, +) / Float(low.count)
            hi = high.reduce(0, +) / Float(high.count)
        }
        let sep = hi - lo
        guard sep >= 5 else { return 0 } // one level for everyone: no information

        // Which group is the controller? Ask the phrasing cues of past transmissions.
        let mid = (lo + hi) / 2
        var orientation = 0.0
        for o in history where o.level > -80 {
            orientation += o.level >= mid ? o.textScore : -o.textScore
        }
        let direction: Double
        let confidence: Double
        if abs(orientation) >= 2 {
            direction = orientation > 0 ? 1 : -1
            confidence = min(1, abs(orientation) / 6)
        } else {
            // Not enough evidence yet: the controller is usually the steadier, stronger signal.
            direction = 1
            confidence = 0.3
        }
        let x = Double(max(-1, min(1, (level - mid) / (sep / 2))))
        return direction * x * 1.6 * confidence
    }

    // MARK: - Phrasing

    private static let fillers: Set<String> = ["and", "okay", "ok", "uh", "um", "so", "alright", "roger"]
    private static let facilityWords: Set<String> = ["tower", "ground", "approach", "departure", "center", "clearance", "delivery", "ramp", "radio", "control"]

    private static let controllerPhrases: [(String, Double)] = [
        ("wind", 0.9), ("altimeter", 0.9), ("qnh", 0.6), ("radar contact", 1.0), ("caution", 0.8),
        ("traffic", 0.6), ("expect", 0.5), ("say", 0.5), ("verify", 0.6), ("ident", 0.6), ("squawk", 0.4),
        ("follow", 0.4), ("give way", 0.6), ("behind", 0.4), ("your", 0.6), ("you're", 0.6), ("you are", 0.6),
        ("go ahead", 0.8), ("number one", 0.5), ("number two", 0.5), ("number three", 0.6), ("number four", 0.6),
        ("number five", 0.6), ("number six", 0.6), ("contact", 0.3), ("monitor", 0.3), ("runway heading", 0.3),
        ("cleared to land", 0.2), ("cleared for takeoff", 0.2), ("line up and wait", 0.2), ("turn left", 0.2), ("turn right", 0.2),
    ]
    private static let pilotPhrases: [(String, Double)] = [
        ("with you", 1.0), ("request", 0.8), ("requesting", 0.8), ("ready", 0.6), ("roger", 0.5), ("wilco", 0.9),
        ("unable", 0.6), ("we're", 0.7), ("we'll", 0.7), ("we are", 0.7), ("we have", 0.7), ("we got", 0.7),
        ("looking", 0.5), ("good day", 0.9), ("good bye", 0.9), ("goodbye", 0.9), ("thank", 0.6), ("thanks", 0.6),
        ("checking in", 1.0), ("with information", 1.0), ("inbound", 0.5), ("in sight", 0.6), ("leaving", 0.3),
        ("see you", 0.8), ("copy", 0.4), ("affirmative", 0.3),
    ]

    static func textScore(words: [String], callsigns: [Callsign]) -> Double {
        guard !words.isEmpty else { return 0 }
        var score = 0.0
        let n = words.count

        // Position cues use known callsigns, or else anything that looks like one: the
        // model often mishears the airline name ("cimber three two eight yankee"), but a word
        // followed by a flight number in that position still marks who is talking.
        let known = !callsigns.isEmpty
        let spans = known ? callsigns.map { ($0.start, $0.end) } : genericCallsigns(words)
        let weight = known ? 1.0 : 0.7
        let openingFacility = words.prefix(3).contains(where: { facilityWords.contains($0) })
        if let first = spans.first {
            let before = words[..<first.0]
            if before.contains(where: { facilityWords.contains($0) }) {
                score -= 1.5 * weight // "Kennedy tower, JetBlue 1388 ..." - a pilot calling in
            } else if before.allSatisfy({ fillers.contains($0) }) {
                score += 1.2 * weight // callsign first - the controller addressing an aircraft
            }
        } else if openingFacility {
            score -= 1.0 // "Kennedy tower, <unrecognized callsign> ..."
        }
        if let last = spans.last, last.1 >= n - 2, last.0 > 2 {
            score -= 1.5 * weight // ends with the callsign - a pilot's readback
        }

        let joined = " " + words.joined(separator: " ") + " "
        var phraseScore = 0.0
        for (p, w) in controllerPhrases where joined.contains(" \(p) ") { phraseScore += w }
        for (p, w) in pilotPhrases where joined.contains(" \(p) ") { phraseScore -= w }
        score += max(-1.5, min(1.5, phraseScore))
        return max(-3, min(3, score))
    }

    private static let notCallsignWords: Set<String> = [
        "runway", "heading", "wind", "at", "to", "contact", "monitor", "ground", "tower", "departure", "approach",
        "center", "point", "decimal", "level", "flight", "number", "squawk", "altimeter", "qnh", "maintain", "climb",
        "descend", "and", "the", "for", "on", "via", "taxiway", "gate", "ramp", "spot", "frequency", "left", "right",
        "is", "of", "traffic", "mile", "miles", "knots", "feet", "thousand", "hundred", "degrees", "final", "cleared",
        "land", "takeoff", "ils", "visual", "rnav", "information", "time", "minutes", "behind", "short", "position",
        "hold", "cross", "join", "crossing", "direct", "speed", "reduce", "increase", "turn", "wait", "up", "down",
        "over", "from", "with", "you", "we", "it", "be", "out", "off", "until", "after", "then", "a", "an", "in",
        "about", "o'clock", "past", "by", "zulu", "dew", "temperature", "visibility", "ceiling", "plus", "minus",
        "expect", "say", "reach", "passing", "leaving", "fl", "approximately", "correction", "terminal", "concourse",
    ]

    /// Spans that look like callsigns even when the airline name is unknown or misheard: a
    /// word that isn't a number, phonetic letter or common ATC word, followed by 2+ digits.
    static func genericCallsigns(_ words: [String]) -> [(Int, Int)] {
        var spans: [(Int, Int)] = []
        var i = 0
        while i + 1 < words.count {
            let w = words[i]
            let isWord = w.count >= 3 && !w.allSatisfy(\.isNumber) && units[w] == nil && teens[w] == nil
                && tens[w] == nil && letters[w] == nil && !notCallsignWords.contains(w)
            if isWord {
                let (digits, used) = readNumber(words, from: i + 1, maxDigits: 4)
                if digits.count >= 2 {
                    var j = i + 1 + used
                    while j < words.count, j - (i + 1 + used) < 2, letters[words[j]] != nil { j += 1 }
                    if j < words.count, words[j] == "heavy" || words[j] == "super" { j += 1 }
                    spans.append((i, j - 1))
                    i = j
                    continue
                }
            }
            i += 1
        }
        return spans
    }

    static func tokenize(_ text: String) -> [String] {
        let lowered = text.lowercased()
        let cleaned = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "'" ? Character($0) : " " }
        return String(cleaned).split(separator: " ").map(String.init)
    }

    // MARK: - Callsigns

    struct Callsign: Equatable {
        let start: Int // token index of the first word
        let end: Int // token index of the last word
        let display: String
    }

    /// Telephony designators, lowercase with spaces removed (Whisper writes "jet blue" or "jetblue").
    private static let telephony: [String: String] = {
        var map: [String: String] = [:]
        let extra = [
            "JetBlue", "Speedbird", "Cactus", "Brickyard", "Endeavor", "Envoy", "Flagship", "SkyWest", "Republic",
            "Atlas", "Giant", "Kalitta", "Polar", "Delta", "United", "American", "Southwest", "Alaska", "Spirit",
            "Frontier", "FedEx", "UPS", "Shamrock", "Virgin", "Emirates", "Etihad", "Qatari", "Saudia", "El Al",
            "Air France", "Airfrans", "Lufthansa", "Swiss", "Edelweiss", "Austrian", "Iberia", "Brussels", "Condor",
            "Icelandair", "Ice Air", "Norse", "Turkish", "Korean Air", "Japan Air", "All Nippon", "Air China",
            "China Southern", "China Eastern", "Cathay", "Dynasty", "EVA", "Aeromexico", "Copa", "Avianca", "Caribbean",
            "Bahamas", "WestJet", "Air Canada", "Jazz", "Porter", "Sun Country", "Breeze", "Avelo", "Hawaiian",
            "Allegiant", "Piedmont", "Blue Streak", "Horizon", "Compass", "Mesa", "GoJet", "Lindbergh", "Silver",
            "CommutAir", "Ameriflight", "Execjet", "Lifeguard", "Medevac", "November", "Cessna", "Piper", "Cirrus",
            "Skyhawk", "Bonanza", "Citation", "Gulfstream", "Challenger", "Learjet", "King Air", "Falcon", "Helicopter",
            "Baron", "Mooney", "Diamond", "Pilatus", "Phenom", "Global", "Hawker", "Coast Guard", "Reach", "Navy", "Army",
        ]
        for name in ATCPhraseology.airlineCallsigns + extra {
            map[name.lowercased().replacingOccurrences(of: " ", with: "")] = name
        }
        return map
    }()

    private static let units: [String: Int] = [
        "zero": 0, "oh": 0, "one": 1, "two": 2, "three": 3, "tree": 3, "four": 4, "five": 5, "fife": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "niner": 9,
    ]
    private static let teens: [String: Int] = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    private static let letters: [String: String] = [
        "alfa": "A", "alpha": "A", "bravo": "B", "charlie": "C", "delta": "D", "echo": "E", "foxtrot": "F",
        "golf": "G", "hotel": "H", "india": "I", "juliet": "J", "juliett": "J", "kilo": "K", "lima": "L",
        "mike": "M", "november": "N", "oscar": "O", "papa": "P", "quebec": "Q", "romeo": "R", "sierra": "S",
        "tango": "T", "uniform": "U", "victor": "V", "whiskey": "W", "xray": "X", "x-ray": "X", "yankee": "Y", "zulu": "Z",
    ]

    /// Reads spoken digits starting at `i`: "one sixty two" -> "162", "thirteen eighty eight" -> "1388".
    private static func readNumber(_ words: [String], from i: Int, maxDigits: Int = 5) -> (String, Int) {
        var digits = ""
        var j = i
        while j < words.count {
            let w = words[j]
            if let u = units[w] {
                digits += String(u); j += 1
            } else if let t = teens[w] {
                digits += String(t); j += 1
            } else if let t = tens[w] {
                if j + 1 < words.count, let u = units[words[j + 1]], u > 0 {
                    digits += String(t + u); j += 2
                } else {
                    digits += String(t); j += 1
                }
            } else if w == "hundred", !digits.isEmpty {
                digits += "00"; j += 1
            } else if w.allSatisfy(\.isNumber), w.count <= 5 {
                digits += w; j += 1
            } else {
                break
            }
            if digits.count >= maxDigits { break }
        }
        return (digits, j - i)
    }

    static func findCallsigns(_ words: [String]) -> [Callsign] {
        var found: [Callsign] = []
        var i = 0
        while i < words.count {
            // Telephony of one or two words ("jet blue", "air canada").
            var match: (name: String, len: Int)?
            if i + 1 < words.count, let name = telephony[words[i] + words[i + 1]] { match = (name, 2) }
            else if let name = telephony[words[i]] { match = (name, 1) }
            guard let m = match else { i += 1; continue }

            var j = i + m.len
            // Flight numbers have at most four digits ("united ten seventy four two and a half...")
            let (number, used) = readNumber(words, from: j, maxDigits: m.name == "November" ? 5 : 4)
            j += used
            var suffix = ""
            // Registration-style letters: "november one two three alfa bravo", "cessna three four five kilo".
            var letterCount = 0
            while j < words.count, letterCount < 3, let l = letters[words[j]], !(number.isEmpty && letterCount == 0 && m.name != "November") {
                suffix += l; j += 1; letterCount += 1
            }
            if m.name == "November" {
                // N-numbers mix digits and letters
                var more = readNumber(words, from: j)
                while more.1 > 0 || (j < words.count && letters[words[j]] != nil && suffix.count < 3) {
                    if more.1 > 0 { suffix += more.0; j += more.1 }
                    else if let l = letters[words[j]] { suffix += l; j += 1 }
                    more = readNumber(words, from: j)
                }
            }
            if j < words.count, words[j] == "heavy" || words[j] == "super" { j += 1 }

            let ident = number.trimmingLeadingZeros() + suffix
            let isValid = m.name == "November" ? (number.count + suffix.count) >= 2 : !number.isEmpty
            if isValid {
                let display = m.name == "November" ? "N" + number + suffix : "\(m.name) \(ident)"
                found.append(Callsign(start: i, end: j - 1, display: display))
                i = j
            } else {
                i += 1
            }
        }
        return found
    }
}

private extension String {
    func trimmingLeadingZeros() -> String {
        let t = drop(while: { $0 == "0" })
        return t.isEmpty ? (isEmpty ? "" : "0") : String(t)
    }
}
