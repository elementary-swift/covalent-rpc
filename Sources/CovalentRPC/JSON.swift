import Serialization

/// Steps through JSON by its structure only: where values start and end, without decoding them.
struct JSONScanner: ~Escapable {
    private let bytes: Span<UInt8>
    /// Where the scanner is. Whitespace is skipped only as it moves on.
    private(set) var position: Int

    @_lifetime(copy bytes)
    init(_ bytes: Span<UInt8>, from position: Int = 0) {
        self.bytes = bytes
        self.position = position
    }

    /// The next byte that isn't whitespace, without moving past it.
    mutating func peek() -> UInt8? {
        while position < bytes.count, bytes[position].isJSONWhitespace { position += 1 }
        return position < bytes.count ? bytes[position] : nil
    }

    /// Whether only whitespace is left.
    mutating func isAtEnd() -> Bool {
        peek() == nil
    }

    /// Moves past `byte` if it comes next.
    mutating func skip(_ byte: UInt8) -> Bool {
        guard peek() == byte else { return false }
        position += 1
        return true
    }

    /// Moves past `null` if it comes next.
    mutating func skipNull() -> Bool {
        guard peek() == UInt8(ascii: "n"), position + 4 <= bytes.count,
            bytes[position + 1] == UInt8(ascii: "u"), bytes[position + 2] == UInt8(ascii: "l"),
            bytes[position + 3] == UInt8(ascii: "l")
        else { return false }
        position += 4
        return true
    }

    /// Moves past the next value, and returns where its bytes are. `nil` for a value that is cut
    /// off, or missing. Brackets of either kind only count depth; the decoder checks the value.
    mutating func skipValue() -> Range<Int>? {
        guard peek() != nil else { return nil }
        let start = position
        var depth = 0
        while position < bytes.count {
            switch bytes[position] {
            case .quote:
                guard skipString() else { return nil }
                if depth == 0 { return start..<position }
                continue
            case .openBracket, .openBrace:
                depth += 1
            case .closeBracket, .closeBrace:
                if depth == 0 { return position > start ? start..<position : nil }
                depth -= 1
                if depth == 0 {
                    position += 1
                    return start..<position
                }
            case .comma where depth == 0:
                return position > start ? start..<position : nil
            case let byte where depth == 0 && byte.isJSONWhitespace:
                return start..<position
            default:
                break
            }
            position += 1
        }
        return depth == 0 && position > start ? start..<position : nil
    }

    /// Moves past the string whose opening quote is next. `false` for one that is cut off.
    private mutating func skipString() -> Bool {
        position += 1
        while position < bytes.count {
            switch bytes[position] {
            case .quote:
                position += 1
                return true
            case .backslash:
                position += 2
            default:
                position += 1
            }
        }
        return false
    }
}

extension UInt8 {
    fileprivate static let quote = UInt8(ascii: "\"")
    fileprivate static let backslash = UInt8(ascii: "\\")
    static let comma = UInt8(ascii: ",")
    static let openBracket = UInt8(ascii: "[")
    static let closeBracket = UInt8(ascii: "]")
    static let openBrace = UInt8(ascii: "{")
    fileprivate static let closeBrace = UInt8(ascii: "}")

    fileprivate var isJSONWhitespace: Bool {
        self == 0x20 || self == 0x0A || self == 0x0D || self == 0x09
    }
}

extension [UInt8] {
    init(copying bytes: Span<UInt8>) {
        self.init(capacity: bytes.count) { output in
            for index in bytes.indices { output.append(bytes[index]) }
        }
    }

    mutating func append(copying bytes: Span<UInt8>) {
        reserveCapacity(count + bytes.count)
        for index in bytes.indices { append(bytes[index]) }
    }
}

extension GrowableSerializationBytes {
    init(copying bytes: Span<UInt8>) {
        self.init(capacity: bytes.count)
        append(bytes.bytes)
    }
}
