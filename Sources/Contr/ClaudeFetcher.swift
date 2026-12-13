import Foundation

// MARK: - Claude Code Usage Fetcher

private struct ClaudeWindowResponse: Decodable {
    let utilization: Double
    let resets_at: String?
}

private struct ClaudeUsageResponse: Decodable {
    let five_hour: ClaudeWindowResponse?
    let seven_day: ClaudeWindowResponse?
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

    func fetchQuota(force: Bool = false, completion: @escaping (Result<ProviderQuota, UsageError>) -> Void) {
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
                    let usage = try JSONDecoder().decode(ClaudeUsageResponse.self, from: data)
                    let quota = ProviderQuota(
                        fiveHour: QuotaWindow(
                            label: UsageProvider.claude.primaryWindowLabel,
                            utilization: usage.five_hour?.utilization,
                            resetsAt: usage.five_hour?.resets_at
                        ),
                        sevenDay: QuotaWindow(
                            label: UsageProvider.claude.secondaryWindowLabel,
                            utilization: usage.seven_day?.utilization,
                            resetsAt: usage.seven_day?.resets_at
                        ),
                        updatedAt: Date()
                    )
                    completion(.success(quota))
                } catch {
                    completion(.failure(.other("Bad response")))
                }
            case 429:
                let retryAt = self.recordRateLimit(response: res.response)
                completion(.failure(.rateLimited(retryAt: retryAt)))
            case 403:
                let info = self.parseErrorInfo(data: res.data)
                if info.code == "oauth_not_allowed_for_organization" {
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
