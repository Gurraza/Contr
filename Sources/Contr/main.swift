import AppKit
import ServiceManagement

// MARK: - Claude Usage fetching

struct Window: Decodable {
    let utilization: Double
    let resets_at: String?
}

struct Usage: Decodable {
    let five_hour: Window?
    let seven_day: Window?
}

enum UsageError: Error {
    case noToken
    case http(Int)
    case rateLimited(retryAt: Date?)
    case subscriptionInactive(String)
    case other(String)
}

final class ClaudeUsageFetcher {
    static let shared = ClaudeUsageFetcher()

    private static let serviceName = "Claude Code-credentials"
    private static let oauthClientId = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    private static let tokenEndpoint = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let usageEndpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private let queue = DispatchQueue(label: "com.gurraza.Contr.claudeAuth")
    private var backoffUntil: Date?
    private var backoffError: UsageError?
    private var consecutiveRateLimits = 0
    private lazy var userAgent: String = Self.detectUserAgent()

    private static func detectUserAgent() -> String {
        let candidates = [
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            NSHomeDirectory() + "/.local/bin/claude"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = ["--version"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0,
                   let text = String(data: data, encoding: .utf8) {
                    let version = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
                    if !version.isEmpty && version.first?.isNumber == true {
                        return "claude-cli/\(version) (external, cli)"
                    }
                }
            }
        }
        return "claude-cli/2.1.311 (external, cli)"
    }

    private struct StoredCredentials {
        var rootJSON: [String: Any]
        var accountName: String
        var fromKeychain: Bool
        var accessToken: String
        var refreshToken: String?
        var expiresAtMs: Double?
        var refreshTokenExpiresAtMs: Double?
        var scopes: [String]
    }

    private func findKeychainAccount() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", Self.serviceName]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if let text = String(data: data, encoding: .utf8) {
                for line in text.components(separatedBy: .newlines) {
                    if let range = line.range(of: "\"acct\"<blob>=\"") {
                        let rest = line[range.upperBound...]
                        if let end = rest.firstIndex(of: "\"") {
                            let acct = String(rest[..<end])
                            if !acct.isEmpty { return acct }
                        }
                    }
                }
            }
        }
        return NSUserName()
    }

    private func readCredentials() -> StoredCredentials? {
        // Primary: macOS login keychain (`Claude Code-credentials`)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", Self.serviceName, "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if p.terminationStatus == 0,
               let creds = parseCredentials(data: data, fromKeychain: true) {
                return creds
            }
        }

        // Fallback: ~/.claude/.credentials.json
        let fileURL = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/.credentials.json")
        if let data = try? Data(contentsOf: fileURL),
           let creds = parseCredentials(data: data, fromKeychain: false) {
            return creds
        }
        return nil
    }

    private func parseCredentials(data: Data, fromKeychain: Bool) -> StoredCredentials? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let accessToken = oauth["accessToken"] as? String, !accessToken.isEmpty
        else { return nil }

        let refreshToken = oauth["refreshToken"] as? String
        let expiresAtMs = (oauth["expiresAt"] as? NSNumber)?.doubleValue
        let refreshExpiresAtMs = (oauth["refreshTokenExpiresAt"] as? NSNumber)?.doubleValue
        let scopes = oauth["scopes"] as? [String] ?? []
        let acct = fromKeychain ? findKeychainAccount() : NSUserName()
        return StoredCredentials(
            rootJSON: root,
            accountName: acct,
            fromKeychain: fromKeychain,
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAtMs: expiresAtMs,
            refreshTokenExpiresAtMs: refreshExpiresAtMs,
            scopes: scopes
        )
    }

    private func persistCredentials(_ creds: StoredCredentials) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: creds.rootJSON, options: []),
              let jsonStr = String(data: jsonData, encoding: .utf8)
        else { return }

        if creds.fromKeychain {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            p.arguments = [
                "add-generic-password", "-U",
                "-a", creds.accountName,
                "-s", Self.serviceName,
                "-w", jsonStr
            ]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
        } else {
            let fileURL = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/.credentials.json")
            try? jsonData.write(to: fileURL, options: .atomic)
        }
    }

    private func isExpiringSoon(_ expiresAtMs: Double?) -> Bool {
        guard let ms = expiresAtMs else { return false }
        let expiryDate = Date(timeIntervalSince1970: ms / 1000.0)
        return expiryDate <= Date().addingTimeInterval(60)
    }

    private func isRefreshTokenExpired(_ refreshExpiresAtMs: Double?) -> Bool {
        guard let ms = refreshExpiresAtMs else { return false }
        return Date(timeIntervalSince1970: ms / 1000.0) <= Date()
    }

    private func refreshTokenSync(creds: StoredCredentials) -> Result<String, UsageError> {
        guard let refreshToken = creds.refreshToken, !refreshToken.isEmpty else {
            return .failure(.http(401))
        }
        if isRefreshTokenExpired(creds.refreshTokenExpiresAtMs) {
            return .failure(.http(401))
        }

        var payload: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": Self.oauthClientId
        ]
        if !creds.scopes.isEmpty {
            payload["scope"] = creds.scopes.joined(separator: " ")
        }

        var req = URLRequest(url: Self.tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        req.timeoutInterval = 20

        let sem = DispatchSemaphore(value: 0)
        var result: Result<String, UsageError> = .failure(.http(401))

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            defer { sem.signal() }
            guard let self = self else { return }
            if let err = err {
                result = .failure(.other(err.localizedDescription))
                return
            }
            let httpResp = resp as? HTTPURLResponse
            let code = httpResp?.statusCode ?? 0
            if code == 429 {
                let retryAt = self.recordRateLimit(response: httpResp)
                result = .failure(.rateLimited(retryAt: retryAt))
                return
            }
            guard code == 200,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newAccess = json["access_token"] as? String, !newAccess.isEmpty
            else {
                result = .failure(.http(code == 0 ? 401 : code))
                return
            }

            // Persist rotated refresh token & new access token back to Keychain immediately
            var updated = creds
            var oauth = (updated.rootJSON["claudeAiOauth"] as? [String: Any]) ?? [:]
            oauth["accessToken"] = newAccess
            if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
                oauth["refreshToken"] = newRefresh
            }
            if let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue {
                oauth["expiresAt"] = Int64((Date().timeIntervalSince1970 + expiresIn) * 1000.0)
            }
            if let refreshExpiresIn = (json["refresh_token_expires_in"] as? NSNumber)?.doubleValue {
                oauth["refreshTokenExpiresAt"] = Int64((Date().timeIntervalSince1970 + refreshExpiresIn) * 1000.0)
            }
            updated.rootJSON["claudeAiOauth"] = oauth
            self.persistCredentials(updated)
            result = .success(newAccess)
        }.resume()

        _ = sem.wait(timeout: .now() + 25)
        return result
    }

    private func recordRateLimit(response: HTTPURLResponse?) -> Date {
        consecutiveRateLimits = min(consecutiveRateLimits + 1, 4)
        var delay: TimeInterval = TimeInterval(300 * (1 << (consecutiveRateLimits - 1))) // 5m, 10m, 20m, 40m
        if let retryAfterStr = response?.value(forHTTPHeaderField: "Retry-After"),
           let retrySeconds = Double(retryAfterStr), retrySeconds > 0 {
            delay = max(retrySeconds, 60)
        }
        let until = Date().addingTimeInterval(delay)
        backoffUntil = until
        backoffError = .rateLimited(retryAt: until)
        return until
    }

    private func performUsageRequestSync(token: String) -> (statusCode: Int, response: HTTPURLResponse?, data: Data?, error: Error?) {
        var req = URLRequest(url: Self.usageEndpoint)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20

        let sem = DispatchSemaphore(value: 0)
        var outCode = 0
        var outResp: HTTPURLResponse?
        var outData: Data?
        var outErr: Error?

        URLSession.shared.dataTask(with: req) { data, resp, err in
            outResp = resp as? HTTPURLResponse
            outCode = outResp?.statusCode ?? 0
            outData = data
            outErr = err
            sem.signal()
        }.resume()

        _ = sem.wait(timeout: .now() + 25)
        return (outCode, outResp, outData, outErr)
    }

    private func parseErrorInfo(data: Data?) -> (code: String?, message: String?) {
        guard let data = data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errObj = json["error"] as? [String: Any]
        else { return (nil, nil) }
        let msg = errObj["message"] as? String
        let details = errObj["details"] as? [String: Any]
        let errCode = details?["error_code"] as? String
        return (errCode, msg)
    }

    func fetchUsage(force: Bool = false, completion: @escaping (Result<Usage, UsageError>) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }

            if !force, let until = self.backoffUntil, until > Date() {
                return completion(.failure(self.backoffError ?? .rateLimited(retryAt: until)))
            }

            guard let creds = self.readCredentials() else {
                return completion(.failure(.noToken))
            }

            var token = creds.accessToken
            if self.isExpiringSoon(creds.expiresAtMs) {
                switch self.refreshTokenSync(creds: creds) {
                case .success(let refreshed):
                    token = refreshed
                case .failure(let err):
                    return completion(.failure(err))
                }
            }

            var res = self.performUsageRequestSync(token: token)

            // On 401, re-read Keychain (in case Claude Code refreshed it) or refresh once.
            if res.statusCode == 401 {
                if let latest = self.readCredentials(), latest.accessToken != token {
                    token = latest.accessToken
                    res = self.performUsageRequestSync(token: token)
                } else if let latest = self.readCredentials() {
                    switch self.refreshTokenSync(creds: latest) {
                    case .success(let refreshed):
                        token = refreshed
                        res = self.performUsageRequestSync(token: token)
                    case .failure(let err):
                        return completion(.failure(err))
                    }
                }
            }

            if let err = res.error {
                return completion(.failure(.other(err.localizedDescription)))
            }

            switch res.statusCode {
            case 200:
                self.consecutiveRateLimits = 0
                self.backoffUntil = nil
                self.backoffError = nil
                guard let data = res.data else {
                    return completion(.failure(.other("Empty response")))
                }
                do {
                    let usage = try JSONDecoder().decode(Usage.self, from: data)
                    completion(.success(usage))
                } catch {
                    completion(.failure(.other("Bad response")))
                }
            case 429:
                let retryAt = self.recordRateLimit(response: res.response)
                completion(.failure(.rateLimited(retryAt: retryAt)))
            case 403:
                let info = self.parseErrorInfo(data: res.data)
                if info.code == "oauth_not_allowed_for_organization" {
                    // Back off automatic polling for 30 minutes until subscription/account changes
                    let err: UsageError = .subscriptionInactive("Claude subscription inactive (Free plan)")
                    self.backoffUntil = Date().addingTimeInterval(1800)
                    self.backoffError = err
                    completion(.failure(err))
                } else if let msg = info.message, !msg.isEmpty {
                    completion(.failure(.other(msg)))
                } else {
                    completion(.failure(.http(403)))
                }
            default:
                completion(.failure(.http(res.statusCode)))
            }
        }
    }
}

// MARK: - Google agy Usage fetching

struct AgyBucket: Decodable {
    let bucketId: String?
    let displayName: String?
    let window: String?
    let resetTime: String?
    let remainingFraction: Double?
    let description: String?
}

struct AgyGroup: Decodable {
    let displayName: String?
    let description: String?
    let buckets: [AgyBucket]?
}

struct AgyQuotaResponse: Decodable {
    let groups: [AgyGroup]?
    let buckets: [AgyBucket]?
    let description: String?
}

struct AgyModelBucket: Decodable {
    let modelId: String?
    let remainingFraction: Double?
    let resetTime: String?
}

struct AgyFallbackQuotaResponse: Decodable {
    let buckets: [AgyModelBucket]?
}

struct AgyModelGroupUsage {
    let groupName: String
    let fiveHourUtilization: Double?
    let fiveHourRemainingFraction: Double?
    let fiveHourResetsAt: String?
    let sevenDayUtilization: Double?
    let sevenDayRemainingFraction: Double?
    let sevenDayResetsAt: String?
}

struct AgyCLIBucket: Decodable {
    let id: String?
    let name: String?
    let window: String?
    let reset_time: String?
    let remaining_fraction: Double?
}

struct AgyCLIGroup: Decodable {
    let name: String?
    let description: String?
    let buckets: [AgyCLIBucket]?
}

struct AgyCLIData: Decodable {
    let groups: [AgyCLIGroup]?
}

struct AgyCLICommand: Decodable {
    let name: String?
    let data: AgyCLIData?
}

struct AgyCLIResponse: Decodable {
    let status: String?
    let command: AgyCLICommand?
}

struct AgyUsage {
    let groups: [AgyModelGroupUsage]

    var geminiGroup: AgyModelGroupUsage? {
        groups.first(where: { $0.groupName.localizedCaseInsensitiveContains("gemini") })
    }

    var claudeGroup: AgyModelGroupUsage? {
        groups.first(where: {
            $0.groupName.localizedCaseInsensitiveContains("claude") ||
            $0.groupName.localizedCaseInsensitiveContains("gpt")
        })
    }

    var primaryGroup: AgyModelGroupUsage? {
        geminiGroup ?? groups.first
    }

    var fiveHourUtilization: Double? { primaryGroup?.fiveHourUtilization }
    var sevenDayUtilization: Double? { primaryGroup?.sevenDayUtilization }
    var fiveHourResetsAt: String? { primaryGroup?.fiveHourResetsAt }
    var sevenDayResetsAt: String? { primaryGroup?.sevenDayResetsAt }
}

final class AgyUsageFetcher {
    static let shared = AgyUsageFetcher()
    private let cliQueue = DispatchQueue(label: "com.gurraza.Contr.agyCLI", qos: .utility)
    private var cachedToken: String?
    private var cachedExpiry: Date?
    private var cachedProjectId: String?

    private func findAgyBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            NSHomeDirectory() + "/.local/bin/agy",
            NSHomeDirectory() + "/.antigravity/bin/agy"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private func fetchViaCLI(completion: @escaping (AgyUsage?) -> Void) {
        guard let agyPath = findAgyBinary() else {
            return completion(nil)
        }
        cliQueue.async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: agyPath)
            p.arguments = ["usage", "--json"]
            var env = ProcessInfo.processInfo.environment
            let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = env["PATH"].map { "\($0):\(defaultPath)" } ?? defaultPath
            env["HOME"] = NSHomeDirectory()
            p.environment = env

            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice

            do { try p.run() } catch {
                return completion(nil)
            }

            let timeoutItem = DispatchWorkItem {
                if p.isRunning { p.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: timeoutItem)

            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            timeoutItem.cancel()

            guard p.terminationStatus == 0,
                  let decoded = try? JSONDecoder().decode(AgyCLIResponse.self, from: data),
                  let cliGroups = decoded.command?.data?.groups, !cliGroups.isEmpty
            else {
                return completion(nil)
            }

            var groupUsages: [AgyModelGroupUsage] = []
            for g in cliGroups {
                let name = g.name ?? "Quota"
                let buckets = g.buckets ?? []
                let five = buckets.first(where: { $0.window == "5h" || ($0.id?.contains("5h") ?? false) })
                let seven = buckets.first(where: { $0.window == "weekly" || $0.window == "7d" || ($0.id?.contains("weekly") ?? false) })

                let fiveUtil = five?.remaining_fraction.map { max(0, min(100, (1.0 - $0) * 100)) }
                let sevenUtil = seven?.remaining_fraction.map { max(0, min(100, (1.0 - $0) * 100)) }

                groupUsages.append(AgyModelGroupUsage(
                    groupName: name,
                    fiveHourUtilization: fiveUtil,
                    fiveHourRemainingFraction: five?.remaining_fraction,
                    fiveHourResetsAt: five?.reset_time,
                    sevenDayUtilization: sevenUtil,
                    sevenDayRemainingFraction: seven?.remaining_fraction,
                    sevenDayResetsAt: seven?.reset_time
                ))
            }
            completion(groupUsages.isEmpty ? nil : AgyUsage(groups: groupUsages))
        }
    }

    private func readKeychain() -> (accessToken: String?, refreshToken: String?, expiry: Date?) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (nil, nil, nil) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              var str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return (nil, nil, nil) }

        if str.hasPrefix("go-keyring-base64:") {
            str.removeFirst("go-keyring-base64:".count)
            if let decodedData = Data(base64Encoded: str),
               let decodedStr = String(data: decodedData, encoding: .utf8) {
                str = decodedStr
            }
        }
        guard let jsonData = str.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let tokenObj = json["token"] as? [String: Any]
        else { return (nil, nil, nil) }

        let access = tokenObj["access_token"] as? String
        let refresh = tokenObj["refresh_token"] as? String
        var expiryDate: Date? = nil
        if let expiryStr = tokenObj["expiry"] as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            expiryDate = iso.date(from: expiryStr) ?? ISO8601DateFormatter().date(from: expiryStr)
        }
        return (access, refresh, expiryDate)
    }

    func getValidToken(completion: @escaping (String?) -> Void) {
        if let token = cachedToken, let expiry = cachedExpiry, expiry > Date() {
            return completion(token)
        }
        let creds = readKeychain()
        if let token = creds.accessToken {
            self.cachedToken = token
            self.cachedExpiry = creds.expiry
            return completion(token)
        }
        completion(nil)
    }

    private func resolveProjectId(token: String, completion: @escaping (String) -> Void) {
        if let pid = cachedProjectId {
            return completion(pid)
        }
        var req = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("antigravity/hub/2.9.1 darwin/arm64", forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "metadata": [
                "ideType": "ANTIGRAVITY",
                "platform": "PLATFORM_UNSPECIFIED",
                "pluginType": "GEMINI"
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            var pid = "aicode-consumers"
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let p = json["cloudaicompanionProject"] as? String, !p.isEmpty {
                    pid = p
                } else if let p = json["project"] as? String, !p.isEmpty {
                    pid = p
                }
            }
            self?.cachedProjectId = pid
            completion(pid)
        }.resume()
    }

    func fetchUsage(retried: Bool = false, completion: @escaping (Result<AgyUsage, UsageError>) -> Void) {
        if !retried {
            fetchViaCLI { [weak self] cliUsage in
                if let usage = cliUsage {
                    return completion(.success(usage))
                }
                self?.fetchUsageViaHTTP(retried: false, completion: completion)
            }
        } else {
            fetchUsageViaHTTP(retried: true, completion: completion)
        }
    }

    private func fetchUsageViaHTTP(retried: Bool, completion: @escaping (Result<AgyUsage, UsageError>) -> Void) {
        getValidToken { [weak self] token in
            guard let self = self, let token = token else {
                return completion(.failure(.noToken))
            }
            self.resolveProjectId(token: token) { projectId in
                self.fetchQuotaSummary(token: token, projectId: projectId, retried: retried, completion: completion)
            }
        }
    }

    private func fetchQuotaSummary(token: String, projectId: String, retried: Bool, completion: @escaping (Result<AgyUsage, UsageError>) -> Void) {
        var req = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("antigravity/hub/2.9.1 darwin/arm64", forHTTPHeaderField: "User-Agent")
        let reqBody: [String: Any] = ["project": projectId]
        req.httpBody = try? JSONSerialization.data(withJSONObject: reqBody)
        req.timeoutInterval = 20

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            if let err = err { return completion(.failure(.other(err.localizedDescription))) }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 && !retried {
                self.handle401(completion: completion)
                return
            }
            if code == 200, let data = data,
               let usage = self.parseQuotaSummary(data: data) {
                let hasGemini = usage.groups.contains(where: { $0.groupName.localizedCaseInsensitiveContains("gemini") })
                if hasGemini {
                    return completion(.success(usage))
                }
                // Summary omitted Gemini group: merge Gemini bucket from retrieveUserQuota
                self.fetchFallbackQuota(token: token, projectId: projectId, retried: retried, existingGroups: usage.groups, completion: completion)
                return
            }
            self.fetchFallbackQuota(token: token, projectId: projectId, retried: retried, existingGroups: [], completion: completion)
        }.resume()
    }

    private func parseQuotaSummary(data: Data) -> AgyUsage? {
        guard let resp = try? JSONDecoder().decode(AgyQuotaResponse.self, from: data) else { return nil }
        var groupUsages: [AgyModelGroupUsage] = []
        for g in resp.groups ?? [] {
            let name = g.displayName ?? "Quota"
            let buckets = g.buckets ?? []
            let five = buckets.first(where: { $0.window == "5h" || ($0.bucketId?.contains("5h") ?? false) })
            let seven = buckets.first(where: { $0.window == "weekly" || $0.window == "7d" || ($0.bucketId?.contains("weekly") ?? false) })

            let fiveUtil = five?.remainingFraction.map { max(0, min(100, (1.0 - $0) * 100)) }
            let sevenUtil = seven?.remainingFraction.map { max(0, min(100, (1.0 - $0) * 100)) }

            groupUsages.append(AgyModelGroupUsage(
                groupName: name,
                fiveHourUtilization: fiveUtil,
                fiveHourRemainingFraction: five?.remainingFraction,
                fiveHourResetsAt: five?.resetTime,
                sevenDayUtilization: sevenUtil,
                sevenDayRemainingFraction: seven?.remainingFraction,
                sevenDayResetsAt: seven?.resetTime
            ))
        }
        guard !groupUsages.isEmpty else { return nil }
        return AgyUsage(groups: groupUsages)
    }

    private func fetchFallbackQuota(token: String, projectId: String, retried: Bool, existingGroups: [AgyModelGroupUsage], completion: @escaping (Result<AgyUsage, UsageError>) -> Void) {
        var req = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("antigravity/hub/2.9.1 darwin/arm64", forHTTPHeaderField: "User-Agent")
        let reqBody: [String: Any] = ["project": projectId]
        req.httpBody = try? JSONSerialization.data(withJSONObject: reqBody)
        req.timeoutInterval = 20

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            if let err = err {
                if !existingGroups.isEmpty { return completion(.success(AgyUsage(groups: existingGroups))) }
                return completion(.failure(.other(err.localizedDescription)))
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 && !retried {
                self.handle401(completion: completion)
                return
            }
            guard code == 200, let data = data,
                  let fallbackResp = try? JSONDecoder().decode(AgyFallbackQuotaResponse.self, from: data) else {
                if !existingGroups.isEmpty { return completion(.success(AgyUsage(groups: existingGroups))) }
                return completion(.failure(.http(code)))
            }
            let buckets = fallbackResp.buckets ?? []
            let gemini = buckets.first(where: { ($0.modelId ?? "").lowercased().contains("gemini") })
            let claude = buckets.first(where: { ($0.modelId ?? "").lowercased().contains("claude") || ($0.modelId ?? "").lowercased().contains("gpt") })

            var groups: [AgyModelGroupUsage] = []
            if let g = gemini {
                let util = g.remainingFraction.map { max(0, min(100, (1.0 - $0) * 100)) }
                groups.append(AgyModelGroupUsage(
                    groupName: "Gemini Models",
                    fiveHourUtilization: util,
                    fiveHourRemainingFraction: g.remainingFraction,
                    fiveHourResetsAt: g.resetTime,
                    sevenDayUtilization: nil,
                    sevenDayRemainingFraction: nil,
                    sevenDayResetsAt: nil
                ))
            }
            if !existingGroups.isEmpty {
                groups.append(contentsOf: existingGroups)
            } else if let c = claude {
                let util = c.remainingFraction.map { max(0, min(100, (1.0 - $0) * 100)) }
                groups.append(AgyModelGroupUsage(
                    groupName: "Claude and GPT models",
                    fiveHourUtilization: util,
                    fiveHourRemainingFraction: c.remainingFraction,
                    fiveHourResetsAt: c.resetTime,
                    sevenDayUtilization: nil,
                    sevenDayRemainingFraction: nil,
                    sevenDayResetsAt: nil
                ))
            }
            if groups.isEmpty {
                completion(.failure(.other("No quota data found")))
            } else {
                completion(.success(AgyUsage(groups: groups)))
            }
        }.resume()
    }

    private func handle401(completion: @escaping (Result<AgyUsage, UsageError>) -> Void) {
        let oldToken = self.cachedToken
        self.cachedToken = nil
        self.cachedExpiry = nil
        self.cachedProjectId = nil
        let creds = self.readKeychain()
        if let newToken = creds.accessToken, newToken != oldToken {
            self.cachedToken = newToken
            self.cachedExpiry = creds.expiry
            self.fetchUsage(retried: true, completion: completion)
        } else {
            completion(.failure(.http(401)))
        }
    }
}

// MARK: - Drawing & Assets

let claudeGreen = NSColor(srgbRed: 0.2, green: 0.9, blue: 0.35, alpha: 1)
let agyBlue = NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1)

let claudeSVG = """
<svg role="img" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><title>Claude</title><path fill="#D97757" d="m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z"/></svg>
"""

let agyIconBase64 = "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"

let claudeIconImage: NSImage? = {
    guard let data = claudeSVG.data(using: .utf8) else { return nil }
    return NSImage(data: data)
}()

let agyIconImage: NSImage? = {
    if let data = Data(base64Encoded: agyIconBase64), let img = NSImage(data: data) {
        return img
    }
    if let img = NSImage(contentsOfFile: "/Applications/Antigravity.app/Contents/Resources/icon.icns") {
        return img
    }
    return nil
}()

func menuIcon(from image: NSImage?, size: CGFloat = 16) -> NSImage? {
    guard let image = image else { return nil }
    let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        image.draw(in: rect)
        return true
    }
    return img
}

/// Draws one gauge: percentage in the center, notched circular track with badge ("5h"/"7d") at the top, and colored usage arc.
func drawGauge(badge: String, fraction: Double?, in rect: NSRect, arcColor: NSColor) {
    let lineWidth: CGFloat = 2.8
    let radius: CGFloat = (min(rect.width, rect.height - 1.4) - lineWidth) / 2
    // Shift center slightly down so the top badge ("5h" / "7d") fits completely inside rect without clipping.
    let center = NSPoint(x: rect.midX, y: rect.minY + lineWidth / 2 + 0.35 + radius)

    // Leave a clean break at 12 o'clock to comfortably frame "5h" / "7d".
    let gapHalfAngle: CGFloat = 43
    let startAngle: CGFloat = 90 - gapHalfAngle
    let sweep: CGFloat = 360 - gapHalfAngle * 2
    let endAngle: CGFloat = startAngle - sweep

    let track = NSBezierPath()
    track.appendArc(withCenter: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
    track.lineWidth = lineWidth
    track.lineCapStyle = .round
    NSColor.white.withAlphaComponent(fraction == nil ? 0.28 : 0.42).setStroke()
    track.stroke()

    if let f = fraction, f > 0 {
        let clamped = max(0, min(f, 1))
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: startAngle,
                      endAngle: startAngle - sweep * CGFloat(clamped), clockwise: true)
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .round
        arcColor.setStroke()
        arc.stroke()
    }

    // "5h" or "7d" integrated into the top break of the ring.
    let badgeAttr = NSAttributedString(
        string: badge,
        attributes: [
            .font: NSFont.systemFont(ofSize: 8.2, weight: .black),
            .foregroundColor: NSColor.white.withAlphaComponent(fraction == nil ? 0.55 : 0.95),
            .kern: -0.25 as NSNumber,
        ]
    )
    let badgeSize = badgeAttr.size()
    let badgeY = min(rect.maxY - badgeSize.height + 0.9, center.y + radius - badgeSize.height / 2 + 0.35)
    badgeAttr.draw(at: NSPoint(x: center.x - badgeSize.width / 2, y: badgeY))

    // Percentage value + full-size "%" in the center.
    let centerAttr: NSAttributedString
    if let f = fraction {
        let val = Int((max(0, min(f, 1)) * 100).rounded())
        let fontSize: CGFloat = val >= 100 ? 6.3 : 8.4
        let ms = NSMutableAttributedString(
            string: "\(val)",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: NSColor.white,
                .kern: -0.45 as NSNumber,
            ]
        )
        ms.append(NSAttributedString(
            string: "%",
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: NSColor.white,
            ]
        ))
        centerAttr = ms
    } else {
        centerAttr = NSAttributedString(
            string: "–",
            attributes: [
                .font: NSFont.systemFont(ofSize: 10.2, weight: .heavy),
                .foregroundColor: NSColor.white.withAlphaComponent(0.6),
            ]
        )
    }

    let size = centerAttr.size()
    centerAttr.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2 - 1.2))
}

func makeIcon(fiveHour: Double?, sevenDay: Double?, arcColor: NSColor = claudeGreen, serviceIcon: NSImage? = nil, showIcon: Bool = true) -> NSImage {
    let gaugeWidth: CGFloat = 28, gaugeHeight: CGFloat = 28, gap: CGFloat = 5
    let iconSize: CGFloat = 19
    let iconGap: CGFloat = 5
    let hasIcon = showIcon && serviceIcon != nil
    let width: CGFloat = hasIcon ? (iconSize + iconGap + gaugeWidth * 2 + gap) : (gaugeWidth * 2 + gap)

    let image = NSImage(size: NSSize(width: width, height: gaugeHeight), flipped: false) { _ in
        var xOffset: CGFloat = 0
        if hasIcon, let icon = serviceIcon {
            let iconRect = NSRect(x: 0, y: (gaugeHeight - iconSize) / 2, width: iconSize, height: iconSize)
            icon.draw(in: iconRect)
            xOffset = iconSize + iconGap
        }
        drawGauge(badge: "5h", fraction: fiveHour, in: NSRect(x: xOffset, y: 0, width: gaugeWidth, height: gaugeHeight), arcColor: arcColor)
        drawGauge(badge: "7d", fraction: sevenDay, in: NSRect(x: xOffset + gaugeWidth + gap, y: 0, width: gaugeWidth, height: gaugeHeight), arcColor: arcColor)
        return true
    }
    image.isTemplate = false
    return image
}

// MARK: - App Delegate

enum ClaudeSource: String {
    case auto = "auto"
    case agy = "agy"
    case claudeCode = "claudeCode"
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Claude status item
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let claudeHeaderItem = NSMenuItem(title: "Claude Limits", action: nil, keyEquivalent: "")
    let fiveItem = NSMenuItem(title: "5h: –", action: nil, keyEquivalent: "")
    let sevenItem = NSMenuItem(title: "7d: –", action: nil, keyEquivalent: "")
    let statusLine = NSMenuItem(title: "Loading…", action: nil, keyEquivalent: "")
    let claudeSourceAutoItem = NSMenuItem(title: "Auto (Claude Code → Antigravity)", action: #selector(selectClaudeSource(_:)), keyEquivalent: "")
    let claudeSourceAgyItem = NSMenuItem(title: "Antigravity (Claude & GPT)", action: #selector(selectClaudeSource(_:)), keyEquivalent: "")
    let claudeSourceCodeItem = NSMenuItem(title: "Claude Code", action: #selector(selectClaudeSource(_:)), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    let agyToggleItem = NSMenuItem(title: "Show Google agy Usage", action: #selector(toggleAgy), keyEquivalent: "")
    let logosToggleItem = NSMenuItem(title: "Show Logos in Menu Bar", action: #selector(toggleLogos), keyEquivalent: "")

    // Google agy status item
    var agyStatusItem: NSStatusItem?
    let agyMenu = NSMenu()
    let agyHeaderItem = NSMenuItem(title: "Google agy Limits", action: nil, keyEquivalent: "")
    let agyStatusLine = NSMenuItem(title: "Loading…", action: nil, keyEquivalent: "")
    let agyLogosToggleItem = NSMenuItem(title: "Show Logos in Menu Bar", action: #selector(toggleLogos), keyEquivalent: "")

    // Cached results and utilization values for instant updates
    var latestClaudeCodeResult: Result<Usage, UsageError>?
    var latestAgyResult: Result<AgyUsage, UsageError>?
    var claudeUtilization: (five: Double?, seven: Double?) = (nil, nil)
    var agyUtilization: (five: Double?, seven: Double?) = (nil, nil)

    var timer: Timer?

    var claudeSource: ClaudeSource {
        get {
            guard let raw = UserDefaults.standard.string(forKey: "claudeUsageSource"),
                  let src = ClaudeSource(rawValue: raw) else {
                return .auto
            }
            return src
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "claudeUsageSource")
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        if UserDefaults.standard.object(forKey: "showServiceLogos") == nil {
            UserDefaults.standard.set(true, forKey: "showServiceLogos")
        }
        if UserDefaults.standard.object(forKey: "showAgyUsage") == nil {
            UserDefaults.standard.set(true, forKey: "showAgyUsage")
        }

        updateClaudeButton()
        statusItem.button?.toolTip = "Claude Limits"

        claudeHeaderItem.image = menuIcon(from: claudeIconImage, size: 16)
        [claudeHeaderItem, fiveItem, sevenItem, statusLine].forEach { $0.isEnabled = false; menu.addItem($0) }
        menu.addItem(.separator())

        let sourceMenuItem = NSMenuItem(title: "Claude Source", action: nil, keyEquivalent: "")
        let sourceSubmenu = NSMenu()
        claudeSourceAutoItem.target = self
        claudeSourceAutoItem.representedObject = ClaudeSource.auto.rawValue
        claudeSourceAgyItem.target = self
        claudeSourceAgyItem.representedObject = ClaudeSource.agy.rawValue
        claudeSourceCodeItem.target = self
        claudeSourceCodeItem.representedObject = ClaudeSource.claudeCode.rawValue
        [claudeSourceAutoItem, claudeSourceAgyItem, claudeSourceCodeItem].forEach { sourceSubmenu.addItem($0) }
        sourceMenuItem.submenu = sourceSubmenu
        menu.addItem(sourceMenuItem)

        let refreshItem = NSMenuItem(title: "Refresh", action: #selector(manualRefreshAll), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        loginItem.target = self
        menu.addItem(loginItem)

        agyToggleItem.target = self
        menu.addItem(agyToggleItem)

        logosToggleItem.target = self
        menu.addItem(logosToggleItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // Enable launch at login once, on first run; the menu toggle can turn it off.
        if !UserDefaults.standard.bool(forKey: "didSetupLogin") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "didSetupLogin")
        }
        updateLoginItem()
        updateClaudeSourceMenu()
        updateLogosVisibility()

        // Check if agy should be displayed
        updateAgyVisibility(initialSetup: true)

        refreshAll()

        // 5 minutes, with tolerance so the system can coalesce wakeups.
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refreshAll() }
        timer?.tolerance = 60

        // Refresh right after waking from sleep.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshAll), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc func selectClaudeSource(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let src = ClaudeSource(rawValue: raw) else { return }
        claudeSource = src
        updateClaudeSourceMenu()
        updateClaudeDisplay()
        if src == .agy && latestAgyResult == nil {
            refreshAgy()
        } else if src != .agy && latestClaudeCodeResult == nil {
            refreshClaude(force: true)
        }
    }

    func updateClaudeSourceMenu() {
        let src = claudeSource
        claudeSourceAutoItem.state = src == .auto ? .on : .off
        claudeSourceAgyItem.state = src == .agy ? .on : .off
        claudeSourceCodeItem.state = src == .claudeCode ? .on : .off
    }

    // MARK: - Button Updates

    func updateClaudeButton() {
        let showLogos = UserDefaults.standard.bool(forKey: "showServiceLogos")
        statusItem.button?.imageScaling = .scaleNone
        statusItem.button?.image = makeIcon(
            fiveHour: claudeUtilization.five,
            sevenDay: claudeUtilization.seven,
            arcColor: claudeGreen,
            serviceIcon: claudeIconImage,
            showIcon: showLogos
        )
    }

    func updateAgyButton() {
        guard let item = agyStatusItem else { return }
        let showLogos = UserDefaults.standard.bool(forKey: "showServiceLogos")
        item.button?.imageScaling = .scaleNone
        item.button?.image = makeIcon(
            fiveHour: agyUtilization.five,
            sevenDay: agyUtilization.seven,
            arcColor: agyBlue,
            serviceIcon: agyIconImage,
            showIcon: showLogos
        )
    }

    // MARK: - Logo Visibility Toggle

    @objc func toggleLogos() {
        let isEnabled = UserDefaults.standard.bool(forKey: "showServiceLogos")
        let newState = !isEnabled
        UserDefaults.standard.set(newState, forKey: "showServiceLogos")
        updateLogosVisibility()
    }

    func updateLogosVisibility() {
        let isEnabled = UserDefaults.standard.bool(forKey: "showServiceLogos")
        logosToggleItem.state = isEnabled ? .on : .off
        agyLogosToggleItem.state = isEnabled ? .on : .off
        updateClaudeButton()
        updateAgyButton()
    }

    // MARK: - Google agy Status Item Setup

    func setupAgyStatusItem() {
        guard agyStatusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        agyStatusItem = item
        updateAgyButton()
        item.button?.toolTip = "Google agy Limits"
        item.menu = agyMenu
        rebuildAgyMenu(usage: nil, errorText: nil)
        updateLogosVisibility()
    }

    func rebuildAgyMenu(usage: AgyUsage?, errorText: String?) {
        agyMenu.removeAllItems()
        agyHeaderItem.isEnabled = false
        agyHeaderItem.image = menuIcon(from: agyIconImage, size: 16)
        agyMenu.addItem(agyHeaderItem)

        if let u = usage, !u.groups.isEmpty {
            for group in u.groups {
                let sectionHeader = NSMenuItem(title: group.groupName, action: nil, keyEquivalent: "")
                sectionHeader.isEnabled = false
                let font = NSFont.boldSystemFont(ofSize: 12)
                sectionHeader.attributedTitle = NSAttributedString(
                    string: group.groupName,
                    attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
                )
                agyMenu.addItem(sectionHeader)

                let fiveLine = formatUsageLine(
                    label: "  5h",
                    utilPercent: group.fiveHourUtilization,
                    resetsAt: group.fiveHourResetsAt
                )
                let fiveItem = NSMenuItem(title: fiveLine, action: nil, keyEquivalent: "")
                fiveItem.isEnabled = false
                agyMenu.addItem(fiveItem)

                let sevenLine = formatUsageLine(
                    label: "  Weekly",
                    utilPercent: group.sevenDayUtilization,
                    resetsAt: group.sevenDayResetsAt
                )
                let sevenItem = NSMenuItem(title: sevenLine, action: nil, keyEquivalent: "")
                sevenItem.isEnabled = false
                agyMenu.addItem(sevenItem)
            }
            agyStatusLine.title = "Updated \(Self.timeFmt.string(from: Date()))"
            agyStatusLine.isEnabled = false
            agyMenu.addItem(agyStatusLine)
        } else if let err = errorText {
            agyStatusLine.title = err
            agyStatusLine.isEnabled = false
            agyMenu.addItem(agyStatusLine)
        } else {
            agyStatusLine.title = "Loading…"
            agyStatusLine.isEnabled = false
            agyMenu.addItem(agyStatusLine)
        }

        agyMenu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh", action: #selector(manualRefreshAll), keyEquivalent: "")
        refreshItem.target = self
        agyMenu.addItem(refreshItem)

        agyLogosToggleItem.target = self
        agyMenu.addItem(agyLogosToggleItem)

        let hideItem = NSMenuItem(title: "Hide Google agy", action: #selector(toggleAgy), keyEquivalent: "")
        hideItem.target = self
        agyMenu.addItem(hideItem)

        agyMenu.addItem(.separator())
        agyMenu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApp.terminate(_:)), keyEquivalent: ""))
    }

    func removeAgyStatusItem() {
        if let item = agyStatusItem {
            NSStatusBar.system.removeStatusItem(item)
            agyStatusItem = nil
        }
    }

    @objc func toggleAgy() {
        let isEnabled = UserDefaults.standard.bool(forKey: "showAgyUsage")
        let newState = !isEnabled
        UserDefaults.standard.set(newState, forKey: "showAgyUsage")
        updateAgyVisibility(initialSetup: false)
    }

    func updateAgyVisibility(initialSetup: Bool) {
        let isEnabled = UserDefaults.standard.bool(forKey: "showAgyUsage")
        agyToggleItem.state = isEnabled ? .on : .off
        if isEnabled {
            if agyStatusItem == nil {
                setupAgyStatusItem()
            }
            if !initialSetup {
                refreshAgy()
            }
        } else {
            removeAgyStatusItem()
        }
    }

    // MARK: - Refreshing

    private var needsAgyFetch: Bool {
        UserDefaults.standard.bool(forKey: "showAgyUsage") || claudeSource != .claudeCode
    }

    @objc func manualRefreshAll() {
        if claudeSource != .agy {
            refreshClaude(force: true)
        }
        if needsAgyFetch {
            refreshAgy()
        }
    }

    @objc func refreshAll() {
        if claudeSource != .agy {
            refreshClaude(force: false)
        }
        if needsAgyFetch {
            refreshAgy()
        }
    }

    func refreshClaude(force: Bool = false) {
        ClaudeUsageFetcher.shared.fetchUsage(force: force) { result in
            DispatchQueue.main.async { self.applyClaude(result) }
        }
    }

    @objc func refreshAgy() {
        AgyUsageFetcher.shared.fetchUsage { result in
            DispatchQueue.main.async { self.applyAgy(result) }
        }
    }

    // MARK: - Applying Results

    func applyClaude(_ result: Result<Usage, UsageError>) {
        latestClaudeCodeResult = result
        updateClaudeDisplay()
    }

    private func shouldFallbackToAgy(for error: UsageError) -> Bool {
        switch error {
        case .noToken, .http(401), .subscriptionInactive:
            return true
        default:
            return false
        }
    }

    func updateClaudeDisplay() {
        let agyClaudeGroup: AgyModelGroupUsage? = {
            if case .success(let u) = latestAgyResult {
                return u.claudeGroup
            }
            return nil
        }()

        switch claudeSource {
        case .agy:
            if let cg = agyClaudeGroup {
                applyAgyClaudeGroup(cg)
            } else if case .failure(let e) = latestAgyResult {
                applyClaudeError(e, sourceLabel: "Antigravity")
            } else {
                claudeHeaderItem.title = "Claude Limits (Antigravity)"
                statusLine.title = "Loading…"
                updateClaudeButton()
            }

        case .claudeCode:
            if let res = latestClaudeCodeResult {
                applyClaudeCodeResult(res)
            } else {
                claudeHeaderItem.title = "Claude Limits (Claude Code)"
                statusLine.title = "Loading…"
                updateClaudeButton()
            }

        case .auto:
            if case .success = latestClaudeCodeResult, let res = latestClaudeCodeResult {
                applyClaudeCodeResult(res)
            } else if let cg = agyClaudeGroup {
                let useAgy: Bool
                if case .failure(let err) = latestClaudeCodeResult {
                    useAgy = shouldFallbackToAgy(for: err)
                } else {
                    useAgy = true // Claude Code still loading or not active
                }
                if useAgy {
                    applyAgyClaudeGroup(cg)
                    return
                }
                if let res = latestClaudeCodeResult {
                    applyClaudeCodeResult(res)
                }
            } else if let res = latestClaudeCodeResult {
                applyClaudeCodeResult(res)
            } else {
                claudeHeaderItem.title = "Claude Limits"
                statusLine.title = "Loading…"
                updateClaudeButton()
            }
        }
    }

    private func applyAgyClaudeGroup(_ group: AgyModelGroupUsage) {
        let five = group.fiveHourUtilization
        let seven = group.sevenDayUtilization
        claudeUtilization = (five.map { $0 / 100 }, seven.map { $0 / 100 })
        updateClaudeButton()
        claudeHeaderItem.title = "Claude Limits (Antigravity)"
        fiveItem.title = formatUsageLine(label: "5h", utilPercent: five, resetsAt: group.fiveHourResetsAt)
        sevenItem.title = formatUsageLine(label: "7d", utilPercent: seven, resetsAt: group.sevenDayResetsAt)
        statusLine.title = "Updated \(Self.timeFmt.string(from: Date()))"
        statusItem.button?.toolTip = "Claude Limits via Antigravity (5h: \(pct(five)), 7d: \(pct(seven)))"
    }

    private func applyClaudeCodeResult(_ result: Result<Usage, UsageError>) {
        claudeHeaderItem.title = "Claude Limits (Claude Code)"
        switch result {
        case .success(let u):
            let five = u.five_hour?.utilization
            let seven = u.seven_day?.utilization
            claudeUtilization = (five.map { $0 / 100 }, seven.map { $0 / 100 })
            updateClaudeButton()
            fiveItem.title = formatUsageLine(label: "5h", utilPercent: five, resetsAt: u.five_hour?.resets_at)
            sevenItem.title = formatUsageLine(label: "7d", utilPercent: seven, resetsAt: u.seven_day?.resets_at)
            statusLine.title = "Updated \(Self.timeFmt.string(from: Date()))"
            statusItem.button?.toolTip = "Claude Code Limits (5h: \(pct(five)), 7d: \(pct(seven)))"
        case .failure(let e):
            applyClaudeError(e, sourceLabel: "Claude Code")
        }
    }

    private func applyClaudeError(_ e: UsageError, sourceLabel: String) {
        if case .rateLimited = e {
            // Preserve last known rings on transient rate-limit
        } else {
            claudeUtilization = (nil, nil)
            fiveItem.title = "5h: –"
            sevenItem.title = "7d: –"
        }
        updateClaudeButton()
        switch e {
        case .noToken:
            statusLine.title = "No \(sourceLabel) login found"
            statusItem.button?.toolTip = "\(sourceLabel) Limits – No login found"
        case .http(401):
            statusLine.title = sourceLabel == "Antigravity"
                ? "Token expired – run `agy` to refresh"
                : "Token expired – run `claude auth login`"
            statusItem.button?.toolTip = "\(sourceLabel) Limits – Token expired"
        case .rateLimited(let retryAt):
            if let until = retryAt {
                statusLine.title = "Rate limited – retrying \(Self.timeFmt.string(from: until))"
            } else {
                statusLine.title = "Rate limited – retrying later"
            }
        case .subscriptionInactive(let msg):
            statusLine.title = msg
            statusItem.button?.toolTip = "\(sourceLabel) Limits – \(msg)"
        case .http(let c):
            statusLine.title = "HTTP error \(c)"
        case .other(let m):
            statusLine.title = m
        }
    }

    func applyAgy(_ result: Result<AgyUsage, UsageError>) {
        latestAgyResult = result
        switch result {
        case .success(let u):
            let five = u.fiveHourUtilization
            let seven = u.sevenDayUtilization
            agyUtilization = (five.map { $0 / 100 }, seven.map { $0 / 100 })
            updateAgyButton()
            rebuildAgyMenu(usage: u, errorText: nil)
            if let item = agyStatusItem {
                item.button?.toolTip = "Google agy – Gemini (5h: \(pct(five)), 7d: \(pct(seven)))"
            }
        case .failure(let e):
            updateAgyButton()
            let errText: String
            switch e {
            case .noToken: errText = "No Google agy login found"
            case .http(401): errText = "Token expired – run agy to refresh"
            case .rateLimited: errText = "Rate limited – retrying later"
            case .subscriptionInactive(let msg): errText = msg
            case .http(let c): errText = "HTTP error \(c)"
            case .other(let m): errText = m
            }
            rebuildAgyMenu(usage: nil, errorText: errText)
        }
        updateClaudeDisplay()
    }

    func formatUsageLine(label: String, utilPercent: Double?, resetsAt: String?) -> String {
        guard let util = utilPercent else { return "\(label): –" }
        let usedInt = Int(util.rounded())
        let leftInt = max(0, 100 - usedInt)
        let resetStr = resetText(resetsAt)
        let resetPart = resetStr != "–" ? "  ·  resets \(resetStr)" : ""
        return "\(label): \(usedInt)% used (\(leftInt)% left)\(resetPart)"
    }

    func pct(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "–" }

    static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE HH:mm"; return f
    }()
    static let isoFmtWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static let isoFmtWithoutFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    func resetText(_ s: String?) -> String {
        guard let s = s,
              let date = Self.isoFmtWithFraction.date(from: s) ?? Self.isoFmtWithoutFraction.date(from: s)
        else { return "–" }
        let fmt = date.timeIntervalSinceNow < 86_400 ? Self.timeFmt : Self.dayFmt
        return fmt.string(from: date)
    }

    @objc func toggleLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            statusLine.title = "Login item error: \(error.localizedDescription)"
        }
        updateLoginItem()
    }

    func updateLoginItem() {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
