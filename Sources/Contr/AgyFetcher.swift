import Foundation

// MARK: - Google Antigravity (`agy`) Usage Fetcher

private struct AgyBucket: Decodable {
    let bucketId: String?
    let displayName: String?
    let window: String?
    let resetTime: String?
    let remainingFraction: Double?
    let description: String?
}

private struct AgyGroup: Decodable {
    let displayName: String?
    let description: String?
    let buckets: [AgyBucket]?
}

private struct AgyQuotaResponse: Decodable {
    let groups: [AgyGroup]?
    let buckets: [AgyBucket]?
    let description: String?
}

private struct AgyModelBucket: Decodable {
    let modelId: String?
    let remainingFraction: Double?
    let resetTime: String?
}

private struct AgyFallbackQuotaResponse: Decodable {
    let buckets: [AgyModelBucket]?
}

private struct AgyCLIBucket: Decodable {
    let id: String?
    let name: String?
    let window: String?
    let reset_time: String?
    let remaining_fraction: Double?
}

private struct AgyCLIGroup: Decodable {
    let name: String?
    let description: String?
    let buckets: [AgyCLIBucket]?
}

private struct AgyCLIData: Decodable {
    let groups: [AgyCLIGroup]?
}

private struct AgyCLICommand: Decodable {
    let name: String?
    let data: AgyCLIData?
}

private struct AgyCLIResponse: Decodable {
    let status: String?
    let command: AgyCLICommand?
}

struct AgyModelGroupUsage {
    let groupName: String
    let fiveHourUtilization: Double?
    let fiveHourResetsAt: String?
    let sevenDayUtilization: Double?
    let sevenDayResetsAt: String?

    func toProviderQuota(for provider: UsageProvider, updatedAt: Date = Date()) -> ProviderQuota {
        ProviderQuota(
            fiveHour: QuotaWindow(
                label: provider.primaryWindowLabel,
                utilization: fiveHourUtilization,
                resetsAt: fiveHourResetsAt
            ),
            sevenDay: QuotaWindow(
                label: provider.secondaryWindowLabel,
                utilization: sevenDayUtilization,
                resetsAt: sevenDayResetsAt
            ),
            updatedAt: updatedAt
        )
    }
}

struct AgyUsage {
    let groups: [AgyModelGroupUsage]

    var geminiGroup: AgyModelGroupUsage? {
        groups.first(where: { $0.groupName.localizedCaseInsensitiveContains("gemini") })
    }

    var claudeGPTGroup: AgyModelGroupUsage? {
        groups.first(where: {
            $0.groupName.localizedCaseInsensitiveContains("claude") ||
            $0.groupName.localizedCaseInsensitiveContains("gpt") ||
            $0.groupName.localizedCaseInsensitiveContains("openai")
        })
    }

    func quotasByProvider(updatedAt: Date = Date()) -> [UsageProvider: ProviderQuota] {
        var result: [UsageProvider: ProviderQuota] = [:]
        if let g = geminiGroup {
            result[.agyGemini] = g.toProviderQuota(for: .agyGemini, updatedAt: updatedAt)
        }
        if let c = claudeGPTGroup {
            result[.agyClaudeGPT] = c.toProviderQuota(for: .agyClaudeGPT, updatedAt: updatedAt)
        }
        return result
    }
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
                    fiveHourResetsAt: five?.reset_time,
                    sevenDayUtilization: sevenUtil,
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

    private func getValidToken(completion: @escaping (String?) -> Void) {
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

    func fetchQuotas(retried: Bool = false, completion: @escaping (Result<[UsageProvider: ProviderQuota], UsageError>) -> Void) {
        fetchUsage(retried: retried) { result in
            switch result {
            case .success(let agyUsage):
                completion(.success(agyUsage.quotasByProvider()))
            case .failure(let err):
                completion(.failure(err))
            }
        }
    }

    private func fetchUsage(retried: Bool = false, completion: @escaping (Result<AgyUsage, UsageError>) -> Void) {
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
                fiveHourResetsAt: five?.resetTime,
                sevenDayUtilization: sevenUtil,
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
                    fiveHourResetsAt: g.resetTime,
                    sevenDayUtilization: nil,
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
                    fiveHourResetsAt: c.resetTime,
                    sevenDayUtilization: nil,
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
