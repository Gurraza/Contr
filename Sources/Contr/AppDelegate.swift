import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let enabledProvidersKey = "enabledProviders"
    private static let showLogosKey = "showServiceLogos"
    private static let didSetupLoginKey = "didSetupLogin"

    private var statusItems: [UsageProvider: NSStatusItem] = [:]
    private var enabledProviders: Set<UsageProvider> = []
    private var statuses: [UsageProvider: ProviderStatus] = [:]
    private var loginErrorNote: String?

    private weak var activeOpenMenu: NSMenu?
    private var openMenuViews: [UsageProvider: (header: ProviderHeaderMenuItemView, five: UsageBarMenuItemView, seven: UsageBarMenuItemView)] = [:]
    private var timer: Timer?

    private var showLogos: Bool {
        get { UserDefaults.standard.bool(forKey: Self.showLogosKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.showLogosKey) }
    }

    private var orderedEnabledProviders: [UsageProvider] {
        UsageProvider.allCases.filter { enabledProviders.contains($0) }
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        if UserDefaults.standard.object(forKey: Self.showLogosKey) == nil {
            UserDefaults.standard.set(true, forKey: Self.showLogosKey)
        }

        enabledProviders = loadEnabledProviders()
        for provider in UsageProvider.allCases {
            statuses[provider] = .loading
        }

        syncStatusItems(initialLaunch: true)

        // Enable launch at login once, on first run; the menu toggle can turn it off.
        if !UserDefaults.standard.bool(forKey: Self.didSetupLoginKey) {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: Self.didSetupLoginKey)
        }

        refreshAll(force: false)

        // 5 minutes, with tolerance so the system can coalesce wakeups.
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.refreshAll(force: false)
        }
        timer?.tolerance = 60

        // Refresh right after waking from sleep.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    // MARK: - Persistence & Migration

    private func loadEnabledProviders() -> Set<UsageProvider> {
        let defaults = UserDefaults.standard
        if let savedRaw = defaults.stringArray(forKey: Self.enabledProvidersKey) {
            let parsed = Set(savedRaw.compactMap { UsageProvider(rawValue: $0) })
            if !parsed.isEmpty {
                return parsed
            }
        }

        // Migrate smoothly from legacy preferences if present, otherwise enable all three.
        var migrated: Set<UsageProvider> = []
        let legacySource = defaults.string(forKey: "claudeUsageSource")
        let legacyShowAgyObj = defaults.object(forKey: "showAgyUsage")
        let legacyShowAgy = legacyShowAgyObj == nil ? true : defaults.bool(forKey: "showAgyUsage")

        if legacySource == "agy" {
            if legacyShowAgy { migrated.insert(.agyGemini) }
            migrated.insert(.agyClaudeGPT)
        } else if legacySource == "claudeCode" {
            migrated.insert(.claude)
            if legacyShowAgy { migrated.insert(.agyGemini) }
        } else {
            migrated.insert(.claude)
            if legacyShowAgy {
                migrated.insert(.agyGemini)
                migrated.insert(.agyClaudeGPT)
            }
        }

        if migrated.isEmpty {
            migrated = Set(UsageProvider.allCases)
        }
        saveEnabledProviders(migrated)
        return migrated
    }

    private func saveEnabledProviders(_ providers: Set<UsageProvider>) {
        let orderedRaw = UsageProvider.allCases
            .filter { providers.contains($0) }
            .map { $0.rawValue }
        UserDefaults.standard.set(orderedRaw, forKey: Self.enabledProvidersKey)
    }

    // MARK: - Status Items

    private func syncStatusItems(initialLaunch: Bool = false) {
        // Remove disabled items
        for (provider, item) in statusItems where !enabledProviders.contains(provider) {
            NSStatusBar.system.removeStatusItem(item)
            statusItems.removeValue(forKey: provider)
        }

        // Create missing enabled items (reverse order on initial launch so left-to-right matches enum order)
        let creationOrder = initialLaunch ? Array(UsageProvider.allCases.reversed()) : UsageProvider.allCases
        for provider in creationOrder where enabledProviders.contains(provider) && statusItems[provider] == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = provider.statusItemAutosaveName

            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = self
            populateUnifiedMenu(menu, trackViews: false)
            item.menu = menu

            statusItems[provider] = item
        }

        for provider in orderedEnabledProviders {
            updateStatusButton(for: provider)
        }
    }

    private func updateStatusButton(for provider: UsageProvider) {
        guard let item = statusItems[provider] else { return }
        let status = statuses[provider] ?? .loading
        let quota = status.quota

        item.button?.imageScaling = .scaleNone
        item.button?.image = makeStatusIcon(for: provider, quota: quota, showLogo: showLogos)

        switch status {
        case .loading:
            item.button?.toolTip = "\(provider.displayName) – Loading…"
        case .loaded(let q):
            let five = UsageFormatter.percent(q.fiveHour.utilization)
            let seven = UsageFormatter.percent(q.sevenDay.utilization)
            item.button?.toolTip = "\(provider.displayName) (5h: \(five), \(q.sevenDay.label): \(seven))"
        case .error(let err, let cached):
            if let q = cached {
                let five = UsageFormatter.percent(q.fiveHour.utilization)
                let seven = UsageFormatter.percent(q.sevenDay.utilization)
                item.button?.toolTip = "\(provider.displayName) (5h: \(five), \(q.sevenDay.label): \(seven)) – \(err.message(for: provider))"
            } else {
                item.button?.toolTip = "\(provider.displayName) – \(err.message(for: provider))"
            }
        }
    }

    // MARK: - Unified Dropdown Menu (NSMenuDelegate)

    func menuWillOpen(_ menu: NSMenu) {
        activeOpenMenu = menu
        populateUnifiedMenu(menu, trackViews: true)
    }

    func menuDidClose(_ menu: NSMenu) {
        if activeOpenMenu === menu {
            activeOpenMenu = nil
            openMenuViews.removeAll()
        }
    }

    private func refreshOpenMenuIfNeeded(for provider: UsageProvider) {
        guard let menu = activeOpenMenu, enabledProviders.contains(provider) else { return }
        if case .loaded(let q) = statuses[provider], let views = openMenuViews[provider] {
            views.header.update(trailingText: "Updated \(UsageFormatter.timeString(from: q.updatedAt))")
            views.five.update(utilPercent: q.fiveHour.utilization, resetStr: UsageFormatter.resetText(q.fiveHour.resetsAt))
            views.seven.update(utilPercent: q.sevenDay.utilization, resetStr: UsageFormatter.resetText(q.sevenDay.resetsAt))
        } else {
            populateUnifiedMenu(menu, trackViews: true)
        }
    }

    private func populateUnifiedMenu(_ menu: NSMenu, trackViews: Bool) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        if trackViews {
            openMenuViews.removeAll()
        }

        let visibleProviders = orderedEnabledProviders

        for (index, provider) in visibleProviders.enumerated() {
            if index > 0 {
                menu.addItem(.separator())
            }
            addProviderSection(provider, to: menu, trackViews: trackViews)
        }

        if let loginErr = loginErrorNote {
            menu.addItem(.separator())
            let errItem = NSMenuItem(title: loginErr, action: nil, keyEquivalent: "")
            errItem.isEnabled = false
            menu.addItem(errItem)
        }

        menu.addItem(.separator())

        // Tracker toggles
        let trackersHeader = NSMenuItem(title: "Show Trackers", action: nil, keyEquivalent: "")
        trackersHeader.isEnabled = false
        trackersHeader.attributedTitle = NSAttributedString(
            string: "Show Trackers",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        menu.addItem(trackersHeader)

        for provider in UsageProvider.allCases {
            let isOn = enabledProviders.contains(provider)
            let toggleItem = NSMenuItem(
                title: provider.displayName,
                action: #selector(toggleProvider(_:)),
                keyEquivalent: ""
            )
            toggleItem.target = self
            toggleItem.representedObject = provider.rawValue
            toggleItem.state = isOn ? .on : .off
            toggleItem.image = colorDotImage(color: provider.gaugeArcColor)
            if isOn && enabledProviders.count == 1 {
                toggleItem.isEnabled = false
                toggleItem.toolTip = "At least one tracker must remain visible"
            } else {
                toggleItem.isEnabled = true
            }
            menu.addItem(toggleItem)
        }

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh", action: #selector(manualRefreshAll), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let logosItem = NSMenuItem(title: "Show Logos in Menu Bar", action: #selector(toggleLogos), keyEquivalent: "")
        logosItem.target = self
        logosItem.state = showLogos ? .on : .off
        menu.addItem(logosItem)

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
    }

    private func addProviderSection(_ provider: UsageProvider, to menu: NSMenu, trackViews: Bool) {
        let status = statuses[provider] ?? .loading

        let trailingText: String?
        switch status {
        case .loading:
            trailingText = "Loading…"
        case .loaded(let q):
            trailingText = "Updated \(UsageFormatter.timeString(from: q.updatedAt))"
        case .error(_, let cached):
            trailingText = cached.map { "Updated \(UsageFormatter.timeString(from: $0.updatedAt))" }
        }

        let headerView = ProviderHeaderMenuItemView(provider: provider, trailingText: trailingText)
        let headerItem = NSMenuItem(title: provider.displayName, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        headerItem.view = headerView
        menu.addItem(headerItem)

        switch status {
        case .loading:
            let fiveView = addBarItem(label: provider.primaryWindowLabel, utilPercent: nil, resetStr: nil, color: provider.linearBarColor, to: menu)
            let sevenView = addBarItem(label: provider.secondaryWindowLabel, utilPercent: nil, resetStr: nil, color: provider.linearBarColor, to: menu)
            if trackViews {
                openMenuViews[provider] = (headerView, fiveView, sevenView)
            }

        case .loaded(let quota):
            let fiveView = addBarItem(
                label: quota.fiveHour.label,
                utilPercent: quota.fiveHour.utilization,
                resetStr: UsageFormatter.resetText(quota.fiveHour.resetsAt),
                color: provider.linearBarColor,
                to: menu
            )
            let sevenView = addBarItem(
                label: quota.sevenDay.label,
                utilPercent: quota.sevenDay.utilization,
                resetStr: UsageFormatter.resetText(quota.sevenDay.resetsAt),
                color: provider.linearBarColor,
                to: menu
            )
            if trackViews {
                openMenuViews[provider] = (headerView, fiveView, sevenView)
            }

        case .error(let err, let cached):
            if let quota = cached {
                _ = addBarItem(
                    label: quota.fiveHour.label,
                    utilPercent: quota.fiveHour.utilization,
                    resetStr: UsageFormatter.resetText(quota.fiveHour.resetsAt),
                    color: provider.linearBarColor,
                    to: menu
                )
                _ = addBarItem(
                    label: quota.sevenDay.label,
                    utilPercent: quota.sevenDay.utilization,
                    resetStr: UsageFormatter.resetText(quota.sevenDay.resetsAt),
                    color: provider.linearBarColor,
                    to: menu
                )
            }
            let noteItem = NSMenuItem(title: err.message(for: provider), action: nil, keyEquivalent: "")
            noteItem.isEnabled = false
            noteItem.attributedTitle = NSAttributedString(
                string: err.message(for: provider),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
            menu.addItem(noteItem)
        }
    }

    @discardableResult
    private func addBarItem(label: String, utilPercent: Double?, resetStr: String?, color: NSColor, to menu: NSMenu) -> UsageBarMenuItemView {
        let view = UsageBarMenuItemView(
            label: label,
            utilPercent: utilPercent,
            resetStr: resetStr,
            accentColor: color
        )
        let item = NSMenuItem(
            title: UsageFormatter.accessibilityLine(label: label, utilPercent: utilPercent, resetStr: resetStr),
            action: nil,
            keyEquivalent: ""
        )
        item.isEnabled = false
        item.view = view
        menu.addItem(item)
        return view
    }

    // MARK: - Actions

    @objc private func toggleProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = UsageProvider(rawValue: raw) else { return }

        if enabledProviders.contains(provider) {
            guard enabledProviders.count > 1 else { return }
            enabledProviders.remove(provider)
            saveEnabledProviders(enabledProviders)
            syncStatusItems()
        } else {
            enabledProviders.insert(provider)
            saveEnabledProviders(enabledProviders)
            syncStatusItems()

            // Fetch immediately if we don't yet have loaded data for this provider
            if case .loaded = statuses[provider] {
                // Already have data; status item is immediately populated
            } else {
                statuses[provider] = .loading
                updateStatusButton(for: provider)
                if provider.isAntigravity {
                    refreshAntigravity()
                } else {
                    refreshClaude(force: true)
                }
            }
        }
    }

    @objc private func toggleLogos() {
        showLogos = !showLogos
        for provider in orderedEnabledProviders {
            updateStatusButton(for: provider)
        }
    }

    @objc private func toggleLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled {
                try svc.unregister()
            } else {
                try svc.register()
            }
            loginErrorNote = nil
        } catch {
            loginErrorNote = "Login item error: \(error.localizedDescription)"
        }
    }

    @objc private func manualRefreshAll() {
        refreshAll(force: true)
    }

    @objc private func handleWake() {
        refreshAll(force: false)
    }

    // MARK: - Fetching

    private var needsClaudeFetch: Bool {
        enabledProviders.contains(.claude)
    }

    private var needsAntigravityFetch: Bool {
        enabledProviders.contains(.agyGemini) || enabledProviders.contains(.agyClaudeGPT)
    }

    private func refreshAll(force: Bool) {
        if needsClaudeFetch {
            refreshClaude(force: force)
        }
        if needsAntigravityFetch {
            refreshAntigravity()
        }
    }

    private func refreshClaude(force: Bool) {
        ClaudeUsageFetcher.shared.fetchQuota(force: force) { [weak self] result in
            DispatchQueue.main.async {
                self?.applyClaudeResult(result)
            }
        }
    }

    private func refreshAntigravity() {
        AgyUsageFetcher.shared.fetchQuotas { [weak self] result in
            DispatchQueue.main.async {
                self?.applyAntigravityResult(result)
            }
        }
    }

    private func applyClaudeResult(_ result: Result<ProviderQuota, UsageError>) {
        switch result {
        case .success(let quota):
            statuses[.claude] = .loaded(quota)
        case .failure(let err):
            let cached: ProviderQuota? = {
                if case .rateLimited = err {
                    return statuses[.claude]?.quota
                }
                return nil
            }()
            statuses[.claude] = .error(err, cached: cached)
        }
        updateStatusButton(for: .claude)
        refreshOpenMenuIfNeeded(for: .claude)
    }

    private func applyAntigravityResult(_ result: Result<[UsageProvider: ProviderQuota], UsageError>) {
        let agyProviders: [UsageProvider] = [.agyGemini, .agyClaudeGPT]
        switch result {
        case .success(let quotasByProvider):
            for provider in agyProviders {
                if let quota = quotasByProvider[provider] {
                    statuses[provider] = .loaded(quota)
                } else {
                    statuses[provider] = .error(.other("No quota data found"), cached: nil)
                }
                updateStatusButton(for: provider)
                refreshOpenMenuIfNeeded(for: provider)
            }
        case .failure(let err):
            for provider in agyProviders {
                let cached: ProviderQuota? = {
                    if case .rateLimited = err {
                        return statuses[provider]?.quota
                    }
                    return nil
                }()
                statuses[provider] = .error(err, cached: cached)
                updateStatusButton(for: provider)
                refreshOpenMenuIfNeeded(for: provider)
            }
        }
    }
}
