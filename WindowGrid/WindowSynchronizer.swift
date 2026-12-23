import AppKit
import ApplicationServices
import Observation
import OSLog

@MainActor
@Observable
final class WindowSynchronizer {
    private(set) var groups: [WindowSynchronizationGroup] = []
    private(set) var status = "Placez des fenêtres côte à côte pour créer un groupe."
    var isActive: Bool { groups.contains { $0.isActive } }
    var isAutomaticEnabled = true {
        didSet {
            if !isAutomaticEnabled { stop(reason: "Association automatique désactivée.") }
        }
    }
    private let engine = WindowEngine()
    private var placedWindows: [TrackedWindow] = []

    func preparePlacement(_ window: TrackedWindow) {
        let affected = groups.filter { group in
            group.members.contains { CFEqual($0.element, window.element) }
        }
        // Other members are still eligible if the moved window ends up next to them again.
        for group in affected { detachGroup(group) }
        placedWindows.removeAll { CFEqual($0.element, window.element) }
    }

    func registerPlacement(_ window: TrackedWindow) {
        guard isAutomaticEnabled else { return }
        checkEnvironment()
        // A window belongs to one group only. Other groups keep their observers and tasks.
        preparePlacement(window)
        placedWindows = placedWindows.filter {
            NSRunningApplication(processIdentifier: $0.pid)?.isTerminated == false &&
            (try? engine.validate($0.element)) != nil
        }
        defer {
            placedWindows.append(window)
        }
        do {
            try engine.validate(window.element)
            let frame = try engine.frame(window.element)
            let screens = NSScreen.screens
            guard let primary = screens.first else { throw WindowEngineError.noScreen }
            let bounds = screens.map { WindowGeometry.accessibilityRect($0.frame, primaryTop: primary.frame.maxY) }
            var seenGroups: Set<UUID> = []
            var candidates: [(group: WindowSynchronizationGroup?, members: [TrackedWindow], frames: [CGRect])] = []
            for candidate in placedWindows.reversed() {
                let group = groups.first { group in
                    group.members.contains { CFEqual($0.element, candidate.element) }
                }
                if let group, !seenGroups.insert(group.id).inserted { continue }
                let members = group?.members ?? [candidate]
                guard let frames = try? members.map({ try engine.frame($0.element) }) else { continue }
                candidates.append((group, members, frames))
            }
            let connected = WindowGroupGeometry.connectedCandidates(to: frame, candidates: candidates.map(\.frames),
                                                                   screens: bounds)
            guard !connected.isEmpty else {
                status = "Fenêtre placée ; en attente d’une voisine."
                return
            }
            let members = [window] + connected.flatMap { candidates[$0].members }
            let group = WindowSynchronizationGroup()
            try group.connect(members)
            for previous in connected.compactMap({ candidates[$0].group }) {
                previous.stop()
                groups.removeAll { $0.id == previous.id }
            }
            groups.append(group)
            status = "Groupe créé : \(members.count) fenêtres."
        } catch {
            status = "Association impossible : \(error.localizedDescription)"
        }
    }

    func forgetGroup(_ id: UUID) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        let members = group.members
        placedWindows.removeAll { candidate in
            members.contains { CFEqual($0.element, candidate.element) }
        }
        detachGroup(group)
    }

    private func detachGroup(_ group: WindowSynchronizationGroup) {
        group.stop()
        groups.removeAll { $0.id == group.id }
        status = "Groupe dissocié."
    }

    func checkEnvironment() {
        for group in groups { group.checkEnvironment() }
        let stopped = groups.filter { !$0.isActive }
        if let last = stopped.last { status = last.status }
        if !stopped.isEmpty {
            // Stopped windows must be explicitly placed again before automatic association.
            let activeMembers = groups.filter { $0.isActive }.flatMap(\.members)
            let stoppedIDs = stopped.map(\.id)
            groups.removeAll { stoppedIDs.contains($0.id) }
            placedWindows.removeAll { candidate in
                (try? engine.validate(candidate.element)) == nil ||
                (!activeMembers.contains { CFEqual($0.element, candidate.element) } &&
                 stopped.contains { $0.retiredMembers.contains { CFEqual($0.element, candidate.element) } })
            }
        }
    }

    func forgetPair() { stop(reason: "Tous les groupes ont été dissociés.") }

    func stop(reason: String = "Synchronisation arrêtée.") {
        for group in groups { group.stop(reason: reason) }
        groups.removeAll()
        placedWindows.removeAll()
        status = reason
    }
}


@MainActor
@Observable
final class WindowSynchronizationGroup: Identifiable {
    private static let junctionLogger = Logger(subsystem: "dev.terry.WindowGrid", category: "JunctionResize")
    let id = UUID()
    var title: String { windows.map(\.name).joined(separator: " ↔ ") }
    var members: [TrackedWindow] { windows }
    private(set) var isActive = false
    private(set) var status = "Placez deux fenêtres côte à côte pour les associer."
    private let engine = WindowEngine()
    private var windows: [TrackedWindow] = []
    private(set) var retiredMembers: [TrackedWindow] = []
    private var frames: [CGRect] = []
    private var observers: [AXObserver] = []
    private var screenFrames: [CGRect] = []
    private var updateTask: Task<Void, Never>?
    private var pendingIndices: Set<Int> = []
    private let resizeOverlay = GroupResizeOverlay()
    private let junctionHandle = WindowJunctionHandle()
    private(set) var isDraggingJunction = false
    private var isApplyingResize = false
    private var junctionAttempt: UUID?
    private var junctionDragStartedAt: ContinuousClock.Instant?
    private var junctionWidthLimits: [Int: (width: CGFloat, measuredAt: ContinuousClock.Instant)] = [:]

    var junctionPair: (frames: [CGRect], members: [TrackedWindow])? {
        guard isActive, windows.count == 2, !isApplyingResize else { return nil }
        return (frames, windows)
    }

    isolated deinit {
        updateTask?.cancel()
        for observer in observers {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }


    func connect(_ members: [TrackedWindow]) throws {
        let ordered = try members.map { ($0, try engine.frame($0.element)) }
            .sorted { $0.1.minX < $1.1.minX }
        guard WindowGroupGeometry.isChain(ordered.map { $0.1 }) else {
            throw WindowEngineError.invalidValue("groupe de fenêtres voisines")
        }
        let screens = NSScreen.screens
        guard let primary = screens.first else { throw WindowEngineError.noScreen }
        let bounds = screens.map { WindowGeometry.accessibilityRect($0.frame, primaryTop: primary.frame.maxY) }
        guard let screen = WindowGeometry.screenIndex(for: ordered[0].1, screens: bounds),
              ordered.allSatisfy({ WindowGeometry.screenIndex(for: $0.1, screens: bounds) == screen }) else {
            throw WindowEngineError.noScreen
        }
        stop()
        windows = ordered.map { $0.0 }
        frames = ordered.map { $0.1 }
        screenFrames = screens.flatMap { [$0.frame, $0.visibleFrame] }
        do {
            for window in windows {
                try engine.validate(window.element)
                try observe(window)
            }
            isActive = true
            status = "Synchronisation active"
            if windows.count == 2 {
                Self.junctionLogger.notice("group=\(self.id.uuidString, privacy: .public) event=pair-active")
                junctionHandle.start(for: self)
            }
        } catch {
            stop(reason: error.localizedDescription)
            throw error
        }
    }

    func checkEnvironment() {
        guard isActive else { return }
        if !engine.isTrusted {
            stop(reason: "Permission Accessibilité révoquée.")
        } else if NSScreen.screens.flatMap({ [$0.frame, $0.visibleFrame] }) != screenFrames {
            stop(reason: "Configuration des écrans modifiée. Réassociez les fenêtres.")
        } else if windows.contains(where: {
            NSRunningApplication(processIdentifier: $0.pid)?.isTerminated != false
        }) {
            stop(reason: "Une application a été quittée. Synchronisation arrêtée.")
        }
    }

    func stop(reason: String = "Synchronisation arrêtée") {
        finishJunction("group-stopped")
        if isActive, windows.count == 2 {
            Self.junctionLogger.notice("group=\(self.id.uuidString, privacy: .public) event=pair-stopped")
        }
        isDraggingJunction = false
        isApplyingResize = false
        junctionDragStartedAt = nil
        junctionWidthLimits.removeAll()
        junctionHandle.stop()
        resizeOverlay.hide()
        updateTask?.cancel()
        updateTask = nil
        pendingIndices.removeAll()
        for observer in observers {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
        retiredMembers = windows
        windows.removeAll()
        frames.removeAll()
        screenFrames.removeAll()
        isActive = false
        status = reason
    }

    func beginJunctionDrag() -> Bool {
        let attempt = UUID()
        checkEnvironment()
        guard junctionPair != nil, !isDraggingJunction else {
            recordJunction("click-unavailable", attempt: attempt)
            return false
        }
        guard (try? windows.map({ try engine.frame($0.element) })) == frames else {
            recordJunction("click-frames-changed-or-unreadable", attempt: attempt)
            pendingIndices.formUnion(frames.indices)
            scheduleUpdates()
            return false
        }
        // A scheduled AX reconciliation can be an echo. The live frames still agree
        // with the group, so the pointer can take over until the next mouse-up.
        updateTask?.cancel()
        updateTask = nil
        pendingIndices.removeAll()
        isDraggingJunction = true
        junctionDragStartedAt = .now
        junctionAttempt = attempt
        recordJunction("started")
        return true
    }

    func rejectJunctionClick() {
        recordJunction(isApplyingResize ? "click-busy" : "click-visibility-changed", attempt: UUID())
    }

    func previewJunctionDrag(offset: CGFloat) {
        guard isDraggingJunction, let targets = junctionTargets(offset: offset) else { return }
        resizeOverlay.show(frames: targets, sharedEdges: [targets[0].maxX])
    }

    func endJunctionDrag(offset: CGFloat, interrupted: Bool = false) {
        guard isDraggingJunction else { return }
        defer { junctionDragStartedAt = nil }
        isDraggingJunction = false
        resizeOverlay.hide()
        checkEnvironment()
        guard isActive else { return }
        if interrupted {
            finishJunction("cancelled-mouse-up-missing")
            scheduleUpdates()
        } else if let targets = junctionTargets(offset: offset), targets != frames {
            recordJunction("released")
            scheduleUpdates(junctionTargets: targets)
        } else {
            finishJunction("no-size-change")
            scheduleUpdates()
        }
    }

    private func junctionTargets(offset: CGFloat) -> [CGRect]? {
        guard let startedAt = junctionDragStartedAt, frames.count == 2 else { return nil }
        // Keep a measured limit for quick successive drags. Apps can change their
        // minimum width when their content changes, so measure again after a pause.
        let limits = frames.indices.map { index -> CGFloat in
            guard let limit = junctionWidthLimits[index], limit.width <= frames[index].width,
                  limit.measuredAt.duration(to: startedAt) <= .seconds(3) else { return 1 }
            return limit.width
        }
        return WindowPairGeometry.resizedTogether(frames, offset: offset,
                                                 minimumLeftWidth: limits[0], minimumRightWidth: limits[1])
    }

    private func recordJunction(_ event: String, attempt: UUID? = nil) {
        guard let attempt = attempt ?? junctionAttempt else { return }
        Self.junctionLogger.notice("group=\(self.id.uuidString, privacy: .public) gesture=\(attempt.uuidString, privacy: .public) event=\(event, privacy: .public)")
    }

    private func finishJunction(_ event: String) {
        recordJunction(event)
        junctionAttempt = nil
    }

    private func observe(_ window: TrackedWindow) throws {
        var observer: AXObserver?
        let result = AXObserverCreate(window.pid, { _, element, notification, context in
            guard let context else { return }
            // This observer's source is attached only to the main run loop.
            MainActor.assumeIsolated {
                let owner = Unmanaged<WindowSynchronizationGroup>.fromOpaque(context).takeUnretainedValue()
                if notification as String == kAXWindowMiniaturizedNotification {
                    owner.stop(reason: "Une fenêtre a été réduite. Synchronisation arrêtée.")
                } else if notification as String == kAXUIElementDestroyedNotification {
                    owner.stop(reason: "Une fenêtre a été fermée. Synchronisation arrêtée.")
                } else {
                    owner.enqueue(element)
                }
            }
        }, &observer)
        guard result == .success, let observer else {
            throw WindowEngineError.ax("Création du suivi", result)
        }
        // Retain before registering: partial registration is also cleaned up on error.
        observers.append(observer)
        for notification in [kAXResizedNotification, kAXMovedNotification] {
            let code = AXObserverAddNotification(observer, window.element, notification as CFString,
                                                 Unmanaged.passUnretained(self).toOpaque())
            guard code == .success else { throw WindowEngineError.ax("Suivi des fenêtres", code) }
        }
        _ = AXObserverAddNotification(observer, window.element, kAXUIElementDestroyedNotification as CFString,
                                      Unmanaged.passUnretained(self).toOpaque())
        _ = AXObserverAddNotification(observer, window.element, kAXWindowMiniaturizedNotification as CFString,
                                      Unmanaged.passUnretained(self).toOpaque())
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func enqueue(_ element: AXUIElement) {
        guard isActive,
              let index = windows.firstIndex(where: { CFEqual($0.element, element) }) else { return }
        pendingIndices.insert(index)
        scheduleUpdates()
    }

    private func scheduleUpdates(junctionTargets: [CGRect]? = nil) {
        guard updateTask == nil, !isDraggingJunction,
              junctionTargets != nil || !pendingIndices.isEmpty else { return }
        if junctionTargets != nil { isApplyingResize = true }
        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.processUpdates(junctionTargets: junctionTargets)
            } catch {
                if !Task.isCancelled {
                    self.finishJunction("failed-reading-frames")
                    self.stop(reason: "Groupe dissocié : \(error.localizedDescription)")
                }
            }
        }
    }

    private func processUpdates(junctionTargets: [CGRect]?) async throws {
        defer { if !Task.isCancelled { updateTask = nil } }
        try Task.checkCancellation()
        if let junctionTargets {
            let actual = try windows.map { try engine.frame($0.element) }
            if actual == frames {
                try await applyResize(targets: junctionTargets, current: actual)
            } else {
                finishJunction("cancelled-frames-changed")
                isApplyingResize = false
                pendingIndices.formUnion(frames.indices)
            }
        }
        while !pendingIndices.isEmpty {
            try await Task.sleep(for: .milliseconds(8))
            try Task.checkCancellation()
            var previewIndices: Set<Int> = []
            while NSEvent.pressedMouseButtons & 1 != 0 {
                if !pendingIndices.isEmpty {
                    previewIndices.formUnion(pendingIndices)
                    pendingIndices.removeAll()
                    previewResize(indices: previewIndices)
                }
                try await Task.sleep(for: .milliseconds(16))
                try Task.checkCancellation()
            }

            // Written frames are committed only after readback. A later notification can
            // therefore be either an echo or a new gesture, regardless of which arrived first.
            pendingIndices.removeAll()
            let actual = try windows.map { try engine.frame($0.element) }
            let changes = frames.indices.filter { actual[$0] != frames[$0] }
            guard let index = changes.first else {
                resizeOverlay.hide()
                continue
            }
            guard changes.count == 1 else {
                stop(reason: "Plusieurs fenêtres ont changé simultanément. Réassociez le groupe.")
                return
            }
            guard let targets = WindowGroupGeometry.resizedFrames(source: actual[index], index: index, previous: frames) else {
                stop(reason: "Déplacement ou modification d’un bord extérieur : groupe dissocié.")
                return
            }
            isApplyingResize = true
            try await applyResize(targets: targets, current: actual, source: index)
        }
    }

    private func previewResize(indices: Set<Int>) {
        var changes: [(index: Int, frame: CGRect)] = []
        for index in indices {
            guard let actual = try? engine.frame(windows[index].element) else {
                resizeOverlay.hide()
                return
            }
            if actual != frames[index] { changes.append((index, actual)) }
        }
        guard changes.count == 1, let change = changes.first,
              let targets = WindowGroupGeometry.resizedFrames(source: change.frame, index: change.index, previous: frames),
              let neighbor = changedNeighbor(in: targets, source: change.index) else {
            resizeOverlay.hide()
            return
        }
        let left = min(change.index, neighbor)
        let right = max(change.index, neighbor)
        resizeOverlay.show(frames: [targets[left], targets[right]], sharedEdges: [targets[left].maxX])
    }

    private func changedNeighbor(in targets: [CGRect], source: Int) -> Int? {
        targets.indices.first { $0 != source && targets[$0] != frames[$0] }
    }

    private func applyResize(targets: [CGRect], current: [CGRect], source: Int? = nil) async throws {
        defer {
            resizeOverlay.hide()
            if !Task.isCancelled {
                isApplyingResize = false
                if source == nil { junctionHandle.refreshAfterResize() }
            }
        }
        try Task.checkCancellation()
        let changes = targets.indices.filter { targets[$0] != current[$0] }.sorted {
            targets[$0].width - current[$0].width < targets[$1].width - current[$1].width
        }
        var attempted: [Int] = []
        do {
            let accepted: [CGRect]
            var limited = false
            if source == nil {
                (accepted, limited) = try await applyJunctionResize(targets: targets, current: current,
                                                                   changes: changes, attempted: &attempted)
            } else {
                var resized = targets
                for index in changes {
                    // Track the write even if AX reports an error after changing an attribute.
                    attempted.append(index)
                    try engine.setFrame(targets[index], of: windows[index].element)
                }
                for index in changes {
                    resized[index] = try await verifiedFrame(targets[index], of: windows[index].element)
                    try Task.checkCancellation()
                }
                accepted = resized
            }
            guard WindowGroupGeometry.isChain(accepted) else { throw WindowEngineError.constrained }
            frames = accepted
            for index in accepted.indices where accepted[index].width < (junctionWidthLimits[index]?.width ?? 0) {
                junctionWidthLimits.removeValue(forKey: index)
            }
            if source == nil {
                status = limited ? "Limite de largeur atteinte." : "Synchronisation active"
                finishJunction(limited ? "applied-width-limit" : "applied")
            }
            // Check for a drag that continued while the other application was responding.
            if let source, !changes.isEmpty { pendingIndices.insert(source) }
        } catch {
            try Task.checkCancellation()
            if let error = error as? WindowEngineError, case .ax(_, let code) = error {
                recordJunction("write-or-readback-ax-error-\(code.rawValue)")
            } else {
                recordJunction("write-or-readback-failed")
            }
            var affected = Array(attempted.reversed())
            if let source { affected.append(source) }
            for index in affected {
                let window = windows[index].element
                let actual = try? engine.frame(window)
                if index == source, (NSEvent.pressedMouseButtons & 1 != 0 || actual != current[index]) {
                    continue
                }
                if actual != frames[index] { try? engine.setFrame(frames[index], of: window) }
            }
            var restored = frames
            var complete = true
            for index in affected {
                let actual = try? await verifiedFrame(frames[index], of: windows[index].element)
                try Task.checkCancellation()
                if let actual { restored[index] = actual } else { complete = false }
            }
            if source == nil, complete, WindowGroupGeometry.isChain(restored) {
                frames = restored
                status = "Taille refusée. Jonction précédente rétablie."
                finishJunction("restored")
            } else {
                finishJunction(complete ? "restored-group-stopped" : "restore-incomplete")
                stop(reason: complete
                     ? "Redimensionnement refusé. Jonction précédente rétablie, groupe dissocié."
                     : "Redimensionnement refusé. Restauration incomplète, groupe dissocié.")
            }
        }
    }

    private func applyJunctionResize(targets: [CGRect], current: [CGRect], changes: [Int],
                                     attempted: inout [Int]) async throws -> ([CGRect], limited: Bool) {
        guard let first = changes.first else { return (current, false) }
        var accepted = current
        var resolved = targets
        var measuredLimit: CGFloat?
        var limited = false
        // Confirm the shrinking window before growing the other into that space.
        for index in [first, 1 - first] {
            try Task.checkCancellation()
            if index != first {
                let actual = try engine.frame(windows[index].element)
                guard WindowGroupGeometry.matchesReadback(actual, target: current[index]) else {
                    recordJunction("second-frame-changed-before-write")
                    throw WindowEngineError.constrained
                }
                accepted[index] = actual
            }
            guard resolved[index] != current[index] else { continue }
            var reply = try await writeJunctionFrame(resolved[index], from: accepted[index], at: index,
                                                     stage: "requested", attempted: &attempted)
            if !reply.matches {
                if index == first, reply.settled,
                   let corrected = WindowPairGeometry.resizedAtWidthLimit(
                       current, requested: resolved[index], observed: reply.frame, shrinking: index) {
                    limited = true
                    if !WindowGroupGeometry.matchesReadback(reply.frame, target: current[index]) {
                        measuredLimit = reply.frame.width
                    }
                    resolved = corrected
                    if !WindowGroupGeometry.matchesReadback(reply.frame, target: resolved[index]) {
                        reply = try await writeJunctionFrame(resolved[index], from: reply.frame, at: index,
                                                            stage: "width-limit", attempted: &attempted)
                    }
                } else if reply.settled, canRetryJunctionPosition(reply.frame, target: resolved[index], from: current[index]) {
                    reply = try await writeJunctionFrame(resolved[index], from: nil, at: index,
                                                        stage: "position-retry", attempted: &attempted)
                }
                guard WindowGroupGeometry.matchesReadback(reply.frame, target: resolved[index]) else {
                    throw WindowEngineError.constrained
                }
            }
            accepted[index] = reply.frame
        }
        try Task.checkCancellation()
        if attempted.count == 2 {
            // The first window could settle again while the second one was responding.
            let actual = try engine.frame(windows[first].element)
            guard WindowGroupGeometry.matchesReadback(actual, target: resolved[first]) else {
                recordJunction("first-frame-changed-after-second-write")
                throw WindowEngineError.constrained
            }
            accepted[first] = actual
        }
        guard WindowGroupGeometry.isChain(accepted) else { throw WindowEngineError.constrained }
        if let measuredLimit {
            junctionWidthLimits[first] = (min(measuredLimit, accepted[first].width), .now)
        }
        return (accepted, limited)
    }

    private func canRetryJunctionPosition(_ actual: CGRect, target: CGRect, from current: CGRect) -> Bool {
        let tolerance = WindowGroupGeometry.readbackTolerance
        let isExpectedSize = abs(actual.width - target.width) <= tolerance &&
            abs(actual.height - target.height) <= tolerance
        return isExpectedSize && abs(actual.minY - target.minY) <= tolerance &&
            (abs(actual.minX - current.minX) <= tolerance || abs(actual.maxX - current.maxX) <= tolerance)
    }

    private func writeJunctionFrame(_ target: CGRect, from current: CGRect?, at index: Int, stage: String,
                                    attempted: inout [Int]) async throws -> (frame: CGRect, matches: Bool, settled: Bool) {
        try Task.checkCancellation()
        if !attempted.contains(index) { attempted.append(index) }
        let window = windows[index].element
        let startedAt = ContinuousClock.now
        do {
            try engine.setFrame(target, of: window, from: current)
        } catch {
            recordJunction("frame-write-failed-window-\(index)")
            throw error
        }
        let writtenAt = ContinuousClock.now
        let deadline = writtenAt.advanced(by: .milliseconds(200))
        var previous: CGRect?
        var stableSince = writtenAt
        while true {
            try Task.checkCancellation()
            let actual = try engine.frame(window)
            let now = ContinuousClock.now
            if previous != actual { stableSince = now }
            let matches = WindowGroupGeometry.matchesReadback(actual, target: target)
            if matches || now >= deadline {
                let settled = stableSince.duration(to: now) >= .milliseconds(40)
                if let gesture = junctionAttempt {
                    let requestedSize = "\(target.width)x\(target.height)"
                    let actualSize = "\(actual.width)x\(actual.height)"
                    let strategy = current == nil ? "full" : "changed-attributes"
                    let writeTime = String(describing: startedAt.duration(to: writtenAt))
                    let readTime = String(describing: writtenAt.duration(to: now))
                    Self.junctionLogger.notice("gesture=\(gesture.uuidString, privacy: .public) event=frame-readback window=\(index) stage=\(stage, privacy: .public) strategy=\(strategy, privacy: .public) requested=\(requestedSize, privacy: .public) actual=\(actualSize, privacy: .public) dx=\(actual.minX - target.minX) dy=\(actual.minY - target.minY) write=\(writeTime, privacy: .public) readback=\(readTime, privacy: .public) matched=\(matches) settled=\(settled)")
                }
                return (actual, matches, settled)
            }
            previous = actual
            try await Task.sleep(until: min(now.advanced(by: .milliseconds(20)), deadline), clock: .continuous)
        }
    }

    private func verifiedFrame(_ target: CGRect, of window: AXUIElement) async throws -> CGRect {
        for attempt in 0...4 {
            try Task.checkCancellation()
            let actual = try engine.frame(window)
            if WindowGroupGeometry.matchesReadback(actual, target: target) { return actual }
            if attempt < 4 { try await Task.sleep(for: .milliseconds(20)) }
        }
        throw WindowEngineError.constrained
    }
}
