import Foundation

public enum TokenKind: String {
    case comment, string, keyword, number, type, heading, link, emphasis
}

public struct SyntaxToken: Equatable {
    public var range: NSRange
    public var kind: TokenKind

    public init(range: NSRange, kind: TokenKind) {
        self.range = range
        self.kind = kind
    }
}

/// How to colour one language. Programming languages are scanned character by character;
/// markup formats are described by a list of patterns.
public struct LanguageDefinition {
    public var name: String
    var lineComments: [String] = []
    var blockComments: [(open: String, close: String)] = []
    /// Quote characters whose strings end at the end of the line.
    var lineStrings: [String] = ["\"", "'"]
    /// Quote sequences whose strings may span lines.
    var multilineStrings: [String] = []
    var keywords: Set<String> = []
    var keywordsIgnoreCase = false
    /// Colour words that start with a capital letter as type names.
    var capitalisedTypes = false
    /// Patterns applied in order. A later pattern never colours text an earlier one claimed.
    var patterns: [(pattern: String, kind: TokenKind)] = []
    var scan = true
}

public enum Languages {
    private static func words(_ s: String) -> Set<String> {
        Set(s.split(separator: " ").map(String.init))
    }

    private static let cLike = "if else for while do switch case default break continue return goto sizeof struct union enum typedef static const extern inline void int char short long float double signed unsigned volatile register auto true false NULL nullptr bool"

    static let swift = LanguageDefinition(
        name: "Swift", lineComments: ["//"], blockComments: [("/*", "*/")], lineStrings: ["\""], multilineStrings: ["\"\"\""],
        keywords: words("actor any as associatedtype async await break case catch class continue convenience default defer deinit didSet do dynamic else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let mutating nil nonisolated nonmutating open operator optional override postfix precedencegroup prefix private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet"),
        capitalisedTypes: true)

    static let python = LanguageDefinition(
        name: "Python", lineComments: ["#"], multilineStrings: ["\"\"\"", "'''"],
        keywords: words("False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal not or pass raise return try while with yield self"))

    static let javascript = LanguageDefinition(
        name: "JavaScript", lineComments: ["//"], blockComments: [("/*", "*/")], multilineStrings: ["`"],
        keywords: words("abstract any as async await boolean break case catch class const constructor continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface is keyof let module namespace never new null number object of private protected public readonly return set static string super switch symbol this throw true try type typeof undefined unknown var void while with yield"),
        capitalisedTypes: true)

    static let java = LanguageDefinition(
        name: "Java", lineComments: ["//"], blockComments: [("/*", "*/")], multilineStrings: ["\"\"\""],
        keywords: words("abstract assert boolean break byte case catch char class const continue data default do double else enum extends false final finally float for fun if implements import in instanceof int interface internal is long native new null object open override package private protected public record return sealed short static super suspend switch synchronized this throw throws transient true try val var void volatile when while"),
        capitalisedTypes: true)

    static let c = LanguageDefinition(
        name: "C / C++", lineComments: ["//"], blockComments: [("/*", "*/")],
        keywords: words(cLike + " class namespace template typename public private protected virtual override final new delete this throw try catch using operator friend explicit constexpr noexcept decltype static_cast dynamic_cast const_cast reinterpret_cast id self super nil YES NO"),
        patterns: [(#"(?m)^[ \t]*#[ \t]*\w+"#, .keyword), (#"@(?:interface|implementation|end|property|protocol|class|selector|synthesize|import|autoreleasepool)\b"#, .keyword)])

    static let csharp = LanguageDefinition(
        name: "C#", lineComments: ["//"], blockComments: [("/*", "*/")],
        keywords: words(cLike + " abstract as async await base class delegate event explicit finally fixed foreach get implicit in interface internal is lock namespace new null object operator out override params private protected public readonly record ref sealed set string this throw try catch using var virtual where yield"),
        capitalisedTypes: true)

    static let go = LanguageDefinition(
        name: "Go", lineComments: ["//"], blockComments: [("/*", "*/")], multilineStrings: ["`"],
        keywords: words("break case chan const continue default defer else fallthrough false for func go goto if import interface map nil package range return select struct switch true type var string int int64 int32 uint float64 bool byte rune error any"))

    static let rust = LanguageDefinition(
        name: "Rust", lineComments: ["//"], blockComments: [("/*", "*/")], lineStrings: [], multilineStrings: ["\""],
        keywords: words("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
        capitalisedTypes: true)

    static let ruby = LanguageDefinition(
        name: "Ruby", lineComments: ["#"], blockComments: [("=begin", "=end")],
        keywords: words("alias and begin break case class def defined do else elsif end ensure false for if in module next nil not or redo require rescue retry return self super then true undef unless until when while yield attr_accessor attr_reader attr_writer puts"))

    static let php = LanguageDefinition(
        name: "PHP", lineComments: ["//", "#"], blockComments: [("/*", "*/")],
        keywords: words("abstract and array as break case catch class clone const continue declare default do echo else elseif empty enum extends false final finally fn for foreach function global if implements include instanceof interface isset list match namespace new null or print private protected public readonly require return static switch throw trait true try unset use var while yield"))

    static let shell = LanguageDefinition(
        name: "Shell", lineComments: ["#"], lineStrings: [], multilineStrings: ["\"", "'"],
        keywords: words("if then else elif fi for in do done while until case esac function return exit export local readonly set unset shift source alias echo cd eval exec trap true false"),
        patterns: [(#"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?|\$[0-9@#?*!$]"#, .type)])

    static let sql = LanguageDefinition(
        name: "SQL", lineComments: ["--"], blockComments: [("/*", "*/")], lineStrings: ["'"],
        keywords: words("add all alter and as asc begin between by case check column commit constraint create cross database default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references right rollback select set table then union unique update values view when where with true false integer int text varchar real blob boolean timestamp"),
        keywordsIgnoreCase: true)

    static let css = LanguageDefinition(
        name: "CSS", lineComments: [], blockComments: [("/*", "*/")],
        keywords: [],
        patterns: [(#"(?m)^[^{}\n;]+(?=\s*\{)"#, .keyword), (#"[\w-]+(?=\s*:)"#, .type), (#"#[0-9a-fA-F]{3,8}\b"#, .number)])

    static let lua = LanguageDefinition(
        name: "Lua", lineComments: ["--"], blockComments: [("--[[", "]]")],
        keywords: words("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"))

    static let json = LanguageDefinition(
        name: "JSON", lineStrings: [],
        patterns: [
            (#""(?:[^"\\\n]|\\.)*"(?=\s*:)"#, .keyword),
            (#""(?:[^"\\\n]|\\.)*""#, .string),
            (#"\b(?:true|false|null)\b"#, .type),
            (#"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, .number),
        ],
        scan: false)

    static let yaml = LanguageDefinition(
        name: "YAML", lineStrings: [],
        patterns: [
            (#"(?m)(?:^|\s)#.*$"#, .comment),
            (#""(?:[^"\\\n]|\\.)*"|'[^'\n]*'"#, .string),
            (#"(?m)^\s*(?:-\s+)?[\w.\-/ ]+?(?=:(?:\s|$))"#, .keyword),
            (#"\b(?:true|false|null|yes|no|on|off)\b"#, .type),
            (#"\b\d+(?:\.\d+)?\b"#, .number),
        ],
        scan: false)

    static let toml = LanguageDefinition(
        name: "Config", lineStrings: [],
        patterns: [
            (#"(?m)^\s*[#;].*$|\s#.*$"#, .comment),
            (#""(?:[^"\\\n]|\\.)*"|'[^'\n]*'"#, .string),
            (#"(?m)^\s*\[[^\]\n]*\]+"#, .type),
            (#"(?m)^\s*[\w.\-]+(?=\s*=)"#, .keyword),
            (#"\b(?:true|false)\b"#, .type),
            (#"\b\d+(?:\.\d+)?\b"#, .number),
        ],
        scan: false)

    static let markup = LanguageDefinition(
        name: "HTML / XML", lineStrings: [],
        patterns: [
            (#"(?s)<!--.*?-->"#, .comment),
            (#""[^"\n]*"|'[^'\n]*'"#, .string),
            (#"</?[A-Za-z][\w:.\-]*|/?>"#, .keyword),
            (#"\b[\w:.\-]+(?==)"#, .type),
            (#"&[#\w]+;"#, .number),
        ],
        scan: false)

    static let markdown = LanguageDefinition(
        name: "Markdown", lineStrings: [],
        patterns: [
            (#"(?ms)^ {0,3}(```|~~~).*?^ {0,3}\1[ \t]*$"#, .string),
            (#"(?s)<!--.*?-->"#, .comment),
            (#"(?m)^ {0,3}#{1,6}\s.*$"#, .heading),
            (#"`[^`\n]+`"#, .string),
            (#"!?\[[^\]\n]*\]\([^)\n]*\)|https?://[^\s<>)]+"#, .link),
            (#"(?m)^\s*(?:[-*+]|\d+[.)])\s"#, .keyword),
            (#"(?m)^\s*>.*$"#, .comment),
            (#"\*\*[^*\n]+\*\*|__[^_\n]+__"#, .emphasis),
        ],
        scan: false)

    static let dockerfile = LanguageDefinition(
        name: "Dockerfile", lineComments: ["#"],
        keywords: words("FROM RUN CMD LABEL MAINTAINER EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL HEALTHCHECK SHELL AS"))

    static let makefile = LanguageDefinition(
        name: "Makefile", lineComments: ["#"],
        keywords: words("ifeq ifneq ifdef ifndef else endif include define endef export unexport override"),
        patterns: [(#"(?m)^[\w.\-/%$(){} ]+(?=:(?!=))"#, .keyword), (#"\$[({][^)}\n]*[)}]|\$[@<^?*%]"#, .type)])

    private static let byExtension: [String: LanguageDefinition] = {
        var map: [String: LanguageDefinition] = [:]
        func add(_ language: LanguageDefinition, _ extensions: String) {
            for ext in extensions.split(separator: " ") { map[String(ext)] = language }
        }
        add(swift, "swift")
        add(python, "py pyw pyi")
        add(javascript, "js mjs cjs jsx ts tsx mts cts")
        add(java, "java kt kts scala groovy gradle")
        add(c, "c h cc cpp cxx hpp hh m mm")
        add(csharp, "cs")
        add(go, "go")
        add(rust, "rs")
        add(ruby, "rb rake gemspec")
        add(php, "php")
        add(shell, "sh bash zsh fish command env")
        add(sql, "sql")
        add(css, "css scss less")
        add(lua, "lua")
        add(json, "json jsonc json5 geojson ipynb webmanifest")
        add(yaml, "yml yaml")
        add(toml, "toml ini cfg conf properties editorconfig")
        add(markup, "html htm xhtml xml svg plist vue xib storyboard")
        add(markdown, "md markdown mdown mkd mdx")
        return map
    }()

    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx"]

    /// The language for a file, judged by its name. Nil means plain text.
    public static func language(forFileNamed name: String) -> LanguageDefinition? {
        let lower = name.lowercased()
        if lower == "dockerfile" || lower.hasPrefix("dockerfile.") { return dockerfile }
        if lower == "makefile" || lower == "gnumakefile" || lower.hasSuffix(".mk") { return makefile }
        if [".zshrc", ".bashrc", ".bash_profile", ".zprofile", ".profile", ".env"].contains(lower) { return shell }
        // .env.local, .env.example, production.env and the like.
        if lower.hasPrefix(".env.") || lower.hasSuffix(".env") { return shell }
        if lower == "gemfile" || lower == "rakefile" || lower == "podfile" { return ruby }
        let ext = (lower as NSString).pathExtension
        return byExtension[ext]
    }

    public static func isMarkdown(fileNamed name: String) -> Bool {
        markdownExtensions.contains((name.lowercased() as NSString).pathExtension)
    }
}

public enum SyntaxHighlighter {
    /// The coloured spans of `text`, in order and never overlapping. Ranges count UTF-16 units, as NSString does.
    public static func tokens(in text: String, language: LanguageDefinition) -> [SyntaxToken] {
        let scanned = language.scan ? scan(text, language) : []
        guard !language.patterns.isEmpty else { return scanned }

        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        // Comments and strings found by the scanner always win; patterns colour what is left.
        var tokens = scanned.filter { $0.kind == .comment || $0.kind == .string }
        var claimed = [Bool](repeating: false, count: ns.length)
        func claim(_ r: NSRange) {
            for i in r.location..<(r.location + r.length) { claimed[i] = true }
        }
        func isFree(_ r: NSRange) -> Bool {
            for i in r.location..<(r.location + r.length) where claimed[i] { return false }
            return true
        }
        for t in tokens { claim(t.range) }
        for (pattern, kind) in language.patterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            for m in re.matches(in: text, range: whole) where m.range.length > 0 && isFree(m.range) {
                claim(m.range)
                tokens.append(SyntaxToken(range: m.range, kind: kind))
            }
        }
        // The scanner's keywords, numbers and types stay wherever no pattern claimed them.
        for t in scanned where t.kind != .comment && t.kind != .string && isFree(t.range) {
            tokens.append(t)
        }
        return tokens.sorted { $0.range.location < $1.range.location }
    }

    private static func scan(_ text: String, _ language: LanguageDefinition) -> [SyntaxToken] {
        let u = Array(text.utf16)
        let n = u.count
        var tokens: [SyntaxToken] = []
        var i = 0

        let newline: UInt16 = 10, backslash: UInt16 = 92
        func units(_ s: String) -> [UInt16] { Array(s.utf16) }
        func starts(_ pattern: [UInt16], at index: Int) -> Bool {
            guard !pattern.isEmpty, index + pattern.count <= n else { return false }
            for k in 0..<pattern.count where u[index + k] != pattern[k] { return false }
            return true
        }
        func isIdentStart(_ c: UInt16) -> Bool {
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36 || c > 127
        }
        func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
        func isIdent(_ c: UInt16) -> Bool { isIdentStart(c) || isDigit(c) }

        let lineComments = language.lineComments.map(units)
        let blockComments = language.blockComments.map { (units($0.open), units($0.close)) }
        // Longest first, so `"""` wins over `"`.
        let multiline = language.multilineStrings.map(units).sorted { $0.count > $1.count }
        let lineStrings = language.lineStrings.map(units)
        let keywords = language.keywordsIgnoreCase ? Set(language.keywords.map { $0.lowercased() }) : language.keywords

        scanning: while i < n {
            let c = u[i]

            for (open, close) in blockComments where starts(open, at: i) {
                var j = i + open.count
                while j < n, !starts(close, at: j) { j += 1 }
                j = min(n, j + close.count)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .comment))
                i = j
                continue scanning
            }
            for open in lineComments where starts(open, at: i) {
                var j = i
                while j < n, u[j] != newline { j += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .comment))
                i = j
                continue scanning
            }
            for quote in multiline where starts(quote, at: i) {
                var j = i + quote.count
                while j < n, !starts(quote, at: j) {
                    j += (u[j] == backslash) ? 2 : 1
                }
                j = min(n, j + quote.count)
                tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .string))
                i = j
                continue scanning
            }
            for quote in lineStrings where starts(quote, at: i) {
                var j = i + quote.count
                var closed = false
                while j < n, u[j] != newline {
                    if u[j] == backslash { j += 2; continue }
                    if starts(quote, at: j) { j += quote.count; closed = true; break }
                    j += 1
                }
                j = min(n, j)
                // An apostrophe with no partner on the line is punctuation, not the start of a string.
                if closed {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .string))
                    i = j
                } else {
                    i += quote.count
                }
                continue scanning
            }
            if isDigit(c) {
                var j = i + 1
                while j < n, isIdent(u[j]) || u[j] == 46 { j += 1 }
                if j > i, u[j - 1] == 46 { j -= 1 }
                tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .number))
                i = j
                continue
            }
            if isIdentStart(c) {
                var j = i + 1
                while j < n, isIdent(u[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(u[i..<j]), count: j - i)
                if keywords.contains(language.keywordsIgnoreCase ? word.lowercased() : word) {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .keyword))
                } else if language.capitalisedTypes, c >= 65, c <= 90, j - i > 1 {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .type))
                }
                i = j
                continue
            }
            i += 1
        }
        return tokens
    }
}
