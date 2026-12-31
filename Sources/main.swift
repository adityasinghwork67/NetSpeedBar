import AppKit
import Darwin
import Foundation
import ServiceManagement

// MARK: - Models & Settings

enum SpeedUnit: String {
    case bytes = "bytes"
    case bits = "bits"
}

enum MenuBarStyle: String {
    case stacked = "stacked"
    case singleLine = "singleLine"
}

enum UnitLabelStyle: String {
    case full = "full"       // e.g. 56.0 KB/s, 448 Kbps
    case compact = "compact" // e.g. 56.0K, 448K
}

struct NetworkSnapshot {
    let downloadBytesPerSec: Double
    let uploadBytesPerSec: Double
    let peakDownloadBytesPerSec: Double
    let peakUploadBytesPerSec: Double
    let totalDownloadedBytes: UInt64
    let totalUploadedBytes: UInt64
    let activeInterface: String
    let availableInterfaces: [String]
}

enum SpeedFormatter {
    static func format(_ bytesPerSec: Double, unit: SpeedUnit, labelStyle: UnitLabelStyle) -> String {
        switch labelStyle {
        case .compact:
            return compact(bytesPerSec, unit: unit)
        case .full:
            return full(bytesPerSec, unit: unit)
        }
    }

    static func full(_ bytesPerSec: Double, unit: SpeedUnit) -> String {
        let isBits = (unit == .bits)
        let value = max(0, isBits ? bytesPerSec * 8.0 : bytesPerSec)
        let suffix = isBits ? "bps" : "B/s"
        let kb: Double = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0

        if value < 1000 {
            return String(format: "%.0f %@", value, suffix)
        } else if value < mb {
            let v = value / kb
            return v >= 100
                ? String(format: "%.0f K%@", v, suffix)
                : String(format: "%.1f K%@", v, suffix)
        } else if value < gb {
            let v = value / mb
            return v >= 100
                ? String(format: "%.0f M%@", v, suffix)
                : String(format: "%.1f M%@", v, suffix)
        } else {
            return String(format: "%.1f G%@", value / gb, suffix)
        }
    }

    static func compact(_ bytesPerSec: Double, unit: SpeedUnit) -> String {
        let isBits = (unit == .bits)
        let value = max(0, isBits ? bytesPerSec * 8.0 : bytesPerSec)
        let kb: Double = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0

        if value < kb {
            return String(format: "%3.0f%@", value, isBits ? "b" : "B")
        } else if value < mb {
            let v = value / kb
            if v >= 100 {
                return String(format: "%3.0fK", v)
            }
            return String(format: "%3.1fK", v)
        } else if value < gb {
            let v = value / mb
            if v >= 100 {
                return String(format: "%3.0fM", v)
            }
            return String(format: "%3.1fM", v)
        } else {
            let v = value / gb
            return String(format: "%3.1fG", v)
        }
    }

    static func detailed(_ bytesPerSec: Double, unit: SpeedUnit) -> String {
        let isBits = (unit == .bits)
        let value = max(0, isBits ? bytesPerSec * 8.0 : bytesPerSec)
        let suffix = isBits ? "bps" : "B/s"
        let kb: Double = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0

        if value < kb {
            return String(format: "%.0f %@", value, suffix)
        } else if value < mb {
            return String(format: "%.1f K%@", value / kb, suffix)
        } else if value < gb {
            return String(format: "%.2f M%@", value / mb, suffix)
        } else {
            return String(format: "%.2f G%@", value / gb, suffix)
        }
    }

    static func totalBytes(_ total: UInt64) -> String {
        let value = Double(total)
        let kb: Double = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let tb = gb * 1024.0

        if value < kb {
            return String(format: "%.0f B", value)
        } else if value < mb {
            return String(format: "%.1f KB", value / kb)
        } else if value < gb {
            return String(format: "%.2f MB", value / mb)
        } else if value < tb {
            return String(format: "%.2f GB", value / gb)
        } else {
            return String(format: "%.2f TB", value / tb)
        }
    }
}

// MARK: - Network Byte Counter Reader (64-bit via sysctl NET_RT_IFLIST2)

final class NetworkStatsMonitor {
    private var previousCounters: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var previousTime: TimeInterval?

    private var peakDown: Double = 0
    private var peakUp: Double = 0
    private var totalDown: UInt64 = 0
    private var totalUp: UInt64 = 0
    private var lastInterface: String = "—"
    private var cachedDefaultRouteInterface: String?
    private var lastDefaultRouteCheck: TimeInterval = 0

    /// `"auto"` tracks the active default-route interface (works for RNDIS `utun*`,
    /// Wi-Fi `en0`, Ethernet `en*`, VPN, etc. without double-counting).
    /// Setting a specific interface name pins monitoring to that interface.
    var selectedInterface: String = "auto"

    func resetSession() {
        peakDown = 0
        peakUp = 0
        totalDown = 0
        totalUp = 0
    }

    func sample() -> NetworkSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        let allCounters = readInterfaceCounters()
        let available = allCounters.keys.sorted()

        // Refresh default-route interface every ~2 seconds
        if cachedDefaultRouteInterface == nil || (now - lastDefaultRouteCheck) >= 2.0 {
            cachedDefaultRouteInterface = detectDefaultRouteInterface()
            lastDefaultRouteCheck = now
        }

        let targetNames = resolveTrackedInterfaces(
            available: allCounters,
            defaultRoute: cachedDefaultRouteInterface
        )

        var current: [String: (rx: UInt64, tx: UInt64)] = [:]
        for name in targetNames {
            if let value = allCounters[name] {
                current[name] = value
            }
        }

        guard let prevTime = previousTime else {
            previousCounters = allCounters
            previousTime = now
            let active = targetNames.first ?? available.first ?? "—"
            lastInterface = active
            return NetworkSnapshot(
                downloadBytesPerSec: 0,
                uploadBytesPerSec: 0,
                peakDownloadBytesPerSec: 0,
                peakUploadBytesPerSec: 0,
                totalDownloadedBytes: 0,
                totalUploadedBytes: 0,
                activeInterface: active,
                availableInterfaces: available
            )
        }

        let elapsed = max(0.05, now - prevTime)
        var deltaDown: UInt64 = 0
        var deltaUp: UInt64 = 0
        var busiestName = targetNames.first ?? lastInterface
        var busiestDelta: UInt64 = 0

        for (name, cur) in current {
            if let prev = previousCounters[name] {
                let dRx = cur.rx >= prev.rx ? (cur.rx - prev.rx) : 0
                let dTx = cur.tx >= prev.tx ? (cur.tx - prev.tx) : 0
                deltaDown &+= dRx
                deltaUp &+= dTx
                let sum = dRx &+ dTx
                if sum > busiestDelta {
                    busiestDelta = sum
                    busiestName = name
                }
            }
        }

        if busiestDelta > 0 {
            lastInterface = busiestName
        } else if let def = targetNames.first {
            lastInterface = def
        } else if lastInterface == "—" {
            lastInterface = available.first ?? "—"
        }

        previousCounters = allCounters
        previousTime = now

        let downRate = Double(deltaDown) / elapsed
        let upRate = Double(deltaUp) / elapsed

        totalDown &+= deltaDown
        totalUp &+= deltaUp
        if downRate > peakDown { peakDown = downRate }
        if upRate > peakUp { peakUp = upRate }

        return NetworkSnapshot(
            downloadBytesPerSec: downRate,
            uploadBytesPerSec: upRate,
            peakDownloadBytesPerSec: peakDown,
            peakUploadBytesPerSec: peakUp,
            totalDownloadedBytes: totalDown,
            totalUploadedBytes: totalUp,
            activeInterface: lastInterface,
            availableInterfaces: available
        )
    }

    private func resolveTrackedInterfaces(
        available: [String: (rx: UInt64, tx: UInt64)],
        defaultRoute: String?
    ) -> [String] {
        if selectedInterface != "auto" {
            return available[selectedInterface] != nil ? [selectedInterface] : []
        }

        // 1. If we know the default route interface (e.g., utun9 for RNDIS USB tethering,
        //    en0 for Wi-Fi, en5 for Ethernet), track it directly so we capture RNDIS/VPN/etc.
        //    and never double-count.
        if let def = defaultRoute, available[def] != nil {
            return [def]
        }

        // 2. Fallback: track physical/tethering interfaces (en*, pdp_ip*, bridge*)
        return available.keys.filter {
            $0.hasPrefix("en") || $0.hasPrefix("pdp_ip") || $0.hasPrefix("bridge")
        }.sorted()
    }

    private func detectDefaultRouteInterface() -> String? {
        // Query BSD routing table for IPv4 default route (0.0.0.0)
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_GATEWAY]
        var length: Int = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else {
            return nil
        }

        var defaultIfName: String?
        buffer.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset + MemoryLayout<rt_msghdr>.size <= length {
                let rtm = base.advanced(by: offset).assumingMemoryBound(to: rt_msghdr.self).pointee
                let msgLen = Int(rtm.rtm_msglen)
                if msgLen <= 0 || offset + msgLen > length { break }

                if (rtm.rtm_addrs & RTA_DST) != 0 && rtm.rtm_index > 0 {
                    let dstOffset = offset + MemoryLayout<rt_msghdr>.size
                    if dstOffset + MemoryLayout<sockaddr_in>.size <= offset + msgLen {
                        let dst = base.advanced(by: dstOffset).assumingMemoryBound(to: sockaddr_in.self).pointee
                        if dst.sin_family == UInt8(AF_INET) && dst.sin_addr.s_addr == 0 {
                            var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                            if if_indextoname(UInt32(rtm.rtm_index), &nameBuf) != nil {
                                defaultIfName = String(cString: nameBuf)
                                break
                            }
                        }
                    }
                }
                offset += msgLen
            }
        }
        return defaultIfName
    }

    private func isCandidateInterface(_ name: String) -> Bool {
        // Include physical (en*), RNDIS/USB/VPN tunnels (utun*, ppp*, ipsec*),
        // cellular (pdp_ip*), and bridge interfaces. Exclude loopback/internal Apple wireless.
        if name.hasPrefix("lo") || name.hasPrefix("awdl") || name.hasPrefix("llw") ||
            name.hasPrefix("anpi") || name.hasPrefix("gif") || name.hasPrefix("stf") ||
            name.hasPrefix("nan") || name.hasPrefix("ap") {
            return false
        }
        return true
    }

    private func readInterfaceCounters() -> [String: (rx: UInt64, tx: UInt64)] {
        var result: [String: (rx: UInt64, tx: UInt64)] = [:]
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length: Int = 0

        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else {
            return result
        }

        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else {
            return result
        }

        buffer.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0

            while offset + MemoryLayout<if_msghdr>.size <= length {
                let hdrPtr = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr.self)
                let msgLen = Int(hdrPtr.pointee.ifm_msglen)
                if msgLen <= 0 || offset + msgLen > length {
                    break
                }

                if hdrPtr.pointee.ifm_type == UInt8(RTM_IFINFO2) &&
                    msgLen >= MemoryLayout<if_msghdr2>.size {
                    let msg2 = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr2.self).pointee
                    let flags = Int32(msg2.ifm_flags)
                    let isUp = (flags & IFF_UP) != 0
                    let isLoopback = (flags & IFF_LOOPBACK) != 0

                    if isUp && !isLoopback {
                        let sdlOffset = offset + MemoryLayout<if_msghdr2>.size
                        if sdlOffset + MemoryLayout<sockaddr_dl>.size <= offset + msgLen {
                            let sdlPtr = base.advanced(by: sdlOffset).assumingMemoryBound(to: sockaddr_dl.self)
                            let nameLen = Int(sdlPtr.pointee.sdl_nlen)
                            if nameLen > 0 {
                                let nameStart = sdlPtr.withMemoryRebound(to: UInt8.self, capacity: nameLen + 12) { ptr in
                                    // Offset of sdl_data within sockaddr_dl
                                    ptr.advanced(by: 8)
                                }
                                let maxAvail = (offset + msgLen) - (sdlOffset + 8)
                                if nameLen <= maxAvail {
                                    let nameBytes = UnsafeBufferPointer(start: nameStart, count: nameLen)
                                    let name = String(bytes: nameBytes, encoding: .utf8) ?? ""
                                    if isCandidateInterface(name) {
                                        let rx = msg2.ifm_data.ifi_ibytes
                                        let tx = msg2.ifm_data.ifi_obytes
                                        result[name] = (rx: rx, tx: tx)
                                    }
                                }
                            }
                        }
                    }
                }

                offset += msgLen
            }
        }

        return result
    }
}

struct AppUsageEntry {
    let appName: String
    let icon: NSImage?
    var downBytesPerSec: Double
    var upBytesPerSec: Double
    var totalDownBytes: UInt64
    var totalUpBytes: UInt64

    var totalBytes: UInt64 { totalDownBytes &+ totalUpBytes }
}

// MARK: - Background Per-App Data Usage Tracker (via nettop, no sudo required)

final class PerAppDataTracker {
    private let queue = DispatchQueue(label: "com.local.NetSpeedBar.perAppTracker", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var isSampling = false

    private var previousByPid: [Int32: (rx: UInt64, tx: UInt64)] = [:]
    private var lastSampleTime: TimeInterval?
    private var totalsByApp: [String: (down: UInt64, up: UInt64)] = [:]
    private var ratesByApp: [String: (down: Double, up: Double)] = [:]
    private var appPathByName: [String: String] = [:]
    private var iconCache: [String: NSImage] = [:]
    private var hasBaseline = false

    private(set) var isEnabled: Bool = false
    var onUpdate: (([AppUsageEntry]) -> Void)?

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            start()
        } else {
            stop()
        }
    }

    func reset() {
        queue.async { [weak self] in
            guard let self else { return }
            self.totalsByApp.removeAll()
            self.ratesByApp.removeAll()
            self.notifyUpdate()
        }
    }

    func snapshotNow() -> [AppUsageEntry] {
        var result: [AppUsageEntry] = []
        queue.sync {
            result = self.buildEntries()
        }
        return result
    }

    private func start() {
        stop()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 3.0)
        timer.setEventHandler { [weak self] in
            self?.sampleOnce()
        }
        self.timer = timer
        timer.resume()
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        isSampling = false
    }

    private func sampleOnce() {
        guard isEnabled, !isSampling else { return }
        isSampling = true
        defer { isSampling = false }

        let output = runNettop()
        guard !output.isEmpty else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = lastSampleTime.map { max(0.5, now - $0) } ?? 3.0

        var currentByPid: [Int32: (rx: UInt64, tx: UInt64)] = [:]
        var deltaByApp: [String: (down: UInt64, up: UInt64)] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(",") { continue }
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }

            let procField = String(cols[0])
            guard let dotIdx = procField.lastIndex(of: ".") else { continue }
            let pidStr = procField[procField.index(after: dotIdx)...]
            guard let pid = Int32(pidStr),
                  let rx = UInt64(cols[1]),
                  let tx = UInt64(cols[2]) else { continue }

            currentByPid[pid] = (rx: rx, tx: tx)

            if !hasBaseline { continue }

            let prev = previousByPid[pid]
            let dRx: UInt64
            let dTx: UInt64
            if let prev {
                // Only add forward deltas; if PID restarted, counters drop and we skip that sample.
                dRx = rx >= prev.rx ? (rx - prev.rx) : 0
                dTx = tx >= prev.tx ? (tx - prev.tx) : 0
            } else {
                // Newly seen process since last poll
                dRx = rx
                dTx = tx
            }

            if dRx == 0 && dTx == 0 { continue }

            let rawName = String(procField[..<dotIdx])
            let appName = resolveAppName(pid: pid, fallbackName: rawName)
            var existing = deltaByApp[appName] ?? (down: 0, up: 0)
            existing.down &+= dRx
            existing.up &+= dTx
            deltaByApp[appName] = existing
        }

        previousByPid = currentByPid
        lastSampleTime = now

        if !hasBaseline {
            hasBaseline = true
            return
        }

        // Decay rates for idle apps, update active apps
        ratesByApp.removeAll()
        for (app, delta) in deltaByApp {
            var total = totalsByApp[app] ?? (down: 0, up: 0)
            total.down &+= delta.down
            total.up &+= delta.up
            totalsByApp[app] = total

            ratesByApp[app] = (
                down: Double(delta.down) / elapsed,
                up: Double(delta.up) / elapsed
            )
        }

        notifyUpdate()
    }

    private func notifyUpdate() {
        let entries = buildEntries()
        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?(entries)
        }
    }

    private func buildEntries() -> [AppUsageEntry] {
        var list: [AppUsageEntry] = []
        list.reserveCapacity(totalsByApp.count)

        for (app, total) in totalsByApp {
            let rate = ratesByApp[app] ?? (down: 0, up: 0)
            let icon = iconForApp(named: app)
            list.append(AppUsageEntry(
                appName: app,
                icon: icon,
                downBytesPerSec: rate.down,
                upBytesPerSec: rate.up,
                totalDownBytes: total.down,
                totalUpBytes: total.up
            ))
        }

        list.sort { a, b in
            if a.totalBytes != b.totalBytes {
                return a.totalBytes > b.totalBytes
            }
            return a.appName.localizedCaseInsensitiveCompare(b.appName) == .orderedAscending
        }
        return list
    }

    private func resolveAppName(pid: Int32, fallbackName: String) -> String {
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if len > 0 {
            let fullPath = String(cString: pathBuffer)
            if let appRange = fullPath.range(of: ".app/") ?? fullPath.range(of: ".app", options: .backwards) {
                let appPath = String(fullPath[..<appRange.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let normalizedPath = appPath.hasPrefix("/") ? appPath : "/\(appPath)"
                let name = URL(fileURLWithPath: normalizedPath).deletingPathExtension().lastPathComponent
                if !name.isEmpty {
                    appPathByName[name] = normalizedPath
                    return name
                }
            }
        }

        // Fallback cleanup for helper process names truncated by nettop
        var cleaned = fallbackName
        for suffix in [" Helper", " Hel", " GPU", " Renderer", " Networking"] {
            if cleaned.hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count))
            }
        }
        return cleaned.isEmpty ? fallbackName : cleaned
    }

    private func iconForApp(named name: String) -> NSImage? {
        if let cached = iconCache[name] { return cached }
        var image: NSImage?
        if let path = appPathByName[name], FileManager.default.fileExists(atPath: path) {
            image = NSWorkspace.shared.icon(forFile: path)
        } else {
            image = NSWorkspace.shared.icon(forFileType: "app")
        }
        if let image {
            image.size = NSSize(width: 20, height: 20)
            iconCache[name] = image
        }
        return image
    }

    private func runNettop() -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        task.arguments = ["-P", "-L", "1", "-J", "bytes_in,bytes_out", "-x"]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
        } catch {
            return ""
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - App Data Usage Dashboard Window

@MainActor
final class AppUsageWindowController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let window: NSWindow
    private let tableView = NSTableView()
    private let subtitleLabel = NSTextField(labelWithString: "Tracking in background")
    private let trackingCheckbox = NSButton(checkboxWithTitle: "Track in background", target: nil, action: nil)
    private let overlayCheckbox = NSButton(checkboxWithTitle: "Floating overlay", target: nil, action: nil)
    private let searchField = NSSearchField()
    private let totalSummaryLabel = NSTextField(labelWithString: "")

    private var allEntries: [AppUsageEntry] = []
    private var filteredEntries: [AppUsageEntry] = []
    private var currentUnit: SpeedUnit = .bytes
    private var activeInterface: String = "—"

    var onToggleTracking: ((Bool) -> Void)?
    var onToggleOverlay: ((Bool) -> Void)?
    var onResetTotals: (() -> Void)?
    var onWindowClosed: (() -> Void)?

    init(isTrackingEnabled: Bool, isOverlayEnabled: Bool) {
        let rect = NSRect(x: 0, y: 0, width: 700, height: 480)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "NetSpeedBar — App Data Usage"
        window.minSize = NSSize(width: 580, height: 340)
        window.center()
        window.delegate = self
        window.isReleasedWhenClosed = false

        trackingCheckbox.state = isTrackingEnabled ? .on : .off
        trackingCheckbox.target = self
        trackingCheckbox.action = #selector(toggleTrackingChanged)

        overlayCheckbox.state = isOverlayEnabled ? .on : .off
        overlayCheckbox.target = self
        overlayCheckbox.action = #selector(toggleOverlayChanged)

        searchField.placeholderString = "Filter apps…"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let resetButton = NSButton(title: "Reset", target: self, action: #selector(resetClicked))
        resetButton.bezelStyle = .rounded

        let titleLabel = NSTextField(labelWithString: "Per-App Data Usage")
        titleLabel.font = NSFont.systemFont(ofSize: 18, weight: .semibold)

        subtitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2

        let appIconView = NSImageView()
        appIconView.image = NSApp.applicationIconImage
        appIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            appIconView.widthAnchor.constraint(equalToConstant: 40),
            appIconView.heightAnchor.constraint(equalToConstant: 40),
        ])

        let leftHeader = NSStackView(views: [appIconView, titleStack])
        leftHeader.orientation = .horizontal
        leftHeader.alignment = .centerY
        leftHeader.spacing = 12

        let rightHeader = NSStackView(views: [overlayCheckbox, trackingCheckbox, resetButton])
        rightHeader.orientation = .horizontal
        rightHeader.alignment = .centerY
        rightHeader.spacing = 12

        let headerRow = NSStackView(views: [leftHeader, NSView(), rightHeader])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let toolbarRow = NSStackView(views: [searchField, NSView(), totalSummaryLabel])
        toolbarRow.orientation = .horizontal
        toolbarRow.alignment = .centerY
        toolbarRow.translatesAutoresizingMaskIntoConstraints = false
        totalSummaryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        totalSummaryLabel.textColor = .secondaryLabelColor

        setupTable()
        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView(frame: rect)
        content.addSubview(headerRow)
        content.addSubview(toolbarRow)
        content.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            headerRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            headerRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),

            toolbarRow.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 12),
            toolbarRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            toolbarRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            searchField.widthAnchor.constraint(equalToConstant: 220),

            scrollView.topAnchor.constraint(equalTo: toolbarRow.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])

        window.contentView = content
    }

    private func setupTable() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.rowHeight = 28
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = NSTableHeaderView()

        let columns: [(id: String, title: String, width: CGFloat, align: NSTextAlignment)] = [
            ("app", "App", 210, .left),
            ("downRate", "↓ Speed", 92, .right),
            ("upRate", "↑ Speed", 92, .right),
            ("downTotal", "↓ Downloaded", 98, .right),
            ("upTotal", "↑ Uploaded", 98, .right),
            ("total", "Total", 94, .right),
        ]

        for col in columns {
            let tableCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.id))
            tableCol.title = col.title
            tableCol.width = col.width
            tableCol.minWidth = 70
            tableCol.headerCell.alignment = col.align
            tableView.addTableColumn(tableCol)
        }
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func update(entries: [AppUsageEntry], unit: SpeedUnit, interface: String, isTracking: Bool, isOverlay: Bool? = nil) {
        allEntries = entries
        currentUnit = unit
        activeInterface = interface
        trackingCheckbox.state = isTracking ? .on : .off
        if let isOverlay {
            overlayCheckbox.state = isOverlay ? .on : .off
        }

        let stateText = isTracking ? "Tracking continuously in background (updates every 3s)" : "Background tracking paused"
        subtitleLabel.stringValue = "\(stateText) · Active interface: \(interface)"

        applyFilterAndReload()
    }

    private func applyFilterAndReload() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            filteredEntries = allEntries
        } else {
            filteredEntries = allEntries.filter { $0.appName.lowercased().contains(query) }
        }

        let sumDown = allEntries.reduce(UInt64(0)) { $0 &+ $1.totalDownBytes }
        let sumUp = allEntries.reduce(UInt64(0)) { $0 &+ $1.totalUpBytes }
        totalSummaryLabel.stringValue = "\(allEntries.count) apps  ·  ↓ \(SpeedFormatter.totalBytes(sumDown))  ↑ \(SpeedFormatter.totalBytes(sumUp))"

        tableView.reloadData()
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilterAndReload()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredEntries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < filteredEntries.count, let colId = tableColumn?.identifier.rawValue else { return nil }
        let entry = filteredEntries[row]

        if colId == "app" {
            let cellId = NSUserInterfaceItemIdentifier("AppCell")
            let cell: NSTableCellView
            if let existing = tableView.makeView(withIdentifier: cellId, owner: self) as? NSTableCellView {
                cell = existing
            } else {
                cell = NSTableCellView()
                cell.identifier = cellId
                let img = NSImageView()
                img.translatesAutoresizingMaskIntoConstraints = false
                let lbl = NSTextField(labelWithString: "")
                lbl.lineBreakMode = .byTruncatingTail
                lbl.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
                lbl.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(img)
                cell.addSubview(lbl)
                cell.imageView = img
                cell.textField = lbl
                NSLayoutConstraint.activate([
                    img.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                    img.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    img.widthAnchor.constraint(equalToConstant: 18),
                    img.heightAnchor.constraint(equalToConstant: 18),
                    lbl.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 7),
                    lbl.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                    lbl.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            cell.imageView?.image = entry.icon
            cell.textField?.stringValue = entry.appName
            return cell
        }

        let cellId = NSUserInterfaceItemIdentifier("MetricCell")
        let cell: NSTableCellView
        if let existing = tableView.makeView(withIdentifier: cellId, owner: self) as? NSTableCellView {
            cell = existing
        } else {
            cell = NSTableCellView()
            cell.identifier = cellId
            let lbl = NSTextField(labelWithString: "")
            lbl.alignment = .right
            lbl.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(lbl)
            cell.textField = lbl
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                lbl.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                lbl.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }

        switch colId {
        case "downRate":
            cell.textField?.stringValue = entry.downBytesPerSec > 0 ? SpeedFormatter.detailed(entry.downBytesPerSec, unit: currentUnit) : "—"
            cell.textField?.textColor = entry.downBytesPerSec > 0 ? .systemGreen : .tertiaryLabelColor
        case "upRate":
            cell.textField?.stringValue = entry.upBytesPerSec > 0 ? SpeedFormatter.detailed(entry.upBytesPerSec, unit: currentUnit) : "—"
            cell.textField?.textColor = entry.upBytesPerSec > 0 ? .systemBlue : .tertiaryLabelColor
        case "downTotal":
            cell.textField?.stringValue = SpeedFormatter.totalBytes(entry.totalDownBytes)
            cell.textField?.textColor = .labelColor
        case "upTotal":
            cell.textField?.stringValue = SpeedFormatter.totalBytes(entry.totalUpBytes)
            cell.textField?.textColor = .labelColor
        case "total":
            cell.textField?.stringValue = SpeedFormatter.totalBytes(entry.totalBytes)
            cell.textField?.textColor = .labelColor
            cell.textField?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        default:
            break
        }
        return cell
    }

    @objc private func toggleTrackingChanged() {
        onToggleTracking?(trackingCheckbox.state == .on)
    }

    @objc private func toggleOverlayChanged() {
        onToggleOverlay?(overlayCheckbox.state == .on)
    }

    @objc private func resetClicked() {
        onResetTotals?()
    }

    func windowWillClose(_ notification: Notification) {
        onWindowClosed?()
    }
}

// MARK: - Floating Always-on-Top Speed Bar Pill

final class FloatingSpeedBarPanel: NSPanel {
    var contextMenuProvider: (() -> NSMenu)?
    var onDoubleClick: (() -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        if let menu = contextMenuProvider?() {
            NSMenu.popUpContextMenu(menu, with: event, for: contentView!)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }
}

@MainActor
final class FloatingSpeedBarController: NSObject {
    private let panel: FloatingSpeedBarPanel
    private let containerView: NSView
    private let visualEffect: NSVisualEffectView
    private let downLabel = NSTextField(labelWithString: "↓ 0 B/s")
    private let upLabel = NSTextField(labelWithString: "↑ 0 B/s")
    private let stack = NSStackView()
    private let pillHeight: CGFloat = 22
    private let positionKey = "FloatingSpeedBarOrigin"

    var isVisible: Bool {
        panel.isVisible
    }

    init(menuProvider: @escaping () -> NSMenu, onDoubleClick: @escaping () -> Void) {
        let initialWidth: CGFloat = 148
        let initialRect = NSRect(x: 0, y: 0, width: initialWidth, height: pillHeight)
        panel = FloatingSpeedBarPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        containerView = NSView(frame: initialRect)
        visualEffect = NSVisualEffectView(frame: initialRect)
        super.init()

        panel.contextMenuProvider = menuProvider
        panel.onDoubleClick = onDoubleClick
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        containerView.wantsLayer = true
        containerView.layer?.cornerRadius = pillHeight / 2
        containerView.layer?.masksToBounds = true
        containerView.layer?.borderWidth = 0.5
        containerView.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor

        // Translucent adaptive glass background that blends with whatever app is behind it
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.alphaValue = 0.42
        visualEffect.translatesAutoresizingMaskIntoConstraints = false

        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        downLabel.font = font
        downLabel.alignment = .right
        downLabel.lineBreakMode = .byClipping

        upLabel.font = font
        upLabel.alignment = .left
        upLabel.lineBreakMode = .byClipping

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.20).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        stack.setViews([downLabel, divider, upLabel], in: .center)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Keep labels crisp (alpha 1.0) above the translucent visualEffect layer
        containerView.addSubview(visualEffect)
        containerView.addSubview(stack)

        NSLayoutConstraint.activate([
            visualEffect.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            visualEffect.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            visualEffect.topAnchor.constraint(equalTo: containerView.topAnchor),
            visualEffect.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: containerView.centerYAnchor),
            divider.widthAnchor.constraint(equalToConstant: 0.75),
            divider.heightAnchor.constraint(equalToConstant: 10),
        ])

        panel.contentView = containerView
        restorePositionOrDefault()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidMove),
            name: NSWindow.didMoveNotification,
            object: panel
        )
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: positionKey)
        placeAtTopRight()
    }

    func update(snapshot: NetworkSnapshot, unit: SpeedUnit, labelStyle: UnitLabelStyle) {
        let downText = SpeedFormatter.format(snapshot.downloadBytesPerSec, unit: unit, labelStyle: labelStyle)
        let upText = SpeedFormatter.format(snapshot.uploadBytesPerSec, unit: unit, labelStyle: labelStyle)

        let downAttr = NSMutableAttributedString(
            string: "↓",
            attributes: [.foregroundColor: NSColor.systemGreen]
        )
        downAttr.append(NSAttributedString(
            string: " \(downText)",
            attributes: [.foregroundColor: NSColor.labelColor.withAlphaComponent(0.92)]
        ))

        let upAttr = NSMutableAttributedString(
            string: "↑",
            attributes: [.foregroundColor: NSColor.systemBlue]
        )
        upAttr.append(NSAttributedString(
            string: " \(upText)",
            attributes: [.foregroundColor: NSColor.labelColor.withAlphaComponent(0.92)]
        ))

        downLabel.attributedStringValue = downAttr
        upLabel.attributedStringValue = upAttr
        downLabel.sizeToFit()
        upLabel.sizeToFit()

        // Tightly hug the content with balanced padding, anchored to the right edge
        let contentWidth = ceil(downLabel.frame.width + upLabel.frame.width + 16 + 10 + 1)
        let minWidth: CGFloat = (labelStyle == .full) ? 142 : 96
        let desiredWidth = max(minWidth, contentWidth)
        if abs(panel.frame.width - desiredWidth) > 2.0 {
            let oldFrame = panel.frame
            let newOriginX = oldFrame.maxX - desiredWidth
            panel.setFrame(NSRect(x: newOriginX, y: oldFrame.origin.y, width: desiredWidth, height: pillHeight), display: true)
        }
    }

    @objc private func windowDidMove(_ notification: Notification) {
        let origin = panel.frame.origin
        UserDefaults.standard.set(NSStringFromPoint(origin), forKey: positionKey)
    }

    private func restorePositionOrDefault() {
        if let saved = UserDefaults.standard.string(forKey: positionKey) {
            let point = NSPointFromString(saved)
            let onScreen = NSScreen.screens.contains { screen in
                screen.visibleFrame.insetBy(dx: -20, dy: -20).contains(point)
            }
            if onScreen {
                panel.setFrameOrigin(point)
                return
            }
        }
        placeAtTopRight()
    }

    private func placeAtTopRight() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let x = visible.maxX - panel.frame.width - 14
        let y = visible.maxY - panel.frame.height - 8
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

// MARK: - App Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private let monitor = NetworkStatsMonitor()
    private let perAppTracker = PerAppDataTracker()
    private var appUsageWindow: AppUsageWindowController?
    private var latestAppUsage: [AppUsageEntry] = []
    private var timer: Timer?
    private var statusItem: NSStatusItem!
    private var floatingBar: FloatingSpeedBarController!
    private var latestSnapshot = NetworkSnapshot(
        downloadBytesPerSec: 0,
        uploadBytesPerSec: 0,
        peakDownloadBytesPerSec: 0,
        peakUploadBytesPerSec: 0,
        totalDownloadedBytes: 0,
        totalUploadedBytes: 0,
        activeInterface: "—",
        availableInterfaces: []
    )

    private var selectedInterface: String {
        get { defaults.string(forKey: "selectedInterface") ?? "auto" }
        set {
            defaults.set(newValue, forKey: "selectedInterface")
            monitor.selectedInterface = newValue
        }
    }

    private var speedUnit: SpeedUnit {
        get { SpeedUnit(rawValue: defaults.string(forKey: "speedUnit") ?? "") ?? .bytes }
        set { defaults.set(newValue.rawValue, forKey: "speedUnit") }
    }

    private var menuBarStyle: MenuBarStyle {
        get { MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .stacked }
        set { defaults.set(newValue.rawValue, forKey: "menuBarStyle") }
    }

    private var unitLabelStyle: UnitLabelStyle {
        get { UnitLabelStyle(rawValue: defaults.string(forKey: "unitLabelStyle") ?? "") ?? .full }
        set { defaults.set(newValue.rawValue, forKey: "unitLabelStyle") }
    }

    private var refreshInterval: TimeInterval {
        get {
            let val = defaults.double(forKey: "refreshInterval")
            return val > 0 ? val : 1.0
        }
        set {
            defaults.set(newValue, forKey: "refreshInterval")
            restartTimer()
        }
    }

    private var showFloatingBar: Bool {
        get {
            if defaults.object(forKey: "showFloatingBar") == nil {
                return true
            }
            return defaults.bool(forKey: "showFloatingBar")
        }
        set {
            defaults.set(newValue, forKey: "showFloatingBar")
            if newValue {
                floatingBar.show()
            } else {
                floatingBar.hide()
            }
        }
    }

    private var trackPerAppData: Bool {
        get {
            if defaults.object(forKey: "trackPerAppData") == nil {
                return true
            }
            return defaults.bool(forKey: "trackPerAppData")
        }
        set {
            defaults.set(newValue, forKey: "trackPerAppData")
            perAppTracker.setEnabled(newValue)
            appUsageWindow?.update(
                entries: latestAppUsage,
                unit: speedUnit,
                interface: latestSnapshot.activeInterface,
                isTracking: newValue
            )
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor.selectedInterface = selectedInterface
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "NetSpeedBarStatusItem"

        if let button = statusItem.button {
            button.imagePosition = .noImage
            button.title = ""
        }

        let menu = buildMenu()
        menu.delegate = self
        statusItem.menu = menu

        floatingBar = FloatingSpeedBarController(
            menuProvider: { [weak self] in self?.buildMenu() ?? NSMenu() },
            onDoubleClick: { [weak self] in self?.openAppUsageWindow() }
        )
        if showFloatingBar {
            floatingBar.show()
        }

        perAppTracker.onUpdate = { [weak self] entries in
            guard let self else { return }
            self.latestAppUsage = entries
            self.appUsageWindow?.update(
                entries: entries,
                unit: self.speedUnit,
                interface: self.latestSnapshot.activeInterface,
                isTracking: self.trackPerAppData
            )
        }
        perAppTracker.setEnabled(trackPerAppData)

        tick()
        restartTimer()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openAppUsageWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
    }

    private func restartTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func tick() {
        latestSnapshot = monitor.sample()
        updateStatusBarButton()
        floatingBar.update(snapshot: latestSnapshot, unit: speedUnit, labelStyle: unitLabelStyle)

        if let menu = statusItem.menu {
            updateMenuStats(menu)
        }
    }

    private func updateStatusBarButton() {
        guard let button = statusItem.button else { return }
        let down = SpeedFormatter.format(latestSnapshot.downloadBytesPerSec, unit: speedUnit, labelStyle: unitLabelStyle)
        let up = SpeedFormatter.format(latestSnapshot.uploadBytesPerSec, unit: speedUnit, labelStyle: unitLabelStyle)

        switch menuBarStyle {
        case .stacked:
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .right
            paragraph.lineBreakMode = .byClipping
            paragraph.lineSpacing = -1.5
            paragraph.maximumLineHeight = 9.5
            paragraph.minimumLineHeight = 9.5

            let font = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .paragraphStyle: paragraph,
                .foregroundColor: NSColor.labelColor,
                .baselineOffset: -1.0,
            ]
            let text = "↓\(down)\n↑\(up)"
            button.attributedTitle = NSAttributedString(string: text, attributes: attrs)
            statusItem.length = (unitLabelStyle == .full) ? 72 : 50

        case .singleLine:
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.labelColor,
            ]
            let text = "↓\(down) ↑\(up)"
            button.attributedTitle = NSAttributedString(string: text, attributes: attrs)
            statusItem.length = NSStatusItem.variableLength
        }
    }

    // MARK: - Menu Construction

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = makeInfoItem(tag: 100, title: "Download:  —")
        let upItem = makeInfoItem(tag: 101, title: "Upload:       —")
        let peakItem = makeInfoItem(tag: 102, title: "Peak:           —")
        let totalItem = makeInfoItem(tag: 103, title: "Session:      —")
        let ifaceItem = makeInfoItem(tag: 104, title: "Interface:    —")

        menu.addItem(header)
        menu.addItem(upItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(peakItem)
        menu.addItem(totalItem)
        menu.addItem(ifaceItem)
        menu.addItem(NSMenuItem.separator())

        let appUsageItem = NSMenuItem(
            title: "Open App Data Usage…",
            action: #selector(openAppUsageWindow),
            keyEquivalent: "u"
        )
        appUsageItem.target = self
        menu.addItem(appUsageItem)

        let trackToggleItem = NSMenuItem(
            title: "Track Per-App Data in Background",
            action: #selector(toggleTrackPerApp),
            keyEquivalent: ""
        )
        trackToggleItem.target = self
        trackToggleItem.state = trackPerAppData ? .on : .off
        menu.addItem(trackToggleItem)
        menu.addItem(NSMenuItem.separator())

        // Interface selector submenu
        let selectIfaceItem = NSMenuItem(title: "Interface", action: nil, keyEquivalent: "")
        let selectIfaceMenu = NSMenu()
        let autoOption = NSMenuItem(
            title: "Auto (Default Route: RNDIS / Wi-Fi / Ethernet)",
            action: #selector(selectInterface(_:)),
            keyEquivalent: ""
        )
        autoOption.target = self
        autoOption.representedObject = "auto"
        autoOption.state = selectedInterface == "auto" ? .on : .off
        selectIfaceMenu.addItem(autoOption)
        if !latestSnapshot.availableInterfaces.isEmpty {
            selectIfaceMenu.addItem(NSMenuItem.separator())
            for name in latestSnapshot.availableInterfaces {
                let item = NSMenuItem(title: name, action: #selector(selectInterface(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = name
                item.state = selectedInterface == name ? .on : .off
                selectIfaceMenu.addItem(item)
            }
        }
        selectIfaceItem.submenu = selectIfaceMenu
        menu.addItem(selectIfaceItem)
        menu.addItem(NSMenuItem.separator())

        let floatingToggle = NSMenuItem(
            title: "Show Floating Overlay",
            action: #selector(toggleFloatingBar),
            keyEquivalent: "f"
        )
        floatingToggle.target = self
        floatingToggle.state = showFloatingBar ? .on : .off
        menu.addItem(floatingToggle)

        let resetPosItem = NSMenuItem(
            title: "Reset Floating Bar to Top-Right",
            action: #selector(resetFloatingPosition),
            keyEquivalent: ""
        )
        resetPosItem.target = self
        menu.addItem(resetPosItem)

        menu.addItem(NSMenuItem.separator())

        // Units submenu
        let unitItem = NSMenuItem(title: "Units", action: nil, keyEquivalent: "")
        let unitMenu = NSMenu()
        let bytesOption = NSMenuItem(title: "Bytes/s (KB/s, MB/s)", action: #selector(selectBytesUnit), keyEquivalent: "")
        bytesOption.target = self
        bytesOption.state = speedUnit == .bytes ? .on : .off
        let bitsOption = NSMenuItem(title: "Bits/s (Kbps, Mbps)", action: #selector(selectBitsUnit), keyEquivalent: "")
        bitsOption.target = self
        bitsOption.state = speedUnit == .bits ? .on : .off
        unitMenu.addItem(bytesOption)
        unitMenu.addItem(bitsOption)
        unitMenu.addItem(NSMenuItem.separator())
        let fullLabelOption = NSMenuItem(title: "Full Labels (KB/s, Kbps)", action: #selector(selectFullLabels), keyEquivalent: "")
        fullLabelOption.target = self
        fullLabelOption.state = unitLabelStyle == .full ? .on : .off
        let shortLabelOption = NSMenuItem(title: "Short Labels (K, M, G)", action: #selector(selectCompactLabels), keyEquivalent: "")
        shortLabelOption.target = self
        shortLabelOption.state = unitLabelStyle == .compact ? .on : .off
        unitMenu.addItem(fullLabelOption)
        unitMenu.addItem(shortLabelOption)
        unitItem.submenu = unitMenu
        menu.addItem(unitItem)

        // Menu bar style submenu
        let styleItem = NSMenuItem(title: "Menu Bar Layout", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        let stackedOption = NSMenuItem(title: "Compact Stacked (2 lines)", action: #selector(selectStackedStyle), keyEquivalent: "")
        stackedOption.target = self
        stackedOption.state = menuBarStyle == .stacked ? .on : .off
        let singleOption = NSMenuItem(title: "Single Line", action: #selector(selectSingleLineStyle), keyEquivalent: "")
        singleOption.target = self
        singleOption.state = menuBarStyle == .singleLine ? .on : .off
        styleMenu.addItem(stackedOption)
        styleMenu.addItem(singleOption)
        styleItem.submenu = styleMenu
        menu.addItem(styleItem)

        // Refresh interval submenu
        let intervalItem = NSMenuItem(title: "Refresh Interval", action: nil, keyEquivalent: "")
        let intervalMenu = NSMenu()
        for interval in [0.5, 1.0, 2.0] {
            let title = interval == 0.5 ? "0.5 seconds" : (interval == 1.0 ? "1 second" : "2 seconds")
            let item = NSMenuItem(title: title, action: #selector(selectRefreshInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = interval
            item.state = abs(refreshInterval - interval) < 0.01 ? .on : .off
            intervalMenu.addItem(item)
        }
        intervalItem.submenu = intervalMenu
        menu.addItem(intervalItem)

        let resetTotalsItem = NSMenuItem(
            title: "Reset Session Totals",
            action: #selector(resetSessionTotals),
            keyEquivalent: ""
        )
        resetTotalsItem.target = self
        menu.addItem(resetTotalsItem)

        menu.addItem(NSMenuItem.separator())

        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)

        let tipItem = NSMenuItem(title: "Tip: Hold ⌘ and drag menu bar item near Wi-Fi", action: nil, keyEquivalent: "")
        tipItem.isEnabled = false
        menu.addItem(tipItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit NetSpeedBar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        updateMenuStats(menu)
        return menu
    }

    private func makeInfoItem(tag: Int, title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.tag = tag
        item.isEnabled = false
        return item
    }

    private func updateMenuStats(_ menu: NSMenu) {
        let s = latestSnapshot
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)

        func setItem(_ tag: Int, _ text: String) {
            guard let item = menu.item(withTag: tag) else { return }
            item.attributedTitle = NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                ]
            )
        }

        setItem(100, "↓ Download:  \(SpeedFormatter.detailed(s.downloadBytesPerSec, unit: speedUnit))")
        setItem(101, "↑ Upload:       \(SpeedFormatter.detailed(s.uploadBytesPerSec, unit: speedUnit))")
        setItem(102, "Peak:  ↓ \(SpeedFormatter.detailed(s.peakDownloadBytesPerSec, unit: speedUnit))  ↑ \(SpeedFormatter.detailed(s.peakUploadBytesPerSec, unit: speedUnit))")
        setItem(103, "Total: ↓ \(SpeedFormatter.totalBytes(s.totalDownloadedBytes))  ↑ \(SpeedFormatter.totalBytes(s.totalUploadedBytes))")
        setItem(104, "Active Interface: \(s.activeInterface)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateMenuStats(menu)
        if let item = menu.item(withTitle: "Show Floating Overlay") {
            item.state = showFloatingBar ? .on : .off
        }
        if let item = menu.item(withTitle: "Track Per-App Data in Background") {
            item.state = trackPerAppData ? .on : .off
        }
        if let item = menu.item(withTitle: "Launch at Login") {
            item.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        }
    }

    // MARK: - Actions

    @objc private func openAppUsageWindow() {
        if appUsageWindow == nil {
            let controller = AppUsageWindowController(isTrackingEnabled: trackPerAppData, isOverlayEnabled: showFloatingBar)
            controller.onToggleTracking = { [weak self] enabled in
                self?.trackPerAppData = enabled
                self?.rebuildMenu()
            }
            controller.onToggleOverlay = { [weak self] enabled in
                self?.showFloatingBar = enabled
                self?.rebuildMenu()
            }
            controller.onResetTotals = { [weak self] in
                self?.perAppTracker.reset()
            }
            controller.onWindowClosed = {
                NSApp.setActivationPolicy(.accessory)
            }
            appUsageWindow = controller
        }
        appUsageWindow?.update(
            entries: latestAppUsage,
            unit: speedUnit,
            interface: latestSnapshot.activeInterface,
            isTracking: trackPerAppData,
            isOverlay: showFloatingBar
        )
        appUsageWindow?.show()
    }

    @objc private func toggleTrackPerApp() {
        trackPerAppData.toggle()
        rebuildMenu()
    }

    @objc private func toggleFloatingBar() {
        showFloatingBar.toggle()
        appUsageWindow?.update(
            entries: latestAppUsage,
            unit: speedUnit,
            interface: latestSnapshot.activeInterface,
            isTracking: trackPerAppData,
            isOverlay: showFloatingBar
        )
        if let menu = statusItem.menu {
            menuNeedsUpdate(menu)
        }
    }

    @objc private func resetFloatingPosition() {
        floatingBar.resetPosition()
        showFloatingBar = true
    }

    @objc private func selectBytesUnit() {
        speedUnit = .bytes
        rebuildMenu()
        tick()
    }

    @objc private func selectBitsUnit() {
        speedUnit = .bits
        rebuildMenu()
        tick()
    }

    @objc private func selectFullLabels() {
        unitLabelStyle = .full
        rebuildMenu()
        tick()
    }

    @objc private func selectCompactLabels() {
        unitLabelStyle = .compact
        rebuildMenu()
        tick()
    }

    @objc private func selectStackedStyle() {
        menuBarStyle = .stacked
        rebuildMenu()
        updateStatusBarButton()
    }

    @objc private func selectSingleLineStyle() {
        menuBarStyle = .singleLine
        rebuildMenu()
        updateStatusBarButton()
    }

    @objc private func selectRefreshInterval(_ sender: NSMenuItem) {
        if let val = sender.representedObject as? Double {
            refreshInterval = val
            rebuildMenu()
        }
    }

    @objc private func selectInterface(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String {
            selectedInterface = name
            rebuildMenu()
            tick()
        }
    }

    @objc private func resetSessionTotals() {
        monitor.resetSession()
        tick()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Launch at Login"
            alert.informativeText = "Move NetSpeedBar.app into /Applications first, or enable it in System Settings → General → Login Items.\n\nDetails: \(error.localizedDescription)"
            alert.runModal()
        }
        rebuildMenu()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    private func rebuildMenu() {
        let menu = buildMenu()
        menu.delegate = self
        statusItem.menu = menu
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
