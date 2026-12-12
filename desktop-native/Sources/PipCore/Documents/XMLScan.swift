// A small, exact XML scanner for the parts of Office files we edit. It records byte ranges,
// so an edit replaces only the bytes it means to and leaves every other byte as it was.

struct XMLScan {
    struct Node {
        let name: String
        /// First byte of the start tag.
        let start: Int
        /// One past the start tag's `>`.
        let openEnd: Int
        /// First byte of the end tag (equals `openEnd` for a self-closing element).
        var closeStart: Int
        /// One past the end tag.
        var end: Int
        let selfClosing: Bool
        let parent: Int?
        var children: [Int] = []
    }

    enum Failure: Error { case malformed }

    let bytes: [UInt8]
    private(set) var nodes: [Node] = []
    private(set) var roots: [Int] = []

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        var stack: [Int] = []
        var i = 0
        let n = bytes.count
        func starts(_ s: String, at p: Int) -> Bool {
            let u = Array(s.utf8)
            guard p + u.count <= n else { return false }
            for k in u.indices where bytes[p + k] != u[k] { return false }
            return true
        }
        func find(_ s: String, from p: Int) -> Int? {
            let first = s.utf8.first!
            var q = p
            while q < n {
                if bytes[q] == first && starts(s, at: q) { return q }
                q += 1
            }
            return nil
        }
        while i < n {
            guard bytes[i] == UInt8(ascii: "<") else { i += 1; continue }
            if starts("<!--", at: i) {
                guard let e = find("-->", from: i + 4) else { throw Failure.malformed }
                i = e + 3
            } else if starts("<![CDATA[", at: i) {
                guard let e = find("]]>", from: i + 9) else { throw Failure.malformed }
                i = e + 3
            } else if starts("<?", at: i) {
                guard let e = find("?>", from: i + 2) else { throw Failure.malformed }
                i = e + 2
            } else if starts("<!", at: i) {
                guard let e = find(">", from: i + 2) else { throw Failure.malformed }
                i = e + 1
            } else if starts("</", at: i) {
                guard let e = find(">", from: i + 2), let open = stack.popLast() else { throw Failure.malformed }
                let name = Self.name(bytes, from: i + 2)
                guard name == nodes[open].name else { throw Failure.malformed }
                nodes[open].closeStart = i
                nodes[open].end = e + 1
                i = e + 1
            } else {
                // Start tag: find the closing '>' outside quoted attribute values.
                var q = i + 1
                var quote: UInt8?
                while q < n {
                    let c = bytes[q]
                    if let qq = quote { if c == qq { quote = nil } }
                    else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") { quote = c }
                    else if c == UInt8(ascii: ">") { break }
                    q += 1
                }
                guard q < n else { throw Failure.malformed }
                let selfClosing = bytes[q - 1] == UInt8(ascii: "/")
                let name = Self.name(bytes, from: i + 1)
                guard !name.isEmpty else { throw Failure.malformed }
                let index = nodes.count
                nodes.append(Node(name: name, start: i, openEnd: q + 1, closeStart: q + 1, end: q + 1,
                                  selfClosing: selfClosing, parent: stack.last))
                if let p = stack.last { nodes[p].children.append(index) } else { roots.append(index) }
                if !selfClosing { stack.append(index) }
                i = q + 1
            }
        }
        guard stack.isEmpty else { throw Failure.malformed }
    }

    private static func name(_ bytes: [UInt8], from p: Int) -> String {
        var q = p
        while q < bytes.count {
            let c = bytes[q]
            if c == UInt8(ascii: " ") || c == UInt8(ascii: ">") || c == UInt8(ascii: "/")
                || c == 0x09 || c == 0x0A || c == 0x0D { break }
            q += 1
        }
        return String(decoding: bytes[p..<q], as: UTF8.self)
    }

    // MARK: Queries

    func children(_ node: Int, named name: String) -> [Int] {
        nodes[node].children.filter { nodes[$0].name == name }
    }

    func child(_ node: Int, named name: String) -> Int? { children(node, named: name).first }

    /// Every element with this name, in document order.
    func all(named name: String) -> [Int] { nodes.indices.filter { nodes[$0].name == name } }

    /// Descendants with this name, in document order, not entering elements named in `skipping`.
    func descendants(_ node: Int, named name: String, skipping: Set<String> = []) -> [Int] {
        var out: [Int] = []
        func walk(_ k: Int) {
            for c in nodes[k].children {
                if skipping.contains(nodes[c].name) { continue }
                if nodes[c].name == name { out.append(c) }
                walk(c)
            }
        }
        walk(node)
        return out
    }

    func hasAncestor(_ node: Int, named name: String) -> Bool {
        var p = nodes[node].parent
        while let k = p {
            if nodes[k].name == name { return true }
            p = nodes[k].parent
        }
        return false
    }

    /// Raw bytes of the whole element.
    func raw(_ node: Int) -> [UInt8] { Array(bytes[nodes[node].start..<nodes[node].end]) }

    /// Raw bytes of the start tag.
    func openTag(_ node: Int) -> [UInt8] { Array(bytes[nodes[node].start..<nodes[node].openEnd]) }

    /// Unescaped character content directly between the tags (for leaf elements like <t> and <v>).
    func text(_ node: Int) -> String {
        let m = nodes[node]
        guard !m.selfClosing else { return "" }
        return Self.unescape(String(decoding: bytes[m.openEnd..<m.closeStart], as: UTF8.self))
    }

    /// An attribute's unescaped value. `name` matches exactly, or after any prefix when it starts with ":".
    func attribute(_ node: Int, _ name: String) -> String? {
        Self.attributes(openTag(node))[name].map(Self.unescape) ?? {
            guard name.hasPrefix(":") else { return nil }
            return Self.attributes(openTag(node)).first { $0.key.hasSuffix(name) }.map { Self.unescape($0.value) }
        }()
    }

    static func attributes(_ tag: [UInt8]) -> [String: String] {
        let s = String(decoding: tag, as: UTF8.self)
        var out: [String: String] = [:]
        var chars = Substring(s)
        // Skip '<' and the element name.
        while let c = chars.first, c != " " && c != "\t" && c != "\n" && c != "\r" && c != ">" && c != "/" {
            chars.removeFirst()
        }
        while true {
            while let c = chars.first, c == " " || c == "\t" || c == "\n" || c == "\r" { chars.removeFirst() }
            guard let eq = chars.firstIndex(of: "=") else { break }
            let key = chars[..<eq].trimmingCharacters(in: " \t\r\n")
            chars = chars[chars.index(after: eq)...]
            while let c = chars.first, c == " " || c == "\t" { chars.removeFirst() }
            guard let q = chars.first, q == "\"" || q == "'" else { break }
            chars.removeFirst()
            guard let close = chars.firstIndex(of: q) else { break }
            out[key] = String(chars[..<close])
            chars = chars[chars.index(after: close)...]
        }
        return out
    }

    // MARK: Escaping

    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[amp...]
            guard let semi = rest.firstIndex(of: ";"), rest.distance(from: rest.startIndex, to: semi) <= 10 else {
                out += "&"
                rest = rest.dropFirst()
                continue
            }
            let entity = rest[rest.index(after: rest.startIndex)..<semi]
            var scalar: String?
            switch entity {
            case "amp": scalar = "&"
            case "lt": scalar = "<"
            case "gt": scalar = ">"
            case "quot": scalar = "\""
            case "apos": scalar = "'"
            default:
                if entity.hasPrefix("#x") || entity.hasPrefix("#X"), let v = UInt32(entity.dropFirst(2), radix: 16),
                   let u = Unicode.Scalar(v) { scalar = String(Character(u)) }
                else if entity.hasPrefix("#"), let v = UInt32(entity.dropFirst()), let u = Unicode.Scalar(v) {
                    scalar = String(Character(u))
                }
            }
            if let scalar {
                out += scalar
                rest = rest[rest.index(after: semi)...]
            } else {
                out += "&"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(c)
            }
        }
        return out
    }
}

private extension Substring {
    func trimmingCharacters(in set: String) -> String {
        var s = self
        while let c = s.first, set.contains(c) { s.removeFirst() }
        while let c = s.last, set.contains(c) { s.removeLast() }
        return String(s)
    }
}

/// Splice byte ranges. Ranges must not overlap; they are applied from the back.
func splice(_ bytes: [UInt8], _ edits: [(range: Range<Int>, with: [UInt8])]) -> [UInt8] {
    var out = bytes
    for e in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
        out.replaceSubrange(e.range, with: e.with)
    }
    return out
}
