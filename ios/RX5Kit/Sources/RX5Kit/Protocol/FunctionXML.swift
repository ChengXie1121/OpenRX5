import Foundation

/// Answer to a single-value command (`<Function><Cmd/><Status/><Value/><String/></Function>`).
public struct FunctionResponse: Equatable, Sendable {
    public let cmd: Int
    public let status: Int
    public let value: String?
    public let string: String?

    public var intValue: Int64? { value.flatMap { Int64($0) } }

    /// Parses the generic shape. A 3014-style document (repeated Cmd/Status) is rejected so a
    /// settings dump can never be mistaken for a single answer.
    public static func parse(_ data: Data) throws -> FunctionResponse {
        let doc = try XMLLeaves.parse(data, expectedRoot: "Function")
        var cmd: Int?, status: Int?, value: String?, string: String?
        for leaf in doc.leaves {
            switch leaf.name {
            case "Cmd":
                guard cmd == nil else { throw RX5Error.parse("repeated <Cmd>") }
                cmd = Int(leaf.text)
                guard cmd != nil else { throw RX5Error.parse("non-numeric <Cmd>: \(leaf.text)") }
            case "Status":
                guard status == nil else { throw RX5Error.parse("repeated <Status>") }
                status = Int(leaf.text)
                guard status != nil else { throw RX5Error.parse("non-numeric <Status>: \(leaf.text)") }
            case "Value": value = leaf.text
            case "String": string = leaf.text
            default: continue
            }
        }
        guard let cmd, let status else { throw RX5Error.parse("missing <Cmd> or <Status>") }
        return FunctionResponse(cmd: cmd, status: status, value: value, string: string)
    }
}

/// 3014 answer: `<Cmd>` / `<Status>` pairs without a wrapping element, e.g. 2003 -> 1.
public enum SettingsXML {
    public static func parse(_ data: Data) throws -> [String: String] {
        let doc = try XMLLeaves.parse(data, expectedRoot: "Function")
        var result: [String: String] = [:]
        var pendingCmd: String?
        for leaf in doc.leaves {
            switch leaf.name {
            case "Cmd":
                guard pendingCmd == nil else { throw RX5Error.parse("<Cmd> \(pendingCmd!) has no <Status>") }
                pendingCmd = leaf.text
            case "Status":
                guard let cmd = pendingCmd else { throw RX5Error.parse("<Status> without <Cmd>") }
                guard result[cmd] == nil else { throw RX5Error.parse("duplicate setting \(cmd)") }
                result[cmd] = leaf.text
                pendingCmd = nil
            default: continue
            }
        }
        if let pendingCmd { throw RX5Error.parse("<Cmd> \(pendingCmd) has no <Status>") }
        guard !result.isEmpty else { throw RX5Error.parse("no settings found") }
        return result
    }
}

/// Minimal flattening of the recorder's XML: every element that contains only text.
struct XMLLeaves {
    struct Leaf { let name: String; let text: String }
    let leaves: [Leaf]

    static func parse(_ data: Data, expectedRoot: String) throws -> XMLLeaves {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw RX5Error.parse("invalid XML: \(parser.parserError?.localizedDescription ?? "unknown")")
        }
        guard delegate.root == expectedRoot else {
            throw RX5Error.parse("unexpected root element <\(delegate.root ?? "none")>")
        }
        return XMLLeaves(leaves: delegate.leaves)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var root: String?
        var leaves: [Leaf] = []
        private var text = ""
        private var hasChildElement: [Bool] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if root == nil { root = name }
            if !hasChildElement.isEmpty { hasChildElement[hasChildElement.count - 1] = true }
            hasChildElement.append(false)
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let hadChildren = hasChildElement.removeLast()
            if !hadChildren {
                leaves.append(Leaf(name: name, text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            text = ""
        }
    }
}
