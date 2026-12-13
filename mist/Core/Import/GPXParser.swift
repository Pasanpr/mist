import Foundation

/// Reads track points from GPX files. Used by tests now, and by history import later.
///
/// Returns one array per `<trkseg>`, in file order. Waypoints and routes are ignored.
nonisolated enum GPXParser {
    enum Error: Swift.Error, Equatable {
        case malformed(String)
        case invalidCoordinate
        case missingTimestamp
    }

    static func parse(_ data: Data) throws(Error) -> [[TrackPoint]] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let succeeded = parser.parse()
        if let error = delegate.error { throw error }
        guard succeeded else {
            throw .malformed(parser.parserError?.localizedDescription ?? "unknown error")
        }
        return delegate.segments.filter { !$0.isEmpty }
    }

    static func parseDate(_ string: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) {
            return date
        }
        return try? Date.ISO8601FormatStyle().parse(string)
    }

    nonisolated private final class Delegate: NSObject, XMLParserDelegate {
        var segments: [[TrackPoint]] = []
        var error: GPXParser.Error?
        private var currentSegment: [TrackPoint]?
        private var pendingCoordinate: GeoPoint?
        private var pendingTime: Date?
        private var isReadingTime = false
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            switch elementName {
            case "trkseg":
                currentSegment = []
            case "trkpt":
                guard let lat = attributeDict["lat"].flatMap(Double.init),
                      let lon = attributeDict["lon"].flatMap(Double.init),
                      (-90...90).contains(lat), (-180...180).contains(lon) else {
                    fail(.invalidCoordinate, parser)
                    return
                }
                pendingCoordinate = GeoPoint(latitude: lat, longitude: lon)
                pendingTime = nil
            case "time" where pendingCoordinate != nil:
                isReadingTime = true
                text = ""
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if isReadingTime { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            switch elementName {
            case "time" where isReadingTime:
                isReadingTime = false
                pendingTime = GPXParser.parseDate(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case "trkpt":
                guard let coordinate = pendingCoordinate, let time = pendingTime else {
                    fail(.missingTimestamp, parser)
                    return
                }
                currentSegment?.append(TrackPoint(coordinate: coordinate, timestamp: time))
                pendingCoordinate = nil
            case "trkseg":
                if let currentSegment { segments.append(currentSegment) }
                currentSegment = nil
            default:
                break
            }
        }

        private func fail(_ error: GPXParser.Error, _ parser: XMLParser) {
            self.error = error
            parser.abortParsing()
        }
    }
}
