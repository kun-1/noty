import AppKit

/// Lightweight offline renderer for the common inline-math forms used in notes.
/// It keeps formulas readable without making a TeX installation a runtime dependency.
struct NotyLatexRenderer: LatexRenderer {
    func render(latex: String, fontSize: CGFloat, theme: MarkdownEditorTheme) -> LatexRenderResult? {
        render(latex: latex, mode: .inline, fontSize: fontSize, theme: theme)
    }

    func render(latex: String, mode: LatexRenderMode, fontSize: CGFloat,
                theme: MarkdownEditorTheme) -> LatexRenderResult? {
        guard let display = Self.displayText(latex), !display.isEmpty else { return nil }
        let font = NSFont(name: "STIXTwoMath-Regular", size: fontSize)
            ?? NSFont(name: "STIXGeneral-Italic", size: fontSize)
            ?? NSFont.systemFont(ofSize: fontSize)
        let color = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? theme.latexDarkModeText : theme.latexLightModeText
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let measured = (display as NSString).size(withAttributes: attributes)
        let size = CGSize(width: max(1, ceil(measured.width + 2)),
                          height: max(1, ceil(font.ascender - font.descender)))
        let image = NSImage(size: size)
        image.lockFocus()
        (display as NSString).draw(at: CGPoint(x: 1, y: max(0, (size.height - measured.height) / 2)),
                                   withAttributes: attributes)
        image.unlockFocus()
        // The fragment expects a positive distance below the text baseline.
        // NSFont.descender is negative; passing it through lifts the formula.
        return LatexRenderResult(image: image, size: size, baselineOffset: -font.descender)
    }

    private static func displayText(_ source: String) -> String? {
        var result = source
        let commands: [(String, String)] = [
            ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"),
            ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"), ("\\pi", "π"),
            ("\\sigma", "σ"), ("\\phi", "φ"), ("\\omega", "ω"), ("\\Delta", "Δ"),
            ("\\Sigma", "Σ"), ("\\Omega", "Ω"), ("\\times", "×"), ("\\cdot", "·"),
            ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠"), ("\\infty", "∞"),
            ("\\pm", "±"), ("\\rightarrow", "→"), ("\\leftarrow", "←"),
        ]
        for (command, symbol) in commands {
            result = result.replacingOccurrences(
                of: NSRegularExpression.escapedPattern(for: command) + #"(?![A-Za-z])"#,
                with: symbol, options: .regularExpression)
        }
        result = result.replacingOccurrences(of: #"\\text\{([^{}]*)\}"#,
                                             with: "$1", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\\frac\{([^{}]*)\}\{([^{}]*)\}"#,
                                             with: "($1)⁄($2)", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\\sqrt\{([^{}]*)\}"#,
                                             with: "√($1)", options: .regularExpression)
        let superscriptSource = result as NSString
        result = replaceMatches(in: result, pattern: #"\^\{([^{}]*)\}|\^([A-Za-z0-9+-])"#) { match in
            let value = (match.range(at: 1).location != NSNotFound
                         ? superscriptSource.substring(with: match.range(at: 1))
                         : superscriptSource.substring(with: match.range(at: 2)))
            return Self.convert(value, using: Self.superscript)
                ?? superscriptSource.substring(with: match.range)
        }
        let subscriptSource = result as NSString
        result = replaceMatches(in: result, pattern: #"_\{([^{}]*)\}|_([A-Za-z0-9+-])"#) { match in
            let value = (match.range(at: 1).location != NSNotFound
                         ? subscriptSource.substring(with: match.range(at: 1))
                         : subscriptSource.substring(with: match.range(at: 2)))
            return Self.convert(value, using: Self.subscriptMap)
                ?? subscriptSource.substring(with: match.range)
        }
        // Unsupported TeX must keep its readable source. Removing unknown
        // commands or flattening unsupported scripts changes the equation.
        guard result.rangeOfCharacter(from: CharacterSet(charactersIn: "\\^_{}")) == nil else { return nil }
        return result
    }

    private static let superscript: [Character: Character] = ["0":"⁰", "1":"¹", "2":"²", "3":"³", "4":"⁴", "5":"⁵", "6":"⁶", "7":"⁷", "8":"⁸", "9":"⁹", "+":"⁺", "-":"⁻", "=":"⁼", "i":"ⁱ", "n":"ⁿ"]
    private static let subscriptMap: [Character: Character] = ["0":"₀", "1":"₁", "2":"₂", "3":"₃", "4":"₄", "5":"₅", "6":"₆", "7":"₇", "8":"₈", "9":"₉", "+":"₊", "-":"₋", "=":"₌", "i":"ᵢ", "n":"ₙ"]

    private static func convert(_ source: String, using table: [Character: Character]) -> String? {
        guard source.allSatisfy({ table[$0] != nil }) else { return nil }
        return String(source.compactMap { table[$0] })
    }

    private static func replaceMatches(in source: String, pattern: String,
                                       replacement: (NSTextCheckingResult) -> String) -> String {
        let ns = source as NSString
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return source }
        var result = source
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)).reversed() {
            let value = replacement(match)
            if let range = Range(match.range, in: result) { result.replaceSubrange(range, with: value) }
        }
        return result
    }
}
