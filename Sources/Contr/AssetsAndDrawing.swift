import AppKit

// MARK: - Colors

let claudeGreen = NSColor(srgbRed: 0.20, green: 0.90, blue: 0.35, alpha: 1)
let agyBlue = NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1)
let agyPurple = NSColor(srgbRed: 0.68, green: 0.42, blue: 0.98, alpha: 1)

let claudeBarColor = NSColor(name: nil) { appearance in
    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return isDark
        ? claudeGreen
        : NSColor(srgbRed: 0.14, green: 0.72, blue: 0.28, alpha: 1)
}

let agyBlueBarColor = NSColor(name: nil) { appearance in
    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return isDark
        ? agyBlue
        : NSColor(srgbRed: 0.18, green: 0.45, blue: 0.90, alpha: 1)
}

let agyPurpleBarColor = NSColor(name: nil) { appearance in
    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return isDark
        ? agyPurple
        : NSColor(srgbRed: 0.54, green: 0.28, blue: 0.86, alpha: 1)
}

// MARK: - Service Icons

private let claudeSVG = """
<svg role="img" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><title>Claude</title><path fill="#D97757" d="m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z"/></svg>
"""

private let agyIconBase64 = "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"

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

// MARK: - Topbar Circular Gauges

/// Draws one circular gauge: percentage in the center, notched track with badge ("5h"/"7d") at top, and colored usage arc.
func drawGauge(badge: String, fraction: Double?, in rect: NSRect, arcColor: NSColor) {
    let lineWidth: CGFloat = 2.8
    let radius: CGFloat = (min(rect.width, rect.height - 1.4) - lineWidth) / 2
    let center = NSPoint(x: rect.midX, y: rect.minY + lineWidth / 2 + 0.35 + radius)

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

func makeStatusIcon(for provider: UsageProvider, quota: ProviderQuota?, showLogo: Bool) -> NSImage {
    let gaugeWidth: CGFloat = 28, gaugeHeight: CGFloat = 28, gap: CGFloat = 5
    let iconSize: CGFloat = 19
    let iconGap: CGFloat = 5
    let serviceIcon = provider.serviceIcon
    let hasIcon = showLogo && serviceIcon != nil
    let width: CGFloat = hasIcon ? (iconSize + iconGap + gaugeWidth * 2 + gap) : (gaugeWidth * 2 + gap)

    let image = NSImage(size: NSSize(width: width, height: gaugeHeight), flipped: false) { _ in
        var xOffset: CGFloat = 0
        if hasIcon, let icon = serviceIcon {
            let iconRect = NSRect(x: 0, y: (gaugeHeight - iconSize) / 2, width: iconSize, height: iconSize)
            icon.draw(in: iconRect)
            xOffset = iconSize + iconGap
        }
        drawGauge(badge: "5h", fraction: quota?.fiveHour.fraction, in: NSRect(x: xOffset, y: 0, width: gaugeWidth, height: gaugeHeight), arcColor: provider.gaugeArcColor)
        drawGauge(badge: "7d", fraction: quota?.sevenDay.fraction, in: NSRect(x: xOffset + gaugeWidth + gap, y: 0, width: gaugeWidth, height: gaugeHeight), arcColor: provider.gaugeArcColor)
        return true
    }
    image.isTemplate = false
    return image
}

// MARK: - Dropdown Menu Custom Views

func colorDotImage(color: NSColor, diameter: CGFloat = 8) -> NSImage {
    let img = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
        color.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
    }
    img.isTemplate = false
    return img
}

let menuViewDefaultWidth: CGFloat = 304

final class ProviderHeaderMenuItemView: NSView {
    static let defaultHeight: CGFloat = 26

    private let provider: UsageProvider
    private var trailingText: String?

    init(provider: UsageProvider, trailingText: String?) {
        self.provider = provider
        self.trailingText = trailingText
        super.init(frame: NSRect(x: 0, y: 0, width: menuViewDefaultWidth, height: Self.defaultHeight))
        self.autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityLabel(provider.displayName)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func update(trailingText: String?) {
        self.trailingText = trailingText
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let padX: CGFloat = 14
        var x = padX

        // Service icon (15x15)
        if let icon = provider.serviceIcon {
            let iconSize: CGFloat = 15
            let iconY = (bounds.height - iconSize) / 2 + 1
            icon.draw(in: NSRect(x: x, y: iconY, width: iconSize, height: iconSize))
            x += iconSize + 6
        }

        // Provider title
        let titleAttr = NSAttributedString(
            string: provider.displayName,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        let titleSize = titleAttr.size()
        let titleY = (bounds.height - titleSize.height) / 2 + 1
        titleAttr.draw(at: NSPoint(x: x, y: titleY))

        // Trailing status (e.g., "10:35" or "Loading…")
        if let trailing = trailingText, !trailing.isEmpty {
            let trailingAttr = NSAttributedString(
                string: trailing,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]
            )
            let trailingSize = trailingAttr.size()
            let trailingX = bounds.width - padX - trailingSize.width
            let trailingY = (bounds.height - trailingSize.height) / 2 + 1
            if trailingX > x + titleSize.width + 8 {
                trailingAttr.draw(at: NSPoint(x: trailingX, y: trailingY))
            }
        }
    }
}

final class UsageBarMenuItemView: NSView {
    static let fullHeight: CGFloat = 50
    static let compactHeight: CGFloat = 34

    private let label: String
    private let accentColor: NSColor
    private var utilPercent: Double?
    private var resetStr: String?

    init(label: String, utilPercent: Double?, resetStr: String?, accentColor: NSColor) {
        self.label = label
        self.accentColor = accentColor
        self.utilPercent = utilPercent
        self.resetStr = resetStr
        let h = Self.height(for: utilPercent, resetStr: resetStr)
        super.init(frame: NSRect(x: 0, y: 0, width: menuViewDefaultWidth, height: h))
        self.autoresizingMask = [.width]
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    private static func height(for utilPercent: Double?, resetStr: String?) -> CGFloat {
        let hasReset = resetStr != nil && resetStr != "–"
        return (utilPercent != nil || hasReset) ? fullHeight : compactHeight
    }

    func update(utilPercent: Double?, resetStr: String?) {
        self.utilPercent = utilPercent
        self.resetStr = resetStr
        let targetHeight = Self.height(for: utilPercent, resetStr: resetStr)
        if abs(frame.height - targetHeight) > 0.5 {
            setFrameSize(NSSize(width: max(menuViewDefaultWidth, frame.width), height: targetHeight))
        }
        updateAccessibility()
        needsDisplay = true
    }

    private func updateAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityLabel(UsageFormatter.accessibilityLine(label: label, utilPercent: utilPercent, resetStr: resetStr))
    }

    override func draw(_ dirtyRect: NSRect) {
        let padX: CGFloat = 14
        let contentWidth = max(0, bounds.width - padX * 2)
        guard contentWidth > 0 else { return }

        // Top row: window label on left, "% used" (or "–") on right
        let labelAttr = NSAttributedString(
            string: label,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        let labelSize = labelAttr.size()
        labelAttr.draw(at: NSPoint(x: padX, y: 4))

        let rightAttr: NSAttributedString
        if let util = utilPercent {
            let usedInt = Int(max(0, min(100, util)).rounded())
            rightAttr = NSAttributedString(
                string: "\(usedInt)% used",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
            )
        } else {
            rightAttr = NSAttributedString(
                string: "–",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
        }
        let rightSize = rightAttr.size()
        rightAttr.draw(at: NSPoint(
            x: bounds.width - padX - rightSize.width,
            y: 4 + (labelSize.height - rightSize.height) / 2
        ))

        // Linear progress bar
        let barHeight: CGFloat = 6
        let barRadius: CGFloat = barHeight / 2
        let barY: CGFloat = 23
        let trackRect = NSRect(x: padX, y: barY, width: contentWidth, height: barHeight)
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: barRadius, yRadius: barRadius)
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        trackPath.fill()

        if let util = utilPercent {
            let clamped = max(0.0, min(100.0, util))
            let usedInt = Int(clamped.rounded())
            if usedInt > 0 {
                let fraction = clamped / 100.0
                let fillWidth = min(contentWidth, max(barHeight, contentWidth * CGFloat(fraction)))
                let fillRect = NSRect(x: padX, y: barY, width: fillWidth, height: barHeight)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: barRadius, yRadius: barRadius)
                accentColor.setFill()
                fillPath.fill()
            }
        }

        // Bottom row: "% left" on left, "Resets ..." on right
        let subtitleY: CGFloat = 32
        if let util = utilPercent {
            let usedInt = Int(max(0, min(100, util)).rounded())
            let leftInt = max(0, 100 - usedInt)
            let leftAttr = NSAttributedString(
                string: "\(leftInt)% left",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
            leftAttr.draw(at: NSPoint(x: padX, y: subtitleY))
        }

        if let resetStr = resetStr, resetStr != "–" {
            let resetAttr = NSAttributedString(
                string: "Resets \(resetStr)",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
            let resetSize = resetAttr.size()
            resetAttr.draw(at: NSPoint(x: bounds.width - padX - resetSize.width, y: subtitleY))
        }
    }
}
