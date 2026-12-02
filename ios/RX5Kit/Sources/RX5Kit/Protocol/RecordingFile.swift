import Foundation

public enum Lens: String, Sendable, Equatable {
    /// Filename suffix `A`; confirmed by Cheng against the parking direction.
    case front = "A"
    /// Filename suffix `B`.
    case rear = "B"
}

/// One `<File>` of a 3015 answer.
public struct RecordingFile: Equatable, Sendable, Hashable {
    public let name: String
    /// e.g. `A:\Novatek\Movie\2026_1116_080736_020A.TS`
    public let fpath: String
    public let size: Int64
    /// The `TIME` element (end of the segment, device clock, no zone information).
    public let time: Date
    public let attr: Int
    public let lens: Lens
    /// Running number shared by both lenses (front and rear each take one).
    public let sequence: Int
    /// Group key: the `YYYY_MMDD_HHMMSS` part of the name, identical for the A and B file.
    public let timestampKey: String
    /// Segment start, taken from the filename (the device clock, interpreted in the parse time zone).
    public let startDate: Date

    /// `ATTR == 33` (0x21, archive + read-only). Unverified: the real device has only ever shown 32.
    public var isLocked: Bool { attr == 33 }

    /// Parses a 3015 answer. `timeZone` is the zone in which the recorder's clock is read.
    public static func parseList(_ data: Data, timeZone: TimeZone = .current) throws -> [RecordingFile] {
        let delegate = ListDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw RX5Error.parse("invalid XML: \(parser.parserError?.localizedDescription ?? "unknown")")
        }
        guard delegate.root == "LIST" else { throw RX5Error.parse("unexpected root element <\(delegate.root ?? "none")>") }
        return try delegate.records.map { try RecordingFile(fields: $0, timeZone: timeZone) }
    }

    private init(fields: [String: String], timeZone: TimeZone) throws {
        func field(_ key: String) throws -> String {
            guard let v = fields[key], !v.isEmpty else { throw RX5Error.parse("<File> is missing <\(key)>") }
            return v
        }
        let name = try field("NAME")
        guard let size = Int64(try field("SIZE")) else { throw RX5Error.parse("non-numeric SIZE in \(name)") }
        guard let attr = Int(try field("ATTR")) else { throw RX5Error.parse("non-numeric ATTR in \(name)") }
        guard let time = Self.date(from: try field("TIME"), pattern: "yyyy/MM/dd HH:mm:ss", timeZone: timeZone) else {
            throw RX5Error.parse("unparseable TIME in \(name)")
        }
        guard let n = Self.parseName(name) else { throw RX5Error.parse("unrecognised file name \(name)") }
        guard let start = Self.date(from: n.timestamp, pattern: "yyyy_MMdd_HHmmss", timeZone: timeZone) else {
            throw RX5Error.parse("unparseable timestamp in \(name)")
        }
        self.name = name
        self.fpath = try field("FPATH")
        self.size = size
        self.time = time
        self.attr = attr
        self.lens = n.lens
        self.sequence = n.sequence
        self.timestampKey = n.timestamp
        self.startDate = start
    }

    private static func parseName(_ name: String) -> (timestamp: String, sequence: Int, lens: Lens)? {
        // YYYY_MMDD_HHMMSS_NNNX.TS
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].count == 4, parts[1].count == 4, parts[2].count == 6,
              parts[3].count == 7, parts[3].uppercased().hasSuffix(".TS") else { return nil }
        let tail = parts[3]
        let seqText = tail.prefix(3)
        guard let seq = Int(seqText), seqText.allSatisfy(\.isASCII),
              let lens = Lens(rawValue: String(tail[tail.index(tail.startIndex, offsetBy: 3)]).uppercased())
        else { return nil }
        return ("\(parts[0])_\(parts[1])_\(parts[2])", seq, lens)
    }

    /// Fixed-position numeric parser; `pattern` uses only y/M/d/H/m/s and literal separators.
    private static func date(from text: String, pattern: String, timeZone: TimeZone) -> Date? {
        let t = Array(text.utf8), p = Array(pattern.utf8)
        guard t.count == p.count else { return nil }
        var comps = DateComponents()
        var values: [UInt8: Int] = [:]
        for (c, pc) in zip(t, p) {
            if "yMdHms".utf8.contains(pc) {
                guard (48...57).contains(c) else { return nil }
                values[pc] = (values[pc] ?? 0) * 10 + Int(c - 48)
            } else if c != pc { return nil }
        }
        comps.year = values[UInt8(ascii: "y")]; comps.month = values[UInt8(ascii: "M")]; comps.day = values[UInt8(ascii: "d")]
        comps.hour = values[UInt8(ascii: "H")]; comps.minute = values[UInt8(ascii: "m")]; comps.second = values[UInt8(ascii: "s")]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let date = cal.date(from: comps),
              cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date) == comps else { return nil }
        return date
    }

    private final class ListDelegate: NSObject, XMLParserDelegate {
        var root: String?
        var records: [[String: String]] = []
        private var current: [String: String]?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if root == nil { root = name }
            if name == "File" { current = [:] }
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "File" {
                if let current { records.append(current) }
                current = nil
            } else if current != nil {
                current?[name] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            text = ""
        }
    }
}

/// The front (A) and rear (B) file of one recording segment.
public struct RecordingGroup: Equatable, Sendable, Identifiable {
    public var id: String { timestampKey }
    public let timestampKey: String
    public let startDate: Date
    public let front: RecordingFile?
    public let rear: RecordingFile?
    /// The highest sequence number overall is the segment the recorder is writing right now.
    /// Its Content-Length is not the real length, so it must not be downloaded.
    public let isRecording: Bool

    public var isDownloadable: Bool { !isRecording }
    public var isLocked: Bool { (front?.isLocked ?? false) || (rear?.isLocked ?? false) }
    public var sequence: Int { max(front?.sequence ?? 0, rear?.sequence ?? 0) }

    /// Groups by identical filename timestamp, oldest first by sequence.
    public static func group(_ files: [RecordingFile]) -> [RecordingGroup] {
        let highest = files.map(\.sequence).max()
        var order: [String] = []
        var byKey: [String: [RecordingFile]] = [:]
        for file in files {
            if byKey[file.timestampKey] == nil { order.append(file.timestampKey) }
            byKey[file.timestampKey, default: []].append(file)
        }
        let groups = order.map { key -> RecordingGroup in
            let members = byKey[key]!
            return RecordingGroup(
                timestampKey: key,
                startDate: members[0].startDate,
                front: members.first { $0.lens == .front },
                rear: members.first { $0.lens == .rear },
                isRecording: members.contains { $0.sequence == highest })
        }
        return groups.sorted { $0.sequence < $1.sequence }
    }
}
