import AppKit

/// 只在围栏正文上设置前景色。每个块独立扫描，未闭合的词法单元延续到当前输入末尾。
@MainActor
struct CodeSyntaxHighlighter {
    private enum Language {
        case swift, python, javascript, typescript, json, shell, go, rust, c, java, sql, markup, css, yaml, toml

        init?(_ name: String) {
            switch name.lowercased() {
            case "swift": self = .swift
            case "py", "python", "python3": self = .python
            case "js", "jsx", "javascript", "mjs": self = .javascript
            case "ts", "tsx", "typescript": self = .typescript
            case "json", "jsonc", "json5": self = .json
            case "bash", "sh", "shell", "zsh": self = .shell
            case "go", "golang": self = .go
            case "rs", "rust": self = .rust
            case "c", "cpp", "c++", "h", "hpp": self = .c
            case "java": self = .java
            case "sql", "mysql", "postgresql", "sqlite": self = .sql
            case "html", "xml", "svg": self = .markup
            case "css", "scss": self = .css
            case "yaml", "yml": self = .yaml
            case "toml": self = .toml
            default: return nil
            }
        }

        var usesHashComments: Bool { self == .python || self == .shell || self == .yaml || self == .toml }
        var usesBackticks: Bool { self == .javascript || self == .typescript || self == .go || self == .shell || self == .sql }

        static let keywords: [Language: Set<String>] = {
            let js = "as async await break case catch class const continue debugger default delete do else export extends false finally for from function get if import in instanceof let new null of return set static super switch this throw true try typeof undefined var void while yield"
            let lists: [Language: String] = [
                .swift: "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func get guard if import in init inout internal is lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows return self Self set some static struct subscript super switch throw throws true try typealias var weak where while",
                .python: "and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return True try while with yield",
                .javascript: js,
                .typescript: js + " abstract any boolean declare enum implements infer interface keyof namespace never number private protected public readonly satisfies string type unknown",
                .json: "true false null",
                .shell: "case do done elif else esac exit export fi for function if in local return then until while echo printf read set source unset true false",
                .go: "break case chan const continue default defer else fallthrough false for func go goto if import interface map nil package range return select struct switch true type var bool byte error float32 float64 int int32 int64 rune string uint",
                .rust: "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while bool char str i32 i64 u32 u64 usize f32 f64",
                .c: "auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for goto if inline int long namespace new nullptr private protected public return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void while",
                .java: "abstract boolean break byte case catch char class const continue default do double else enum extends false final finally float for if implements import instanceof int interface long native new null package private protected public record return short static super switch synchronized this throw throws true try var void while",
                .sql: "add all alter and as asc avg begin between by case commit count create database default delete desc distinct drop else end exists false foreign from full group having in index inner insert into is join key left like limit max min not null offset on or order outer primary right select set sum table then true union unique update values when where with",
                .yaml: "true false null yes no on off",
                .toml: "true false inf nan",
            ]
            return lists.mapValues { Set($0.split(separator: " ").map(String.init)) }
        }()
    }

    private static let keyword = color(light: 0xA32269, dark: 0xFF8CC7)
    private static let string = color(light: 0xB63222, dark: 0xFF9981)
    private static let comment = color(light: 0x53695B, dark: 0xA0BAAC)
    private static let number = color(light: 0x154FC7, dark: 0x87B6FF)
    private static let type = color(light: 0x7044A6, dark: 0xD0A6FF)
    private static let key = color(light: 0x006A72, dark: 0x6AD8D6)

    private static func color(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    static func apply(to text: NSMutableAttributedString, language name: String?) {
        guard text.length > 0, let name, let language = Language(name) else { return }
        var scanner = Self(units: Array(text.string.utf16), language: language, keywords: Language.keywords[language] ?? [])
        while scanner.cursor < scanner.units.count {
            let start = scanner.cursor
            if let color = scanner.consumeToken() {
                text.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: scanner.cursor - start))
            }
        }
    }

    // 与 NSAttributedString 共用 UTF-16 坐标。分隔符均为 ASCII，向前查看不会越过流式尾部。
    private let units: [UInt16]
    private let language: Language
    private let keywords: Set<String>
    private var cursor = 0
    private var inTag = false
    private var jsonContainers: [Unicode.Scalar] = []
    private var expectsJSONKey = false

    private func unit(_ index: Int) -> Unicode.Scalar {
        guard units.indices.contains(index) else { return "\0" }
        return Unicode.Scalar(units[index]) ?? "\u{FFFD}"
    }

    private var current: Unicode.Scalar { unit(cursor) }
    private var next: Unicode.Scalar { unit(cursor + 1) }

    private mutating func consumeToken() -> NSColor? {
        let start = cursor
        let first = current
        cursor += 1
        if language == .markup {
            if first == "<" {
                if current == "!", next == "-", unit(cursor + 2) == "-" {
                    cursor += 3
                    while cursor < units.count {
                        if current == "-", next == "-", unit(cursor + 2) == ">" { cursor += 3; break }
                        cursor += 1
                    }
                    return Self.comment
                }
                inTag = true
                if current == "/" || current == "!" || current == "?" { cursor += 1 }
                consumeName()
                return Self.keyword
            }
            if first == ">" { inTag = false }
            guard inTag else { return nil }
        } else if startsLineComment(at: start) {
            while cursor < units.count, current != "\n" { cursor += 1 }
            return Self.comment
        } else if first == "/", current == "*", !language.usesHashComments {
            consumeBlockComment()
            return Self.comment
        }

        if language == .json {
            // 在冒号到达之前即确定键的颜色，数组中的字符串仍按值处理。
            switch first {
            case "{", "[": jsonContainers.append(first); expectsJSONKey = first == "{"
            case "}", "]": _ = jsonContainers.popLast(); expectsJSONKey = false
            case ",": expectsJSONKey = jsonContainers.last == "{"
            case ":": expectsJSONKey = false
            default: break
            }
        }
        if first == "'", language == .rust, current.isNameStart, next != "'" { return nil }
        if first == "\"" || first == "'" || first == "`" && language.usesBackticks {
            consumeString(quote: first)
            return expectsJSONKey || followedByKeySeparator ? Self.key : Self.string
        }
        if first.isDigit || first == "." && current.isDigit {
            consumeNumber(first: first)
            return Self.number
        }
        if first == "#", language == .css, current.properties.isHexDigit {
            while current.properties.isHexDigit { cursor += 1 }
            return Self.number
        }
        if first == "@" || first == "#" && (language == .swift || language == .c)
            || first == "$" && language == .shell, current.isNameStart {
            consumeName()
            return Self.type
        }
        guard first.isNameStart else { return nil }
        consumeName()
        if expectsJSONKey || followedByKeySeparator { return Self.key }
        if language == .markup || language == .css { return nil }
        let word = String(decoding: units[start..<cursor], as: UTF16.self)
        if keywords.contains(language == .sql || language == .yaml ? word.lowercased() : word) { return Self.keyword }
        switch language {
        case .json, .sql, .yaml, .toml, .shell: return nil
        default: return first.properties.isUppercase ? Self.type : nil
        }
    }

    private func startsLineComment(at start: Int) -> Bool {
        switch unit(start) {
        case "#":
            // Shell 的 $#、${#name} 和网址片段都不是注释，YAML 也允许值内出现 #。
            if language == .shell || language == .yaml {
                let previous = unit(start - 1)
                return start == 0 || previous.properties.isWhitespace || language == .shell && ";|&()".unicodeScalars.contains(previous)
            }
            return language.usesHashComments
        case "-": return language == .sql && current == "-"
        case "/": return !language.usesHashComments && language != .sql && language != .css && current == "/"
        default: return false
        }
    }

    private var followedByKeySeparator: Bool {
        let separator: Unicode.Scalar
        switch language {
        case .markup, .toml, .shell: separator = "="
        case .yaml, .css, .javascript, .typescript, .json: separator = ":"
        default: return false
        }
        var end = cursor
        while unit(end) == " " || unit(end) == "\t" { end += 1 }
        return unit(end) == separator
    }

    private mutating func consumeName() {
        let hyphenated = language == .markup || language == .yaml || language == .toml || language == .css
        while current.isNameStart || current.isDigit || hyphenated && current == "-" || language == .markup && current == ":" {
            cursor += 1
        }
    }

    private mutating func consumeBlockComment() {
        let nested = language == .swift || language == .rust
        cursor += 1
        var depth = 1
        while cursor < units.count {
            if current == "*", next == "/" {
                cursor += 2
                depth -= 1
                if depth == 0 { break }
            } else if nested, current == "/", next == "*" {
                cursor += 2
                depth += 1
            } else {
                cursor += 1
            }
        }
    }

    private mutating func consumeString(quote: Unicode.Scalar) {
        let triple = (language == .swift || language == .python || language == .toml || language == .java)
            && current == quote && next == quote
        if triple { cursor += 2 }
        let raw = language == .go && quote == "`" || quote == "'" && (language == .shell || language == .toml || language == .yaml)
        while cursor < units.count {
            let character = current
            cursor += 1
            if character == "\\", !raw, cursor < units.count {
                cursor += 1
            } else if character == quote {
                if triple {
                    guard current == quote, next == quote else { continue }
                    cursor += 2
                } else if language == .sql, current == quote {
                    cursor += 1
                    continue
                }
                break
            }
        }
    }

    private mutating func consumeNumber(first: Unicode.Scalar) {
        if first == "0", current == "x" || current == "X" || current == "b" || current == "B" || current == "o" || current == "O" {
            cursor += 1
            while current.properties.isHexDigit || current == "_" { cursor += 1 }
            return
        }
        while current.isDigit || current == "_" { cursor += 1 }
        if first != ".", current == ".", next.isDigit {
            cursor += 1
            while current.isDigit || current == "_" { cursor += 1 }
        }
        if current == "e" || current == "E" {
            let exponent = cursor + ((next == "+" || next == "-") ? 2 : 1)
            if unit(exponent).isDigit {
                cursor = exponent
                while current.isDigit { cursor += 1 }
            }
        }
    }
}

private extension Unicode.Scalar {
    var isDigit: Bool { self >= "0" && self <= "9" }
    var isNameStart: Bool { self == "_" || self >= "a" && self <= "z" || self >= "A" && self <= "Z" || value >= 128 }
}
