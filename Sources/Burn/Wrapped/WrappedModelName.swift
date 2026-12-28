import Foundation

/// A model as Wrapped names it: "Opus 5.5" whether it ran in Claude Code, Cursor or Antigravity.
struct WrappedModel: Hashable, Sendable {
    let name: String
    /// Whose color and logo it takes: the maker's when Burn knows it, else the tool it ran in.
    let provider: ProviderID

    /// Nil for records without a usable model name.
    init?(raw: String, ranIn tool: ProviderID) {
        // Drops vendor prefixes and "[1m]"-style variants.
        var id = ModelRates.bareName(ModelRates.stripVariantSuffix(ModelRates.normalizeKey(raw)))
        // These two put the effort in the name ("-thinking-high"). Elsewhere "-max" can be part of it.
        if tool == .cursor || tool == .antigravity { id = ModelRates.bareName(CursorUsage.rateModel(for: id)) }
        // Bedrock names carry a region and a vendor: "us.anthropic.claude-x".
        if let vendor = id.range(of: "anthropic.") { id = String(id[vendor.upperBound...]) }
        // A fine-tune is "ft:base:company::id". The company's name has no place on a card to share.
        if id.hasPrefix("ft:") { id = id.split(separator: ":").dropFirst().first.map(String.init) ?? "" }
        // Vertex adds the release after an at sign: "claude-opus-4-5@20251101".
        id = String(id.prefix { $0 != "@" })
        guard !id.isEmpty, id != "unknown", !id.hasPrefix("<") else { return nil }
        if id == "default" || id == "auto" {
            name = "\(tool.name) Auto"
            provider = tool
            return
        }
        var parts = id.split(separator: "-").map(String.init)
        // Release dates: "claude-haiku-4-5-20251001".
        parts.removeAll { $0.count == 8 && $0.allSatisfy(\.isNumber) }
        let isVersion = { (s: String) in s.first?.isNumber == true && s.allSatisfy { $0.isNumber || $0 == "." } }
        let words = { (list: [String]) in list.filter { !isVersion($0) }.map(\.capitalized) }
        guard let family = parts.first else { return nil }
        switch family {
        case "claude":
            // Bedrock ends the id with a revision: "-v1:0".
            let rest = parts.dropFirst().filter { $0.wholeMatch(of: /v\d+(:\d+)?/) == nil }
            name = (words(rest) + [rest.filter(isVersion).joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
            provider = .claude
        case "gpt":
            let rest = Array(parts.dropFirst())
            name = (["GPT" + (rest.first.map { "-\($0)" } ?? "")] + rest.dropFirst().map(\.capitalized)).joined(separator: " ")
            provider = .codex
        default:
            name = parts.map { isVersion($0) ? $0 : $0.capitalized }.joined(separator: " ")
            provider = family == "gemini" ? .antigravity : family == "codex" ? .codex : tool
        }
        if name.isEmpty { return nil }
    }
}
