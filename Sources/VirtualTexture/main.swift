import AppKit
import HapticBridge
import OpenMultitouchSupport

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ImageCanvasDelegate {
    private var window: NSWindow?
    private var canvas: ImageCanvas?
    private var topInfoLabel: NSTextField?
    private var bottomHintLabel: NSTextField?
    private var settingsOverlay: NSView?
    private var settingsLabel: NSTextField?

    private var hapticReady = false
    private var pulseID: Int32 = 6
    private let pulseIDs: [Int32] = [1, 2, 3, 4, 5, 6]

    private var pulseCount = 0
    private var edgePulseCount = 0
    private var suppressedCount = 0
    private var lastEdgeState: [Int32: Bool] = [:]
    private var lastNormPos: [Int32: NSPoint] = [:]
    private var activeFingerID: Int32?

    private var directionFilterEnabled = true
    /// Cosine of (motion vs gradient) must be ≥ this for a crossing to count.
    /// 1.0 = motion exactly perpendicular to edge. 0.0 = motion exactly along edge.
    private var directionCosThreshold: Double = 0.30

    /// When on, edge crossings pick between pulse 2/4/6 by gradient magnitude
    /// so deeper edges feel stronger. When off, the fixed `pulseID` is used.
    private var variableStrengthEnabled = true

    private var imageURLs: [URL] = []
    private var imageIndex: Int = 0
    private var imageThresholds: [URL: Int] = [:]

    /// User's overlay preference (set via `e`). Settings panel forces overlay on
    /// while open; this is what we restore to when it closes.
    private var userOverlayPreference: Bool = false

    private var listenTask: Task<Void, Never>?
    private var keyMonitor: Any?

    private var framesInWindow = 0
    private var frameWindowStart: CFTimeInterval = 0
    private var measuredFPS: Double = 0

    func applicationDidFinishLaunching(_ note: Notification) {
        hapticReady = haptic_bridge_init()

        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Virtual Texture"

        let content = NSView(frame: window.contentLayoutRect)
        content.autoresizingMask = [.width, .height]
        window.contentView = content

        // Canvas fills the whole window.
        let canvas = ImageCanvas(frame: content.bounds)
        canvas.autoresizingMask = [.width, .height]
        canvas.canvasDelegate = self
        content.addSubview(canvas)
        self.canvas = canvas

        // Tiny persistent label: top-left, image name + counter.
        let topInfo = NSTextField(labelWithString: "")
        topInfo.frame = NSRect(x: 16, y: content.bounds.height - 32, width: 600, height: 20)
        topInfo.autoresizingMask = [.maxXMargin, .minYMargin]
        topInfo.font = .systemFont(ofSize: 12, weight: .medium)
        topInfo.textColor = NSColor.white.withAlphaComponent(0.85)
        topInfo.shadow = makeTextShadow()
        content.addSubview(topInfo)
        self.topInfoLabel = topInfo

        // Tiny persistent hint: bottom-center.
        let hint = NSTextField(labelWithString: "n/p switch image    •    ? settings")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = NSColor.white.withAlphaComponent(0.55)
        hint.shadow = makeTextShadow()
        hint.alignment = .center
        hint.sizeToFit()
        hint.frame = NSRect(x: (content.bounds.width - hint.frame.width) / 2,
                            y: 12,
                            width: hint.frame.width, height: hint.frame.height)
        hint.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        content.addSubview(hint)
        self.bottomHintLabel = hint

        // Settings overlay: hidden by default.
        let overlay = makeSettingsOverlay(in: content.bounds)
        overlay.isHidden = true
        content.addSubview(overlay)
        self.settingsOverlay = overlay

        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window

        let manager = OMSManager.shared
        _ = manager.startListening()

        imageURLs = discoverImages()
        if !imageURLs.isEmpty {
            loadImageAt(index: 0)
        }

        listenTask = Task { [weak self] in
            for await touches in manager.touchDataStream {
                await MainActor.run { self?.onTouches(touches) }
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            return MainActor.assumeIsolated { self.handleKey(event) }
        }

        refreshStatus()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeTextShadow() -> NSShadow {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.6)
        s.shadowOffset = NSSize(width: 0, height: -1)
        s.shadowBlurRadius = 2
        return s
    }

    private func makeSettingsOverlay(in bounds: NSRect) -> NSView {
        let panelW: CGFloat = 460, panelH: CGFloat = 340
        let panel = NSView(frame: NSRect(x: (bounds.width - panelW) / 2,
                                         y: (bounds.height - panelH) / 2,
                                         width: panelW, height: panelH))
        panel.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        panel.wantsLayer = true
        panel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        panel.layer?.cornerRadius = 12
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        let label = NSTextField(labelWithString: "")
        label.frame = NSRect(x: 18, y: 18, width: panelW - 36, height: panelH - 36)
        label.autoresizingMask = [.width, .height]
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.textColor = NSColor.white
        label.maximumNumberOfLines = 0
        label.usesSingleLineMode = false
        label.alignment = .left
        panel.addSubview(label)
        self.settingsLabel = label
        return panel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        listenTask?.cancel()
        OMSManager.shared.stopListening()
        haptic_bridge_shutdown()
    }

    // MARK: - Image canvas delegate

    func canvasLoadedImage(name: String, width: Int, height: Int) {
        lastEdgeState.removeAll()
        refreshStatus()
    }

    // MARK: - Touch loop

    private func onTouches(_ touches: [OMSTouchData]) {
        framesInWindow += 1
        let now = CACurrentMediaTime()
        if frameWindowStart == 0 { frameWindowStart = now }
        if now - frameWindowStart >= 1.0 {
            measuredFPS = Double(framesInWindow) / (now - frameWindowStart)
            framesInWindow = 0
            frameWindowStart = now
        }

        // Pick a single "active" finger: stick with whichever was active; if it lifted, take the first available.
        if let active = activeFingerID, !touches.contains(where: { $0.id == active }) {
            activeFingerID = nil
            lastEdgeState.removeValue(forKey: active)
            lastNormPos.removeValue(forKey: active)
        }
        if activeFingerID == nil, let first = touches.first {
            activeFingerID = first.id
        }

        // Update pointer + fire on edge crossings, only for the active finger.
        if let activeID = activeFingerID,
           let t = touches.first(where: { $0.id == activeID }) {
            let norm = NSPoint(x: CGFloat(t.position.x), y: CGFloat(t.position.y))
            canvas?.pointerNorm = norm
            canvas?.needsDisplay = true

            let isOnEdge = canvas?.sampleEdge(at: norm) ?? false
            let wasOnEdge = lastEdgeState[activeID] ?? false
            if isOnEdge && !wasOnEdge {
                if shouldFireOnCrossing(activeID: activeID, currentNorm: norm) {
                    if hapticReady {
                        let mag = canvas?.sampleMagnitude(at: norm) ?? 0
                        let id = selectPulseID(forMagnitude: mag)
                        haptic_bridge_actuate(id)
                        pulseCount += 1
                        edgePulseCount += 1
                    }
                } else {
                    suppressedCount += 1
                }
            }
            lastEdgeState[activeID] = isOnEdge
            lastNormPos[activeID] = norm
        } else {
            canvas?.pointerNorm = NSPoint(x: -1, y: -1)
            canvas?.needsDisplay = true
        }

        refreshStatus()
    }

    /// Picks pulse 2 / 4 / 6 based on Sobel gradient magnitude at the crossing pixel,
    /// so deeper edges feel stronger. Falls back to the fixed `pulseID` when the mode is off.
    private func selectPulseID(forMagnitude mag: Int) -> Int32 {
        guard variableStrengthEnabled else { return pulseID }
        let thr = canvas?.edgeThreshold ?? 200
        if mag >= thr * 5 / 2 { return 6 }   // ≥ 2.5× threshold → "deep" edge
        if mag >= thr * 3 / 2 { return 4 }   // ≥ 1.5× threshold → "medium"
        return 2                              // just over threshold → "shallow"
    }

    /// Compares the finger's current motion direction against the edge's gradient direction.
    /// Returns true if the motion is "across" the edge (gradient-aligned), false if "along."
    private func shouldFireOnCrossing(activeID: Int32, currentNorm norm: NSPoint) -> Bool {
        guard directionFilterEnabled else { return true }
        guard let prev = lastNormPos[activeID] else { return false }   // first frame: no motion yet
        let mdx = Double(norm.x - prev.x)
        let mdy = -Double(norm.y - prev.y)            // touch y increases up; image y increases down
        let mlen = (mdx * mdx + mdy * mdy).squareRoot()
        if mlen < 0.0005 { return false }              // basically stationary → don't fire
        guard let g = canvas?.sampleGradient(at: norm) else { return true }
        let gx = Double(g.gx), gy = Double(g.gy)
        let glen = (gx * gx + gy * gy).squareRoot()
        if glen < 1.0 { return true }                  // weak gradient: not enough info, just fire
        let cosAngle = abs(mdx * gx + mdy * gy) / (mlen * glen)
        return cosAngle >= directionCosThreshold
    }

    // MARK: - Keyboard

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let chars = event.charactersIgnoringModifiers ?? ""
        switch chars {
        case "1": setPulseID(1); return nil
        case "2": setPulseID(2); return nil
        case "3": setPulseID(3); return nil
        case "4": setPulseID(4); return nil
        case "5": setPulseID(5); return nil
        case "6": setPulseID(6); return nil
        case "e": toggleEdgeOverlay(); return nil
        case "d": toggleDirectionFilter(); return nil
        case "v": toggleVariableStrength(); return nil
        case "[": adjustDirectionThreshold(by: -0.05); return nil
        case "]": adjustDirectionThreshold(by:  0.05); return nil
        case "n": cycleImage(by:  1); return nil
        case "p": cycleImage(by: -1); return nil
        case "o": openImagePicker(); return nil
        case "?": toggleSettingsOverlay(); return nil
        case " ":
            if hapticReady { haptic_bridge_actuate(pulseID); pulseCount += 1 }
            return nil
        default: break
        }
        switch event.keyCode {
        case 126: adjustEdgeThreshold(by:  20); return nil   // up: stricter (fewer edges)
        case 125: adjustEdgeThreshold(by: -20); return nil   // down: looser (more edges)
        default: return event
        }
    }

    private func setPulseID(_ id: Int32) {
        pulseID = id
        refreshStatus()
    }

    private func toggleEdgeOverlay() {
        guard let canvas = canvas else { return }
        canvas.showEdgeOverlay.toggle()
        userOverlayPreference = canvas.showEdgeOverlay
        canvas.needsDisplay = true
        refreshStatus()
    }

    private func toggleSettingsOverlay() {
        guard let overlay = settingsOverlay, let canvas = canvas else { return }
        overlay.isHidden.toggle()
        if !overlay.isHidden {
            // Opening settings → force red edges on so threshold tuning is visible.
            canvas.showEdgeOverlay = true
            refreshStatus()
        } else {
            // Closing settings → restore whatever the user had set via `e`.
            canvas.showEdgeOverlay = userOverlayPreference
        }
        canvas.needsDisplay = true
    }

    private func adjustEdgeThreshold(by delta: Int) {
        guard let canvas = canvas else { return }
        let new = max(20, min(2000, canvas.edgeThreshold + delta))
        canvas.edgeThreshold = new
        if !imageURLs.isEmpty {
            imageThresholds[imageURLs[imageIndex]] = new
        }
        refreshStatus()
    }

    private func toggleDirectionFilter() {
        directionFilterEnabled.toggle()
        refreshStatus()
    }

    private func toggleVariableStrength() {
        variableStrengthEnabled.toggle()
        refreshStatus()
    }

    private func adjustDirectionThreshold(by delta: Double) {
        directionCosThreshold = max(0.0, min(0.95, directionCosThreshold + delta))
        refreshStatus()
    }

    // MARK: - Image discovery

    private func discoverImages() -> [URL] {
        let fm = FileManager.default
        var seen = Set<String>()
        var candidates: [URL] = []

        // 1. Inside the .app bundle (works when launched via `open VirtualTexture.app`)
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Images"))

        // 2. Sibling Images/ next to the .app (project root when running locally)
        let exeURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let nextToApp = exeURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Images")
        candidates.append(nextToApp)

        // 3. CWD/Images (works for `swift run` from project root)
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Images"))

        let exts: Set<String> = ["jpg", "jpeg", "png", "tiff", "heic", "bmp"]
        var results: [URL] = []
        for dir in candidates {
            guard fm.fileExists(atPath: dir.path) else { continue }
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for url in items where exts.contains(url.pathExtension.lowercased()) {
                // Dedupe by filename: the same file shows up both inside the .app
                // bundle and in the source Images/ folder next to it. First match wins.
                let key = url.lastPathComponent
                if seen.insert(key).inserted { results.append(url) }
            }
        }
        return results.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func loadImageAt(index: Int) {
        guard !imageURLs.isEmpty else { return }
        imageIndex = ((index % imageURLs.count) + imageURLs.count) % imageURLs.count
        let url = imageURLs[imageIndex]
        if let saved = imageThresholds[url] {
            canvas?.edgeThreshold = saved
        }
        canvas?.loadImage(from: url)
    }

    private func cycleImage(by delta: Int) {
        guard !imageURLs.isEmpty else { return }
        loadImageAt(index: imageIndex + delta)
    }

    private func openImagePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            canvas?.loadImage(from: url)
        }
    }

    // MARK: - UI

    private func refreshStatus() {
        // Tiny top-left label: image + counter.
        let img = canvas?.imageName ?? "(no image — drag one into the window)"
        let counter = imageURLs.isEmpty ? "" : "  [\(imageIndex + 1) / \(imageURLs.count)]"
        topInfoLabel?.stringValue = "\(img)\(counter)"

        // Detailed settings overlay.
        guard let overlay = settingsOverlay, !overlay.isHidden else { return }

        let thr = canvas?.edgeThreshold ?? 0
        let overlayOn = (canvas?.showEdgeOverlay ?? false) ? "on" : "off"
        let dirStr = directionFilterEnabled
            ? String(format: "on (cos ≥ %.2f)", directionCosThreshold)
            : "off"

        var s = ""
        s += "Settings\n"
        s += "────────────────────────────────────────────\n"
        s += "Image            \(img)\(counter)\n"
        s += "Edge threshold   \(thr)\n"
        s += "Edge overlay     \(overlayOn)\n"
        s += "Direction filter \(dirStr)\n"
        let strengthStr = variableStrengthEnabled
            ? "on (deep→6, medium→4, shallow→2)"
            : "off (fixed pulse \(pulseID))"
        s += "Per-edge strength \(strengthStr)\n"
        s += String(format: "Pulse type       %d        Touch updates: %.0f/s\n", pulseID, measuredFPS)
        s += String(format: "Edge pulses      %d   (filtered: %d)\n", edgePulseCount, suppressedCount)
        s += "\n"
        s += "Keys\n"
        s += "────────────────────────────────────────────\n"
        s += "  n / p     next / previous image\n"
        s += "  o         open image from file…\n"
        s += "  ↑ / ↓     edge threshold (down = more edges)\n"
        s += "  e         toggle red edge overlay\n"
        s += "  d         toggle direction filter\n"
        s += "  v         toggle per-edge strength (deep edges feel stronger)\n"
        s += "  [ / ]     direction threshold less / more strict\n"
        s += "  1..6      which pulse to fire on edges\n"
        s += "  space     test-fire current pulse\n"
        s += "  ?         hide this panel\n"
        settingsLabel?.stringValue = s
    }
}

@MainActor
enum Main {
    static let delegate = AppDelegate()
    static func run() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

MainActor.assumeIsolated { Main.run() }
