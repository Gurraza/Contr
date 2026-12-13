import AppKit

// MARK: - Universal Usage Models

enum UsageProvider: String, CaseIterable, Hashable {
    case claude = "claude"
    case agyGemini = "agyGemini"
    case agyClaudeGPT = "agyClaudeGPT"

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .agyGemini: return "Antigravity · Gemini"
        case .agyClaudeGPT: return "Antigravity · Claude & GPT"
        }
    }

    var shortName: String {
        switch self {
        case .claude: return "Claude"
        case .agyGemini: return "Gemini"
        case .agyClaudeGPT: return "Claude & GPT"
        }
    }

    var primaryWindowLabel: String { "5h" }

    var secondaryWindowLabel: String {
        switch self {
        case .claude: return "7d"
        case .agyGemini, .agyClaudeGPT: return "Weekly"
        }
    }

    var statusItemAutosaveName: String {
        "com.gurraza.Contr.\(rawValue)"
    }

    var gaugeArcColor: NSColor {
        switch self {
        case .claude: return claudeGreen
        case .agyGemini: return agyBlue
        case .agyClaudeGPT: return agyPurple
        }
    }

    var linearBarColor: NSColor {
        switch self {
        case .claude: return claudeBarColor
        case .agyGemini: return agyBlueBarColor
        case .agyClaudeGPT: return agyPurpleBarColor
        }
    }

    var serviceIcon: NSImage? {
        switch self {
        case .claude: return claudeIconImage
        case .agyGemini, .agyClaudeGPT: return agyIconImage
        }
    }

    var isAntigravity: Bool {
        switch self {
        case .claude: return false
        case .agyGemini, .agyClaudeGPT: return true
        }
    }
}

struct QuotaWindow {
    let label: String
    let utilization: Double?   // 0...100
    let resetsAt: String?      // ISO 8601 string

    var fraction: Double? {
        utilization.map { $0 / 100.0 }
    }
}

struct ProviderQuota {
    let fiveHour: QuotaWindow
    let sevenDay: QuotaWindow
    let updatedAt: Date
}

enum UsageError: Error {
    case noToken
    case http(Int)
    case rateLimited(retryAt: Date?)
    case subscriptionInactive(String)
    case other(String)

    func message(for provider: UsageProvider) -> String {
        switch self {
        case .noToken:
            return provider.isAntigravity
                ? "No Antigravity login found"
                : "No Claude Code login found"
        case .http(401):
            return provider.isAntigravity
                ? "Token expired – run `agy` to refresh"
                : "Token expired – run `claude auth login`"
        case .rateLimited(let retryAt):
            if let until = retryAt {
                return "Rate limited – retrying \(UsageFormatter.timeString(from: until))"
            }
            return "Rate limited – retrying later"
        case .subscriptionInactive(let msg):
            return msg
        case .http(let code):
            return "HTTP error \(code)"
        case .other(let msg):
            return msg
        }
    }
}

enum ProviderStatus {
    case loading
    case loaded(ProviderQuota)
    case error(UsageError, cached: ProviderQuota?)

    var quota: ProviderQuota? {
        switch self {
        case .loading: return nil
        case .loaded(let q): return q
        case .error(_, let cached): return cached
        }
    }

    var error: UsageError? {
        switch self {
        case .error(let e, _): return e
        case .loading, .loaded: return nil
        }
    }
}

// MARK: - Formatting Helpers

enum UsageFormatter {
    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE HH:mm"
        return f
    }()

    private static let isoFmtWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFmtWithoutFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func timeString(from date: Date) -> String {
        timeFmt.string(from: date)
    }

    static func percent(_ value: Double?) -> String {
        value.map { "\(Int(max(0, min(100, $0)).rounded()))%" } ?? "–"
    }

    static func resetText(_ isoString: String?) -> String? {
        guard let s = isoString,
              let date = isoFmtWithFraction.date(from: s) ?? isoFmtWithoutFraction.date(from: s)
        else { return nil }
        let fmt = date.timeIntervalSinceNow < 86_400 ? timeFmt : dayFmt
        return fmt.string(from: date)
    }

    static func accessibilityLine(label: String, utilPercent: Double?, resetStr: String?) -> String {
        guard let util = utilPercent else { return "\(label): no data" }
        let usedInt = Int(max(0, min(100, util)).rounded())
        let leftInt = max(0, 100 - usedInt)
        let resetPart = (resetStr != nil && resetStr != "–") ? ", resets \(resetStr!)" : ""
        return "\(label): \(usedInt)% used, \(leftInt)% left\(resetPart)"
    }
}
