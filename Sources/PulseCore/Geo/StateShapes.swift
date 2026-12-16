import Foundation

/// US state outlines (50 states + DC) in an Albers USA projection, 975 x 610 units, y pointing down.
public struct StateShape: Sendable, Identifiable {
    public var id: String { abbr }
    public let fips: String
    public let name: String
    public let abbr: String
    /// Closed rings of (x, y) points.
    public let rings: [[(x: Double, y: Double)]]

    /// Centre of the largest ring's bounding box, for labels.
    public var labelPoint: (x: Double, y: Double) {
        let r = largestRingBounds
        return (r.minX + r.width / 2, r.minY + r.height / 2)
    }

    public var largestRingBounds: (minX: Double, minY: Double, width: Double, height: Double) {
        var best = (minX: 0.0, minY: 0.0, width: 0.0, height: 0.0)
        for ring in rings {
            let xs = ring.map(\.x), ys = ring.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { continue }
            if (x1 - x0) * (y1 - y0) > best.width * best.height { best = (x0, y0, x1 - x0, y1 - y0) }
        }
        return best
    }
}

public enum StateShapes {
    public static let width = StateShapeData.width
    public static let height = StateShapeData.height

    public static let abbreviations: [String: String] = [
        "Alabama": "AL", "Alaska": "AK", "Arizona": "AZ", "Arkansas": "AR", "California": "CA", "Colorado": "CO", "Connecticut": "CT",
        "Delaware": "DE", "District of Columbia": "DC", "Florida": "FL", "Georgia": "GA", "Hawaii": "HI", "Idaho": "ID", "Illinois": "IL",
        "Indiana": "IN", "Iowa": "IA", "Kansas": "KS", "Kentucky": "KY", "Louisiana": "LA", "Maine": "ME", "Maryland": "MD",
        "Massachusetts": "MA", "Michigan": "MI", "Minnesota": "MN", "Mississippi": "MS", "Missouri": "MO", "Montana": "MT", "Nebraska": "NE",
        "Nevada": "NV", "New Hampshire": "NH", "New Jersey": "NJ", "New Mexico": "NM", "New York": "NY", "North Carolina": "NC",
        "North Dakota": "ND", "Ohio": "OH", "Oklahoma": "OK", "Oregon": "OR", "Pennsylvania": "PA", "Rhode Island": "RI",
        "South Carolina": "SC", "South Dakota": "SD", "Tennessee": "TN", "Texas": "TX", "Utah": "UT", "Vermont": "VT", "Virginia": "VA",
        "Washington": "WA", "West Virginia": "WV", "Wisconsin": "WI", "Wyoming": "WY",
    ]

    /// Parsed once on first use.
    public static let all: [StateShape] = parse(StateShapeData.text)

    static func parse(_ text: String) -> [StateShape] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            let name = String(parts[1])
            guard let abbr = abbreviations[name] else { return nil }
            let rings: [[(x: Double, y: Double)]] = parts[2].split(separator: ";").map { ring in
                ring.split(separator: " ").compactMap { pair in
                    let xy = pair.split(separator: ",")
                    guard xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) else { return nil }
                    return (x, y)
                }
            }
            return StateShape(fips: String(parts[0]), name: name, abbr: abbr, rings: rings.filter { $0.count >= 4 })
        }
        .sorted { $0.name < $1.name }
    }
}
