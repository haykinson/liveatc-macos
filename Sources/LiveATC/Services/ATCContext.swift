import Foundation

/// What the recognizer is told about the feed it is listening to: the spoken names of the
/// feed's own airport and its neighbours, plus a short sample of US phraseology.
///
/// The ATC Whisper model was fine-tuned only on European radio, so on its own it pulls US
/// audio toward European words ("Hawthorne tower" -> "Praha tower", "altimeter" ->
/// "lufthansa", "zulu" -> "two"). Two cheap fixes, measured in bench/results/context.md
/// (synthetic US set, both together: WER 30.2% -> 19.1%, airport named right 1 -> 86 of 120):
///  1. a Whisper prompt built from this context, and
///  2. `correctFacilityNames`, a rule-based pass that swaps a misheard name in front of
///     "tower", "ground", ... for the closest local facility name.
/// Callsigns and fixes are deliberately left out of the prompt: on real US audio they
/// leaked into short, unclear transmissions.
public struct ATCContext: Sendable, Hashable {
    /// Spoken facility names, lowercase; the feed's own airport first.
    public let facilityNames: [String]
    /// Whisper prompt text, in the model's output style (lowercase, digits as words).
    public let prompt: String
    /// False for European airports (ICAO E... / L...): the model was trained on European
    /// radio and already knows those names, and there the prompt cost callsign accuracy
    /// (85.6% -> ~82% on the European test set) without lowering WER.
    public let usePrompt: Bool

    /// Kept short: WhisperKit decodes the prompt token by token (no prefill cache), so every
    /// prompt token adds latency to every segment.
    static let phraseology = "wind two four zero at eight altimeter two niner niner two dew point one two time one zero five five zulu"

    // MARK: - Building the context

    public static func make(for airport: Airport?) -> ATCContext? {
        guard let airport else { return nil }
        let own = spokenNames(for: airport)
        guard !own.isEmpty else { return nil }

        var names = own
        for n in neighbours(of: airport).prefix(4) {
            for s in spokenNames(for: n).prefix(1) where !names.contains(s) {
                names.append(s)
            }
        }

        var parts: [String] = []
        let primary = own[0]
        parts.append("\(primary) tower \(primary) ground")
        for alt in own.dropFirst().prefix(2) { parts.append("\(alt) tower") }
        for n in names.dropFirst(own.count).prefix(3) { parts.append("\(n) tower") }
        parts.append(phraseology)
        let icao = airport.icao.uppercased()
        let european = icao.count == 4 && (icao.hasPrefix("E") || icao.hasPrefix("L"))
        return ATCContext(facilityNames: names, prompt: parts.joined(separator: " "), usePrompt: !european)
    }

    private static let genericWords: Set<String> = [
        "airport", "international", "intl", "municipal", "regional", "county", "field", "executive",
        "metropolitan", "of", "the", "airpark", "air", "park", "base", "memorial", "national",
        "general", "aviation", "station", "heliport", "seaplane", "afb", "nas", "jetport", "airfield",
    ]

    /// Names a controller would say for this airport: the city, then the distinctive
    /// words of the airport's name ("Hawthorne Municipal Airport (Jack Northrop Field)" ->
    /// ["hawthorne", "jack northrop"]; "John F. Kennedy International" -> ["new york",
    /// "john f kennedy", "kennedy"]).
    /// Airports whose radio name the database text does not give first.
    static let spokenOverrides: [String: [String]] = [
        "KJFK": ["kennedy"], "KBUR": ["burbank"], "KTOA": ["torrance"], "KCRQ": ["palomar"],
        "KORD": ["chicago", "o hare"], "KMDW": ["midway"], "KDFW": ["regional", "dallas fort worth"],
        "KIAD": ["dulles"], "KDCA": ["washington", "national"], "KIAH": ["houston", "bush"],
        "KISP": ["islip"], "KSNA": ["john wayne", "orange county"], "KEMT": ["el monte"],
        "KRHV": ["reid hillview"], "KCCR": ["concord"], "KCDW": ["caldwell"], "KSJC": ["san jose"],
        "KLAX": ["los angeles"], "KSFO": ["san francisco"], "KEWR": ["newark"], "KLGA": ["laguardia"],
    ]

    static func spokenNames(for airport: Airport) -> [String] {
        var out: [String] = Self.spokenOverrides[airport.icao.uppercased()] ?? []
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.count >= 3, !out.contains(t) { out.append(t) }
        }
        let cityPart = airport.city.split(whereSeparator: { $0 == "," || $0 == "/" }).first.map(String.init) ?? ""
        let city = clean(cityPart)
        let nameChunks = airport.name
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { "()/,".contains($0) })
            .map { clean(String($0)) }
            .filter { !$0.isEmpty }

        let cityInName = !city.isEmpty && nameChunks.contains(where: { $0.contains(city) })
        // The city leads when the airport is named after it; otherwise the name leads
        // (Bob Hope -> burbank still added, Whiteman stays first over Los Angeles).
        if cityInName { add(city) }
        for chunk in nameChunks {
            add(chunk)
            let w = chunk.split(separator: " ")
            if w.count >= 3, w.contains(where: { $0.count == 1 }), let last = w.last { add(String(last)) }
        }
        if !cityInName, !city.isEmpty, !city.contains(where: \.isNumber) { add(city) }
        return out
    }

    private static func clean(_ s: String) -> String {
        let lowered = s.lowercased().replacingOccurrences(of: "'", with: "")
        let letters = lowered.map { $0.isLetter ? $0 : " " }
        return String(letters)
            .split(separator: " ")
            .map(String.init)
            .filter { !genericWords.contains($0) }
            .joined(separator: " ")
    }

    /// Up to six airports within 60 km that have exact coordinates in AirportLocationHelper.
    private static func neighbours(of airport: Airport) -> [Airport] {
        guard AirportLocationHelper.exactCoordinate(for: airport) != nil else { return [] }
        return AirportCatalog.all
            .filter { $0.icao != airport.icao && AirportLocationHelper.exactCoordinate(for: $0) != nil }
            .map { ($0, AirportLocationHelper.distance(from: airport, to: $0)) }
            .filter { $0.1 < 60 }
            .sorted { $0.1 < $1.1 }
            .prefix(6)
            .map(\.0)
    }

    // MARK: - Facility-name post-correction

    private static let facilityTypes: Set<String> = [
        "tower", "ground", "clearance", "delivery", "approach", "departure", "center", "radio", "radar", "airport", "information",
    ]
    /// European facility names the model falls back on; heard in front of a facility type
    /// on a US feed they stand for the feed's own airport.
    private static let foreignNames: Set<String> = [
        "praha", "prague", "ruzyne", "zurich", "geneva", "bern", "sion", "wien", "vienna", "brno", "ostrava",
        "bratislava", "frankfurt", "munich", "rhein", "langen", "swiss",
    ]
    private static let neverReplace: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "niner", "tree", "fife",
        "the", "with", "to", "contact", "monitor", "cleared", "runway", "via", "for", "call", "request", "say",
        "this", "is", "good", "morning", "afternoon", "evening", "and", "your", "of", "land", "by", "at",
    ]

    /// "praha tower ..." -> "hawthorne tower ...", "baltur on tower" -> "hawthorne tower".
    /// Only a 1-3 word span right before a facility type word is considered, and only when
    /// it is not already a local name.
    public func correctFacilityNames(_ text: String, threshold: Double = 0.6) -> String {
        guard let own = facilityNames.first else { return text }
        let original = text.split(separator: " ").map(String.init)
        let w = original.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        var out: [String] = []
        var i = 0
        while i < w.count {
            var replaced = false
            for n in [3, 2, 1] {
                let j = i + n
                guard j < w.count, Self.facilityTypes.contains(w[j]) else { continue }
                let span = Array(w[i..<j])
                if span.contains(where: { Self.facilityTypes.contains($0) || Self.neverReplace.contains($0) }) { continue }
                let spanText = span.joined(separator: " ")
                // already a local name, or ends in one ("kilo long beach tower"): leave it
                if (0..<span.count).contains(where: { facilityNames.contains(span[$0...].joined(separator: " ")) }) { break }
                var best = own
                var bestScore = -1.0
                for f in facilityNames {
                    let s = Self.similarity(spanText, f)
                    if s > bestScore { bestScore = s; best = f }
                }
                if bestScore >= threshold {
                    out.append(best); i = j; replaced = true; break
                }
                if n == 1, Self.foreignNames.contains(spanText) {
                    out.append(own); i = j; replaced = true; break
                }
            }
            if !replaced { out.append(original[i]); i += 1 }
        }
        return out.joined(separator: " ")
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let a2 = a.replacingOccurrences(of: " ", with: ""), b2 = b.replacingOccurrences(of: " ", with: "")
        return max(1 - normalizedDistance(a2, b2), 1 - normalizedDistance(phoneticKey(a), phoneticKey(b)))
    }

    /// Crude consonant skeleton: ph->f, th->t, ck/q->k, then drop vowels, h, w, y after the first letter.
    static func phoneticKey(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: " ", with: "")
        t = t.replacingOccurrences(of: "ph", with: "f").replacingOccurrences(of: "th", with: "t")
            .replacingOccurrences(of: "ck", with: "k").replacingOccurrences(of: "q", with: "k")
        guard let first = t.first else { return t }
        return String(first) + t.dropFirst().filter { !"aeiouyhw".contains($0) }
    }

    static func normalizedDistance(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        if x.isEmpty && y.isEmpty { return 0 }
        if x.isEmpty || y.isEmpty { return 1 }
        var prev = Array(0...y.count), cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return Double(prev[y.count]) / Double(max(x.count, y.count))
    }
}

/// The bundled airport list, readable off the main actor (AirportDatabase is @MainActor).
enum AirportCatalog {
    static let all: [Airport] = {
        guard let url = Bundle.module.url(forResource: "airports_database", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Airport].self, from: data) else { return [] }
        return list
    }()
    static let byIcao: [String: Airport] = Dictionary(all.map { ($0.icao, $0) }, uniquingKeysWith: { a, _ in a })
}
