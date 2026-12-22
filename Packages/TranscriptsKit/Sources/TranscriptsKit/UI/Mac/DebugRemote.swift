#if os(macOS)
import AppKit
import SwiftUI

/// Drives the app from a text file, for automated screenshots and UI checks.
///
/// Only active when launched with `-debugCommandFile <path>`. Every line appended to the file is one
/// command; screenshots are rendered by the app itself (so they work while the screen is locked) and
/// written to `-debugOutput <folder>`.
@MainActor
final class DebugRemote {
    static var shared: DebugRemote?

    private weak var model: AppModel?
    private let commandFile: URL
    private let output: URL
    private var handled = 0
    private var timer: Timer?
    private var panels: [NSWindow] = []

    static func startIfRequested(model: AppModel) {
        guard shared == nil, let path = UserDefaults.standard.string(forKey: "debugCommandFile") else { return }
        let output = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "debugOutput") ?? NSTemporaryDirectory())
        let remote = DebugRemote(model: model, commandFile: URL(fileURLWithPath: path), output: output)
        shared = remote
        remote.start()
    }

    private init(model: AppModel, commandFile: URL, output: URL) {
        self.model = model
        self.commandFile = commandFile
        self.output = output
    }

    private func start() {
        DebugFrames.isActive = true
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private var pending: [String] = []
    private var waiting = false

    private func poll() {
        guard let text = try? String(contentsOf: commandFile, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.count > handled else { return }
        pending += lines[handled...]
        handled = lines.count
        drain()
    }

    /// Runs the queued commands in order; `wait <seconds>` pauses the queue, so a whole UI run can be written at once.
    private func drain() {
        guard !waiting else { return }
        while !pending.isEmpty {
            let line = pending.removeFirst()
            if line.hasPrefix("wait "), let seconds = Double(line.dropFirst(5)) {
                waiting = true
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                    self?.waiting = false
                    self?.drain()
                }
                return
            }
            run(line)
        }
    }

    private func log(_ message: String) {
        let url = output.appendingPathComponent("debug.log")
        let line = message + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func run(_ line: String) {
        guard let model else { return }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let command = parts.first ?? ""
        let argument = parts.count > 1 ? parts[1] : ""
        switch command {
        case "select":
            model.select(argument.isEmpty ? nil : argument)
        case "section":
            // section meetings|people
            model.show(argument == "people" ? .people : .meetings)
        case "back":
            model.selectedMeetingId = nil
        case "palette":
            model.overlay = .palette
        case "closeoverlay":
            model.overlay = nil
        case "appearance":
            model.settings.appearance = Appearance(rawValue: argument) ?? .system
            NSApp.appearance = argument == "dark" ? NSAppearance(named: .darkAqua) : (argument == "light" ? NSAppearance(named: .aqua) : nil)
        case "icon":
            model.setAppIcon((AppIconPreset(rawValue: argument) ?? .standard).look)
        case "onboarding":
            model.settings.onboardingDone = argument != "on"
        case "settings":
            model.request(.settings(AppModel.SettingsTab(rawValue: argument) ?? .general))
        case "live":
            model.startDemoRecording()
            model.request(.live)
        case "record":
            // The demo's recording with the live page closed.
            model.startDemoRecording()
        case "finishing":
            // finishing <meeting> <fraction>: as if its recording had just ended; a fraction of 1 means finished.
            let bits = argument.split(separator: " ").map(String.init)
            guard bits.count == 2, let fraction = Double(bits[1]) else { break }
            model.processingMeetingId = fraction < 1 ? bits[0] : nil
            try? model.database.update(meetingId: bits[0]) { meeting in
                meeting.status = fraction < 1 ? .processing : .ready
                meeting.progress = fraction
            }
            if fraction >= 1 { model.showFinished(bits[0]) }
        case "closelive":
            model.showsLive = false
        case "resize":
            // resize <width> <height>: the main window's content.
            let bits = argument.split(separator: " ").compactMap { Double($0) }
            if bits.count == 2 { mainWindow?.setContentSize(NSSize(width: bits[0], height: bits[1])) }
        case "micproblem":
            model.recording?.showMicrophoneProblem(argument == "silent" ? .silent : (argument == "nosignal" ? .noSignal : nil))
        case "pause":
            model.togglePause()
        case "stoplive":
            model.stopDemoRecording()
        case "menubar":
            showPanel(MenuBarContent(), width: 300, title: "MenuBar")
        case "upcoming":
            // upcoming <event id>: the popover of a meeting in "Anstehend", in a window of its own.
            if let meeting = model.upcoming.first(where: { $0.eventId == argument }) {
                showPanel(UpcomingPopover(meeting: meeting) {}, width: 280, title: "Upcoming")
            }
        case "notmine":
            // notmine <event id>: "Nicht mein Meeting" on a reminder.
            model.handle(.notMine(eventId: argument, title: argument))
        case "hidecalendar":
            if let meeting = model.upcoming.first(where: { $0.eventId == argument }), let item = HiddenCalendarItem.calendar(of: meeting) { model.hide(item) }
        case "calendarreport":
            // calendarreport [hours]
            log(model.calendar.report(hours: Double(argument) ?? 36, filter: model.meetingFilter).joined(separator: "\n"))
        case "unhideall":
            for item in model.settings.hiddenMeetings { model.unhide(item) }
        case "calendar":
            log("upcoming=\(model.upcoming.map { "\($0.eventId)[\($0.calendarTitle ?? "-")]" }) hidden=\(model.settings.hiddenMeetings.map(\.id)) onlyMine=\(model.settings.onlyMyMeetings) toasts=\(model.toasts.map { "\($0.title) | \($0.message) | \($0.action?.title ?? "-")" })")
        case "toast":
            model.showToast(argument.isEmpty ? "Zusammenfassung kopiert" : argument)
        case "mute":
            model.player.muted = true
        case "focus":
            model.focusedSegmentId = Int64(argument)
        case "naming":
            model.section = .meetings
            model.startNaming(argument.isEmpty ? nil : argument)
        case "person":
            model.section = .people
            model.openPersonId = argument
        case "snap":
            snapshot(window: "main", name: argument)
        case "closesheet":
            for window in NSApp.windows where window.isSheet { window.sheetParent?.endSheet(window) }
        case "snapsheet":
            snapshot(window: "sheet", name: argument)
        case "snapwindow":
            let names = argument.split(separator: " ").map(String.init)
            if names.count == 2 { snapshot(window: names[0], name: names[1]) }
        case "snapframe":
            // The whole window with its title bar and buttons, for the README.
            let names = argument.split(separator: " ").map(String.init)
            if names.count == 2 { snapshot(window: names[0], name: names[1], frame: true) }
        case "windows":
            log(NSApp.windows.map { "\($0.title) | \($0.identifier?.rawValue ?? "-") | \($0.frame) | visible=\($0.isVisible)" }.joined(separator: "\n"))
        case "mark":
            log("mark: \(argument)")
        case "activate":
            NSApp.activate()
        case "key":
            // key <text>: types the characters into the key window, as the keyboard would.
            for character in argument { sendKey(characters: String(character), code: 0) }
        case "keycode":
            // keycode <code> [cmd] [shift]: Return 36, Escape 53, Space 49, arrows 125 (down) 126 (up), Tab 48.
            let bits = argument.split(separator: " ").map(String.init)
            if let code = bits.first.flatMap({ UInt16($0) }) {
                var modifiers: NSEvent.ModifierFlags = []
                if bits.contains("cmd") { modifiers.insert(.command) }
                if bits.contains("shift") { modifiers.insert(.shift) }
                let characters = [36: "\r", 51: "\u{7F}", 53: "\u{1B}", 49: " ", 48: "\t", 125: String(UnicodeScalar(NSDownArrowFunctionKey)!), 126: String(UnicodeScalar(NSUpArrowFunctionKey)!)][Int(code)] ?? ""
                if code == 125 || code == 126 { modifiers.insert([.numericPad, .function]) }
                sendKey(characters: characters, code: code, modifiers: modifiers)
            }
        case "clickid":
            // clickid <id> [x]: clicks a view marked with `debugFrame`, in its middle or at that fraction of its width.
            let bits = argument.split(separator: " ").map(String.init)
            guard let id = bits.first, let (window, frame) = DebugFrames.locate(id) else {
                log("clickid: \(argument) not on screen; visible: \(DebugFrames.visibleIds.joined(separator: " "))")
                return
            }
            let fraction = bits.count > 1 ? Double(bits[1]) ?? 0.5 : 0.5
            click(in: window, at: NSPoint(x: frame.minX + frame.width * fraction, y: frame.midY))
        case "hoverid":
            // hoverid <id>: rests the pointer on a view marked with `debugFrame`, for that window only.
            guard let (window, frame) = DebugFrames.locate(argument) else { return log("hoverid: \(argument) not on screen") }
            if let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: NSPoint(x: frame.midX, y: frame.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ) {
                var view = window.contentView?.hitTest(event.locationInWindow)
                while let current = view {
                    current.trackingAreas.compactMap { $0.owner as? NSResponder }.forEach { $0.mouseMoved(with: event) }
                    view = current.superview
                }
            }
        case "ids":
            log("ids: \(DebugFrames.visibleIds.joined(separator: " "))")
        case "responder":
            let key = NSApp.keyWindow
            let first = key?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            log("responder: key=\(key.map { String(describing: type(of: $0)) } ?? "nil")#\(key?.windowNumber ?? 0) first=\(first.prefix(60)) selected=\(model.selectedMeetingId ?? "-")")
        case "dump":
            dump(model)
        case "clipboard":
            // What the last copy button put on the pasteboard.
            log("clipboard:\n\(NSPasteboard.general.string(forType: .string) ?? "-")")
        case "sync":
            // sync status|now|on|off|audio on|audio off|wipe: iCloud sync, in the demo's own zone (-demo.sync <zone>).
            switch argument {
            case "now": model.syncNow()
            case "on": model.setICloudSync(true)
            case "off": model.setICloudSync(false)
            case "audio on": model.setICloudAudio(true)
            case "audio off": model.setICloudAudio(false)
            case "wipe": Task { await model.deleteICloudData() }
            default: logSync(model)
            }
        case "syncaudio":
            // syncaudio <meeting>: a recording was put into the meeting's folder by hand.
            try? model.database.syncAudioChanged(argument)
        case "rename":
            // rename <meeting> <title>
            let bits = argument.split(separator: " ", maxSplits: 1).map(String.init)
            if bits.count == 2 { model.rename(meetingId: bits[0], to: bits[1]) }
        case "deletemeeting":
            model.deleteMeeting(argument)
        case "quit":
            NSApp.terminate(nil)
        default:
            log("unknown command: \(line)")
        }
    }

    /// What iCloud sync is doing and what the database holds, for checking two instances against each other.
    private func logSync(_ model: AppModel) {
        let pending = (try? model.database.syncPendingChanges()) ?? []
        let people = model.people.map { "\($0.isMe ? "*" : "")\($0.name)" }.sorted()
        let voices = (try? model.database.voiceprints().count) ?? 0
        let audio = model.rows.filter { !SyncAudio.files(of: $0.id).isEmpty }.map(\.id)
        let meetings = model.rows.map { "\($0.id)=\($0.meeting.title)[\($0.meeting.status.rawValue),lines:\((try? model.database.detail(of: $0.id)?.segments.count) ?? 0)]" }
        log("sync state=\(model.syncState) on=\(model.settings.iCloudSync) audio=\(model.settings.iCloudAudio) pending=\(pending.count) \(pending.prefix(6).map { "\($0.recordType):\($0.recordName.prefix(8))\($0.deleted ? "-" : "")" })")
        log("sync meetings(\(meetings.count))=\(meetings.joined(separator: "; "))")
        log("sync people(\(people.count))=\(people) voices=\(voices) audio=\(audio)")
    }

    /// What the meeting's tasks look like right now, for checking a UI run.
    private func dump(_ model: AppModel) {
        var lines: [String] = []
        if let detail = model.detail {
            lines.append("summary topics=\(detail.summary?.topics.count ?? 0) decisions=\(detail.summary?.decisions.count ?? 0) questions=\(detail.summary?.openQuestions.count ?? 0)")
            for item in detail.actionItems {
                lines.append("  task \(item.id ?? 0) done=\(item.done) \"\(item.text)\" owner=\(item.owner ?? "-") due=\(item.due ?? "-")")
            }
        }
        lines.append("toasts=\(model.toasts.map(\.title)) key=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil")")
        log(lines.joined(separator: "\n"))
    }

    private func click(in window: NSWindow, at location: NSPoint) {
        let types: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp]
        let events = types.compactMap { type in
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )
        }
        guard events.count == 2 else { return }
        // AppKit controls track the mouse in a loop that reads the queue until the button comes up,
        // so the release waits in the queue before the press is sent.
        NSApp.postEvent(events[1], atStart: false)
        NSApp.sendEvent(events[0])
    }

    private func sendKey(characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        // To the key window, as a real key press would go.
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) {
                NSApp.sendEvent(event)
            }
        }
    }

    private func showPanel<Content: View>(_ content: Content, width: CGFloat, title: String) {
        guard let model else { return }
        let hosting = NSHostingView(rootView: content.environment(model).background(Theme.popover))
        hosting.frame.size = hosting.fittingSize
        let size = NSSize(width: width, height: max(hosting.fittingSize.height, 100))
        // Shown again, it replaces the one before: `snapwindow` takes the first window with the title.
        for old in panels where old.title == title { old.close() }
        panels.removeAll { $0.title == title }
        let panel = NSWindow(contentRect: NSRect(origin: NSPoint(x: 200, y: 200), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = title
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        panel.isReleasedWhenClosed = false
        panel.orderFront(nil)
        panels.append(panel)
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    /// Renders a window's content into a PNG, without touching the screen.
    private func snapshot(window name: String, name file: String, frame: Bool = false) {
        let window: NSWindow?
        switch name {
        case "main": window = mainWindow
        case "settings": window = NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true || $0.identifier?.rawValue.contains("settings") == true || $0.title.contains("Allgemein") || $0.title.contains("KI") || $0.title.contains("Aufnahme") && $0.frame.width < 800 || $0.title.contains("Transkription") || $0.title.contains("Stimmen") }
        case "sheet": window = NSApp.windows.first { $0.isSheet && $0.isVisible }
        default: window = NSApp.windows.first { $0.title == name }
        }
        guard let window, let content = window.contentView else {
            log("snap: no window \(name)")
            return
        }
        let view = frame ? content.superview ?? content : content

        // Give SwiftUI a moment to settle after the last change.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [output] in
            view.layoutSubtreeIfNeeded()
            // Always at 2x, whichever screen the window is on.
            let size = view.bounds.size
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { return }
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            if frame { Self.colourWindowButtons(of: window, in: view, on: rep) }
            // With dropdowns open, they are drawn in on top.
            let data = (window.childWindows ?? []).contains(where: \.isVisible) ? Self.composite(window, content: view, base: rep) : rep.representation(using: .png, properties: [:])
            if let data {
                try? data.write(to: output.appendingPathComponent("\(file).png"))
            }
        }
    }
}

extension DebugRemote {
    /// The title bar's buttons in the colours of an active window: macOS draws them grey while the app isn't in front,
    /// which it often isn't while the screenshots are taken.
    static func colourWindowButtons(of window: NSWindow, in view: NSView, on rep: NSBitmapImageRep) {
        let buttons: [(NSWindow.ButtonType, NSColor)] = [
            (.closeButton, NSColor(red: 1.0, green: 0.37, blue: 0.34, alpha: 1)),
            (.miniaturizeButton, NSColor(red: 1.0, green: 0.74, blue: 0.18, alpha: 1)),
            (.zoomButton, NSColor(red: 0.16, green: 0.78, blue: 0.25, alpha: 1)),
        ]
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for (type, colour) in buttons {
            guard let button = window.standardWindowButton(type), !button.isHidden else { continue }
            var rect = button.convert(button.bounds, to: view)
            if view.isFlipped { rect.origin.y = view.bounds.height - rect.maxY }
            let side = min(rect.width, rect.height)
            let circle = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            colour.setFill()
            NSBezierPath(ovalIn: circle).fill()
            colour.blended(withFraction: 0.25, of: .black)?.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.25, dy: 0.25))
            ring.lineWidth = 0.5
            ring.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The window's content with the dropdowns open above it drawn in, each with a soft shadow, at twice the size.
    static func composite(_ window: NSWindow, content view: NSView, base rep: NSBitmapImageRep) -> Data? {
        func children(of window: NSWindow) -> [NSWindow] {
            (window.childWindows ?? []).filter(\.isVisible).flatMap { [$0] + children(of: $0) }
        }
        let base = window.convertToScreen(view.convert(view.bounds, to: nil))
        let layers = children(of: window).compactMap { child -> (NSRect, NSBitmapImageRep)? in
            guard let content = child.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return nil }
            content.cacheDisplay(in: content.bounds, to: rep)
            return (child.convertToScreen(content.convert(content.bounds, to: nil)), rep)
        }
        let bounds = layers.reduce(base) { $0.union($1.0.insetBy(dx: -24, dy: -24)) }
        let scale: CGFloat = 2
        guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        canvas.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        rep.draw(in: NSRect(x: base.minX - bounds.minX, y: base.minY - bounds.minY, width: base.width, height: base.height))
        for (frame, layer) in layers {
            let target = NSRect(x: frame.minX - bounds.minX, y: frame.minY - bounds.minY, width: frame.width, height: frame.height)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
            shadow.shadowBlurRadius = 18
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            shadow.set()
            NSColor.textBackgroundColor.setFill()
            NSBezierPath(roundedRect: target.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: target, xRadius: 10, yRadius: 10).addClip()
            layer.draw(in: target)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        return canvas.representation(using: .png, properties: [:])
    }
}

#endif
