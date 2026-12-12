import Foundation

extension DashManifest {

    // MARK: Helpers

    /// `$RepresentationID$`, `$Number$`, `$Number%05d$`, `$Bandwidth$`, `$Time$` and `$$`.
    static func substitute(_ template: String, track: DashAudioTrack, number: Int?, time: Int64?) throws -> String {
        var output = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "$") {
            output += rest[..<open]
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "$") else {
                output += rest[open...]
                rest = ""
                break
            }
            let token = String(rest[afterOpen..<close])
            rest = rest[rest.index(after: close)...]
            if token.isEmpty {
                output += "$"
                continue
            }
            let name = token.before("%")
            let format = token.contains("%") ? "%" + token.afterLast("%") : nil
            func formatted(_ value: Int64) throws -> String {
                guard let format else { return String(value) }
                // `%05d` style widths only; anything else prints plainly. At most 20: Int64 has
                // 19 digits, and the width is the manifest's own number. A wider one is refused,
                // because clamping it would name a segment the server doesn't publish.
                let digitsOfWidth = format.dropFirst().filter(\.isNumber)
                let width = digitsOfWidth.isEmpty ? 0 : (Int(digitsOfWidth) ?? .max)
                guard width <= 20 else { throw DashManifestError.unsupported("padding width over 20") }
                let digits = String(value)
                return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
            }
            switch name {
            case "RepresentationID": output += track.representationId
            case "Number": output += try number.map { try formatted(Int64($0)) } ?? ""
            case "Time": output += try time.map(formatted) ?? ""
            case "Bandwidth": output += try track.bandwidth.map { try formatted(Int64($0)) } ?? ""
            default: output += "$\(token)$"
            }
        }
        output += rest
        return output
    }

    /// The URL an element's first `BaseURL` names, resolved against `base`; `base` when it has none.
    static func resolve(baseOf element: XMLTree, against base: URL) -> URL {
        guard let text = element.children(named: "BaseURL").first?.text.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty, let url = URL(string: text, relativeTo: base)?.absoluteURL
        else { return base }
        return url
    }

    static func byteRange(_ text: String) -> ClosedRange<Int64>? {
        let parts = text.split(separator: "-")
        guard parts.count == 2, let start = Int64(parts[0]), let end = Int64(parts[1]), end >= start else { return nil }
        return start...end
    }

    /// An ISO-8601 duration (`PT3M48.577S`, `P0DT1H2M3S`) in seconds.
    static func seconds(_ text: String) -> Double? {
        let pattern = Pattern(
            #"^P(?:(\d+(?:\.\d+)?)D)?(?:T(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?)?$"#)
        guard let match = pattern.firstMatch(in: text.trimmingCharacters(in: .whitespaces)) else { return nil }
        let multipliers: [Double] = [86_400, 3_600, 60, 1]
        var total = 0.0
        for (offset, multiplier) in multipliers.enumerated() {
            guard let range = Range(match.range(at: offset + 1), in: text.trimmingCharacters(in: .whitespaces)),
                let value = Double(text.trimmingCharacters(in: .whitespaces)[range])
            else { continue }
            total += value * multiplier
        }
        return total
    }
}

/// A minimal DOM over `XMLParser`: names without namespace prefixes, attributes, text.
final class XMLTree {
    let name: String
    let attributes: [String: String]
    private(set) var elements: [XMLTree] = []
    var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func children(named name: String) -> [XMLTree] { elements.filter { $0.name == name } }

    static func parse(_ data: Data) throws -> XMLTree {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw DashManifestError.unreadable(parser.parserError?.localizedDescription ?? "not XML")
        }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLTree?
        private var stack: [XMLTree] = []

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.afterLast(":")
            let node = XMLTree(name: local, attributes: attributeDict)
            if let parent = stack.last {
                parent.elements.append(node)
            } else {
                root = node
            }
            stack.append(node)
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
        ) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }
    }
}
