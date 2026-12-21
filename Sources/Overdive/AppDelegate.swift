import AppKit
import os

private let log = Logger(subsystem: "dev.overdive.Overdive", category: "voice")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let glow = NotchGlow()
    private let questionCard = QuestionCard()
    private let connection = ModelConnection()
    private lazy var setup: SetupWindow = {
        let window = SetupWindow(phone: phone, connection: connection, location: location)
        window.model.relayAddress = remote.relay?.absoluteString ?? ""
        window.model.applyRelay = { [weak self] url in
            guard let self else { return false }
            guard self.remote.relay != url else { return true }
            guard self.remote.setRelay(url) else { return false }
            self.remotePairing.close()
            return true
        }
        window.model.showRemotePairing = { [weak self] in self?.showRemotePairing() }
        return window
    }()
    private var askedQuestion: String?
    private var finishedAt = Date.distantPast
    private var askedOptions: [String] = []
    private let assistant = VoiceAssistant()
    private let phone = Phone()
    private let location = LocationSharing()
    private lazy var agent = Agent(phone: phone, location: location)
    private let voice = Voice()
    private let takeover = Takeover()
    private var statusLine = "Idle" {
        didSet { remote.publish() }
    }
    private let remote = Remote()
    private let remotePairing = RemotePairingWindow()
    private let rightOption = RightOption()
    private var talkTask: Task<Void, Never>?
    private weak var trialSetup: SetupModel?
    private var heldClip: Data?
    private var heldTimer: Task<Void, Never>?
    /// The Mac's always-on microphone would hear a command spoken to the phone too, so it yields while the phone records.
    private var phoneHearingUntil = Date.distantPast
    private var phoneHearingTimeout: Task<Void, Never>?
    /// The phone's listening session, which the notch mirrors; its clips in flight own the command preparation.
    private var phoneListening = false
    private var phoneSpeaking = false
    private var phoneClipsInFlight = 0
    private var phoneIsHearing: Bool { Date() < phoneHearingUntil }

    private var listening: Bool {
        get { UserDefaults.standard.bool(forKey: "listening") }
        set { UserDefaults.standard.set(newValue, forKey: "listening") }
    }

    private var fast: Bool {
        get { UserDefaults.standard.object(forKey: "fast") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "fast") }
    }

    /// Off by default: scripts act invisibly and in bulk, so touching the Mac can't stop them like clicks.
    private var appleScript: Bool {
        get { UserDefaults.standard.bool(forKey: "appleScript") }
        set { UserDefaults.standard.set(newValue, forKey: "appleScript") }
    }

    private weak var phoneStatusItem: NSMenuItem?
    private var awakeActivity: NSObjectProtocol?

    private func keepAwake(_ enabled: Bool) {
        if enabled, awakeActivity == nil {
            awakeActivity = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled, reason: "Keep Mac Awake in potato"
            )
        } else if !enabled, let awakeActivity {
            ProcessInfo.processInfo.endActivity(awakeActivity)
            self.awakeActivity = nil
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        keepAwake(false)
        phone.stopMonitoring()
    }

    private var apiKey: String? { connection.apiKey }

    func applicationDidFinishLaunching(_ notification: Notification) {
        keepAwake(UserDefaults.standard.bool(forKey: "keepMacAwake"))
        location.onDisable = { [weak self] in
            guard let self else { return }
            if self.agent.isRunning && self.agent.locationRequested { self.stop() }
            self.agent.resetConversation()
        }
        let autosaveName = "Overdive"
        // AppKit measures this from the right edge; 0 is rightmost. Only seeded once so a later ⌘-drag sticks.
        let positionKey = "NSStatusItem Preferred Position \(autosaveName)"
        if UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[positionKey] == nil {
            UserDefaults.standard.set(0, forKey: positionKey)
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = autosaveName
        let icon = NSImage(named: "PotatoTemplate") ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "potato")
        icon?.size = NSSize(width: 18, height: 18)
        icon?.isTemplate = true
        icon?.accessibilityDescription = "potato"
        statusItem.button?.image = icon
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        connection.onVoiceChange = { [weak self] in
            guard let self, self.assistant.state != .idle else { return }
            self.assistant.stop()
        }
        connection.onProviderChange = { [weak self] in
            guard let self else { return }
            if self.assistant.state != .idle { self.assistant.stop() }
            if self.agent.isRunning { self.stop("Connection changed") }
            self.agent.resetConversation()
            self.heldTimer?.cancel()
            self.heldClip = nil
            self.askedQuestion = nil
            self.finishedAt = .distantPast
            self.questionCard.hide()
        }
        voice.onSpeechStart = { [weak self] in
            guard let self, !self.agentBusy, !self.phoneIsHearing else { return }
            self.heldTimer?.cancel()
            self.glow.set(.listening)
            self.prepareCommand()
        }
        voice.onDiscard = { [weak self] in self?.voiceDiscarded() }
        voice.onLevel = { [weak self] level in self?.glow.setLevel(level) }
        rightOption.onDown = { [weak self] in self?.talkKeyPressed() }
        rightOption.onUp = { [weak self] held, time in self?.talkKeyReleased(after: held, at: time) }
        rightOption.onCancel = { [weak self] in self?.talkKeyCancelled() }
        rightOption.start()
        voice.onClip = { [weak self] wav in
            guard let self, !self.phoneIsHearing else { return }
            let session = self.voice.generation
            let provider = self.connection.provider
            Task { [weak self] in
                let verdict = await SoundCheck.classify(wav)
                guard let self, self.voice.generation == session, self.connection.provider == provider else { return }
                guard verdict.isSpeech else {
                    log.info("dropped clip: speech \(verdict.speech, format: .fixed(precision: 2)), loudest \(verdict.top, privacy: .public)")
                    self.voiceDiscarded()
                    return
                }
                self.routeClip(wav)
            }
        }
        agent.onLeftover = { [weak self] wav in
            self?.run(.audio(wav))
        }
        // Progress stays in the menu's status line; on screen the notch glow already shows that work is happening.
        agent.onStatus = { [weak self] text in
            self?.statusLine = text
        }
        agent.onFinish = { [weak self] text, citations, result in
            self?.finish(text, citations: citations, result: result)
        }
        agent.onQuestion = { [weak self] question in
            guard let self else { return }
            self.askedQuestion = question.text
            self.askedOptions = question.options
            self.questionCard.show(question)
            guard self.agent.isRunning else { return }
            // While it waits, clicking the card or typing an answer must not count as taking over.
            self.takeover.disarm()
            self.glow.set(self.assistant.state == .active ? .listening : .hidden)
            self.statusLine = "Waiting for your answer"
            self.reportToAssistant(question.text)
        }
        assistant.onState = { [weak self] state in self?.assistantChanged(state) }
        assistant.onError = { [weak self] message in self?.notice(message) }
        assistant.onLevel = { [weak self] level in self?.glow.setLevel(level) }
        assistant.isBusy = { [weak self] in self?.agent.isRunning ?? false }
        assistant.onToolCall = { [weak self] name, parameters in
            self?.assistantTool(name, parameters) ?? "potato is not available"
        }
        remote.onTool = { [weak self] name, parameters in
            guard let self else { return "potato is not available" }
            if name == "run_audio" { return self.remoteAudio(parameters["audio"]) }
            let reply = self.assistantTool(name, parameters)
            // That wording is for a voice model; the phone shows progress itself.
            return reply.hasPrefix("Started") ? "" : reply
        }
        remote.onHearing = { [weak self] level, speaking in self?.phoneHearing(level, speaking: speaking) }
        remote.state = { [weak self] in
            guard let self else { return [:] }
            return ["status": Remote.status(self.statusLine), "running": self.agent.isRunning,
                    "question": self.askedQuestion as Any, "options": self.askedQuestion == nil ? [] : self.askedOptions]
        }
        remote.connect()
        questionCard.onAnswer = { [weak self] answer in
            self?.run(.text(answer))
        }
        takeover.onTouch = { [weak self] in
            guard let self, self.agent.isRunning else { return }
            self.stop()
        }
        phone.onTouch = takeover.onTouch

        if listening { startListening() }
        TextReader.warmUp()
        phone.onStatusChange = { [weak self] in self?.phoneStatusItem?.title = $0 }
        phone.startMonitoring()
        // A Mac that can't run a task yet (new install, revoked permission, no key), or a setup interrupted by a
        // relaunch, opens setup where it left off.
        if !Permission.missing.isEmpty || !connection.hasAPIKey || UserDefaults.standard.object(forKey: "setupStep") != nil {
            setup.show()
        }
    }

    private func voiceDiscarded() {
        guard !agentBusy else { return }
        if heldClip != nil {
            runHeldClip()
        } else {
            agent.discardPreparation()
            glow.set(.hidden)
        }
    }

    private func routeClip(_ wav: Data) {
        if agent.isWaitingForAnswer {
            answer(.audio(wav))
        } else if agent.isRunning {
            agent.addFollowUp(wav)
        } else if let held = heldClip {
            heldClip = nil
            run(.audio(SpeechGate.join([held, wav])))
        } else if wav.count - 44 < SpeechGate.rate * 2 {
            // Under a second is usually the start of a sentence cut by a pause; wait briefly for the rest.
            heldClip = wav
            heldTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.runHeldClip()
            }
        } else {
            run(.audio(wav))
        }
    }

    private func runHeldClip() {
        heldTimer?.cancel()
        guard let held = heldClip else { return }
        heldClip = nil
        run(.audio(held))
    }

    /// Busy acting, as opposed to idle or waiting for the user's answer to a question.
    private var agentBusy: Bool { agent.isRunning && !agent.isWaitingForAnswer }

    private func answer(_ reply: Goal) {
        questionCard.hide()
        askedQuestion = nil
        glow.set(.thinking)
        statusLine = "Got your answer"
        takeover.arm()
        agent.answer(reply)
    }

    private func run(_ goal: Goal, releasedAt: TimeInterval? = nil) {
        if agent.isWaitingForAnswer { return answer(goal) }
        let label = switch goal {
        case .audio: "🎙 Heard you"
        case let .text(text): "▶ \(text)"
        }
        // An answer or follow-up ("the cheaper one") only makes sense with the conversation, which triage doesn't see.
        let continuing = askedQuestion != nil || Date().timeIntervalSince(finishedAt) < 30
        glow.set(.hidden)
        questionCard.hide()
        askedQuestion = nil
        let blocking = Permission.missing.filter { $0 != .microphone }
        guard blocking.isEmpty else {
            agent.discardPreparation()
            setup.show(at: .permissions)
            return
        }
        guard let apiKey else {
            agent.discardPreparation()
            setup.show(at: .model)
            return
        }
        let isTrial = releasedAt != nil && trialSetup?.trial == .keyDetected
        if !isTrial, setup.isKey { NSApp.hide(nil) }
        glow.set(.thinking)
        statusLine = label
        takeover.arm()
        let direct = connection.provider == .openAI
        let client = ChatClient(apiKey: apiKey, model: direct ? OpenAIAPI.model : connection.openRouterModel.rawValue,
                                fastMode: { [connection, fast] in direct ? connection.openAIFast : fast },
                                reasoning: connection.reasoning, direct: direct, webSearch: connection.webSearch)
        agent.start(
            goal: goal, client: client,
            appleScript: appleScript, aboutMe: Keychain.read(Keychain.aboutMe), releasedAt: releasedAt
        )
        if isTrial { trialSetup?.startTrial(runID: agent.runID) }
        if !continuing, assistant.state != .active, case let .text(text) = goal {
            triage(text, run: agent.runID)
        }
    }

    // MARK: Right Option

    private func prepareCommand() {
        guard !agent.isRunning, let apiKey else { return }
        agent.prepare()
        ChatClient.warmUp(apiKey: apiKey, direct: connection.provider == .openAI)
    }

    private func talkKeyPressed() {
        guard assistant.state == .idle else { return }
        let pressed = ContinuousClock.now
        if !agent.isRunning {
            trialSetup = setup.isKey && setup.model.step == .tryIt ? setup.model : nil
            trialSetup?.noteTalkKey()
        }
        talkTask = Task {
            guard !Task.isCancelled, assistant.state == .idle else { return }
            do {
                try await voice.start(manual: true)
            } catch {
                if !Task.isCancelled { notice(error.localizedDescription) }
                return
            }
            guard !Task.isCancelled, voice.isRunning else { return }
            // Debounce modifier shortcuts from key-down, so mic startup counts toward the delay.
            try? await Task.sleep(until: pressed + .milliseconds(70))
            guard !Task.isCancelled, voice.isRunning, !agentBusy else { return }
            glow.set(.listening)
            try? await Task.sleep(until: pressed + .milliseconds(300))
            guard !Task.isCancelled, voice.isRunning, assistant.state == .idle else { return }
            prepareCommand()
        }
    }

    private var canStartWithDoubleTap: Bool {
        !questionCard.isVisible && !agent.isRunning && assistant.state == .idle && connection.voiceProvider != .off
    }

    private func talkKeyReleased(after held: TimeInterval, at time: TimeInterval) {
        let clip = finishTalk()
        switch rightOption.gesture(held: held, releasedAt: time, allowDoubleTap: canStartWithDoubleTap) {
        case .tap: return talkKeyTapped()
        case .doubleTap:
            agent.discardPreparation()
            return startAssistant()
        case .hold: break
        }
        guard let clip else {
            agent.discardPreparation()
            if !agentBusy { glow.set(.hidden) }
            return
        }
        if agent.isWaitingForAnswer {
            answer(.audio(clip))
        } else if agent.isRunning {
            agent.addFollowUp(clip)
        } else {
            run(.audio(clip), releasedAt: time)
        }
    }

    private func talkKeyTapped() {
        agent.discardPreparation()
        if questionCard.isVisible {
            askedQuestion = nil
            if agent.isRunning { return stop() }
            questionCard.hide()
            glow.set(phoneListening || assistant.state == .active ? .listening : .hidden)
            remote.publish()
        } else if agent.isRunning {
            stop("Stopped")
        } else if assistant.state != .idle {
            assistant.stop()
        } else {
            glow.set(.hidden)
        }
    }

    private func talkKeyCancelled() {
        agent.discardPreparation()
        _ = finishTalk()
        if !agentBusy { glow.set(.hidden) }
    }

    private func finishTalk() -> Data? {
        guard let talkTask else { return nil }
        talkTask.cancel()
        self.talkTask = nil
        let clip = voice.endManual()
        if !listening { voice.stop() }
        return clip
    }

    // MARK: Local triage

    private func triage(_ text: String, run: Int) {
        guard LocalTriage.isAvailable else { return }
        Task {
            guard let command = await LocalTriage.instantCommand(text),
                  agent.isRunning, agent.runID == run, agent.actionsTaken == 0,
                  !phone.enabled || !command.isAmbiguous else { return }
            log.content("triage did locally:", text)
            agent.cancel()
            await perform(command)
            finish("Ignored")
        }
    }

    private func perform(_ command: LocalTriage.Instant) async {
        switch command {
        case let .key(combo):
            _ = Input.key(combo)
        case let .scroll(lines):
            let mouse = NSEvent.mouseLocation
            let height = NSScreen.screens.first?.frame.height ?? 0
            Input.scroll(at: CGPoint(x: mouse.x, y: height - mouse.y), lines: lines)
        case let .open(target):
            _ = await Tools.open(target)
        }
    }

    // MARK: Voice assistant

    private func startAssistant() {
        let provider = connection.voiceProvider
        guard provider != .off, assistant.state == .idle, !agent.isRunning else { return }
        guard let key = connection.voiceKey else {
            connection.selectVoice(provider)
            setup.show(at: .voice)
            return
        }
        heldTimer?.cancel()
        heldClip = nil
        voice.stop()
        glow.set(.listening)
        Task {
            do {
                guard connection.voiceProvider == provider, key == connection.voiceKey, !agent.isRunning else {
                    assistantChanged(.idle)
                    return
                }
                try await assistant.start(provider: provider, apiKey: key)
            } catch {
                notice("Couldn't start the voice assistant. \(error.localizedDescription)")
            }
        }
    }

    private func assistantChanged(_ state: VoiceAssistant.State) {
        guard state == .idle else { return }
        if !agentBusy { glow.set(.hidden) }
        if listening { startListening() }
    }

    private func assistantTool(_ name: String, _ parameters: [String: Any]) -> String {
        switch name {
        case "run_task":
            let task = (parameters["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty else { return "No task given" }
            guard !agentBusy else { return "Busy with another task (latest step: \(statusLine)). Ask the user whether to stop it." }
            run(.text(task))
            return agent.isRunning ? "Started. potato will report back when it's done." : "Couldn't start: \(statusLine)"
        case "task_status":
            return agent.isRunning ? "Working on it; latest step: \(statusLine)" : "Not working on anything. Last result: \(statusLine)"
        case "stop_task":
            guard agent.isRunning else { return "Nothing is running." }
            stop("Stopped")
            return "Stopped."
        default:
            return "Unknown tool \(name)"
        }
    }

    private func phoneHearing(_ level: Float?, speaking: Bool) {
        phoneHearingUntil = Date().addingTimeInterval(2)
        phoneHearingTimeout?.cancel()
        guard let level else { return phoneStoppedListening() }
        phoneListening = true
        if speaking, !phoneSpeaking, !agentBusy { prepareCommand() }
        phoneSpeaking = speaking
        // The phone sends at least one update a second; one that loses its connection never says it stopped.
        phoneHearingTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.phoneStoppedListening()
        }
        guard !agentBusy else { return }
        glow.set(.listening)
        glow.setLevel(speaking ? level : 0)
    }

    private func phoneStoppedListening() {
        phoneHearingTimeout?.cancel()
        guard phoneListening else { return }
        phoneListening = false
        phoneSpeaking = false
        phoneDiscarded()
    }

    private func phoneDiscarded() {
        guard !agentBusy, phoneClipsInFlight == 0 else { return }
        agent.discardPreparation()
        glow.set(phoneListening || assistant.state == .active ? .listening : .hidden)
    }

    private func remoteAudio(_ encoded: Any?) -> String {
        phoneHearingUntil = Date().addingTimeInterval(2)
        guard let encoded = encoded as? String, let audio = Data(base64Encoded: encoded),
              let wav = Remote.wav(fromAudio: audio) else {
            phoneSpeaking = false
            phoneDiscarded()
            return "Couldn’t read the recording"
        }
        phoneSpeaking = false
        phoneClipsInFlight += 1
        Task { [weak self] in
            // The phone listens continuously, so like the Mac's own microphone it hears coughs and door slams.
            let verdict = await SoundCheck.classify(wav)
            guard let self else { return }
            self.phoneClipsInFlight -= 1
            guard verdict.isSpeech else {
                log.info("dropped phone clip: speech \(verdict.speech, format: .fixed(precision: 2))")
                return self.phoneDiscarded()
            }
            if self.agentBusy { self.agent.addFollowUp(wav) } else { self.run(.audio(wav)) }
        }
        return ""
    }

    private func reportToAssistant(_ message: String) {
        guard assistant.state == .active, !Agent.isIgnored(message) else { return }
        let shown = Agent.displayText(message)
        if shown == askedQuestion || message == askedQuestion {
            let options = askedOptions.isEmpty ? "" : " Options: \(askedOptions.joined(separator: ", "))."
            assistant.notify("[potato] Needs the user's input: \(shown)\(options)")
        } else {
            assistant.notify("[potato] Task finished: \(shown)")
        }
    }

    private func stop(_ reason: String? = nil) {
        agent.cancel()
        finish(reason, stopped: true)
    }

    private func finish(_ message: String?, stopped: Bool = false, citations: [URL] = [], result: ResultCard? = nil) {
        // Ignored results leave the status line alone, so the phone would keep showing the task as running.
        defer { remote.publish() }
        glow.set(phoneListening || assistant.state == .active ? .listening : .hidden)
        takeover.disarm()
        trialSetup?.finishTrial(runID: agent.runID, message: stopped || agent.awaitingReplyOnFinish ? nil : message)
        trialSetup = nil
        guard let message else {
            finishedAt = Date()
            statusLine = "Idle"
            questionCard.hide()
            return
        }
        if !Agent.isIgnored(message) { finishedAt = Date() }
        reportToAssistant(message)
        guard !Agent.isIgnored(message) else { return }
        let shown = Agent.displayText(message)
        statusLine = shown
        // A question already has its own card.
        guard shown != askedQuestion, message != askedQuestion else { return }
        questionCard.show(Question(text: shown, image: nil, options: [], citations: citations,
                                   result: result ?? ResultCard(markdown: shown)))
    }

    private func notice(_ text: String) {
        questionCard.show(Question(text: text, image: nil, options: []))
    }

    private func startListening() {
        Task {
            guard listening, assistant.state == .idle else { return }
            do {
                try await voice.start()
            } catch {
                notice("Microphone: \(error.localizedDescription)")
            }
        }
    }

    private func permissionsMenu() -> NSMenuItem {
        let missing = Permission.missing
        let submenu = NSMenu()
        for permission in Permission.allCases {
            let granted = permission.isGranted
            let showSettings = setup.model.offersSettings(for: permission)
            let title = showSettings ? "Open Screen Recording Settings…" : "Grant \(permission.title)…"
            let item = ActionItem(granted ? permission.title : title) { [weak self] in
                if granted {
                    permission.openSettings()
                } else {
                    Task { await self?.setup.model.requestPermission(permission) }
                }
            }
            item.state = granted ? .on : .off
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let scriptItem = ActionItem("Allow AppleScript Automation") { [weak self] in self?.appleScript.toggle() }
        scriptItem.state = appleScript ? .on : .off
        submenu.addItem(scriptItem)
        let share = ActionItem(LocationSharing.title) { [weak self] in
            guard let self else { return }
            self.location.setEnabled(!self.location.enabled)
            if self.location.blocked { self.location.openSettings() }
        }
        share.state = location.enabled ? .on : .off
        share.toolTip = LocationSharing.detail
        submenu.addItem(share)
        let logsItem = ActionItem("Detailed Logs (includes what you say)") {
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "detailedLogs"), forKey: "detailedLogs")
        }
        logsItem.state = UserDefaults.standard.bool(forKey: "detailedLogs") ? .on : .off
        submenu.addItem(logsItem)
        let phoneItem = ActionItem("Allow Phone Control (Android)") { [weak self] in
            self?.phone.enabled.toggle()
        }
        phoneItem.state = phone.enabled ? .on : .off
        submenu.addItem(phoneItem)
        if phone.enabled {
            let status = label(phone.status)
            phoneStatusItem = status
            submenu.addItem(status)
            if phone.connection != .missingADB {
                submenu.addItem(ActionItem("Connect over Wi-Fi…") { [weak self] in
                    self?.setup.show(at: .extras)
                    self?.setup.model.showPhonePairing = true
                })
            }
        }
        submenu.addItem(.separator())
        submenu.addItem(label("Screen Recording applies after a relaunch"))
        submenu.addItem(ActionItem("Relaunch potato") { Permission.relaunch() })
        let item = NSMenuItem(title: missing.isEmpty ? "Permissions" : "⚠︎ Permissions (\(missing.count) missing)", action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    // MARK: Menu

    static func menuStatus(_ text: String) -> String {
        let words = text.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        let preview = words.prefix(2).joined(separator: " ")
        return words.count > 2 || preview.count > 32 ? String(preview.prefix(32)) + "…" : preview
    }

    private func label(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(label(Self.menuStatus(statusLine)))
        let hasAssistant = connection.voiceProvider != .off
        let hint = questionCard.isVisible ? "tap to close the card"
            : canStartWithDoubleTap ? "double-tap for voice chat" : "tap to stop"
        menu.addItem(label("Hold right ⌥ to talk · \(hint)"))
        menu.addItem(.separator())

        if agent.isRunning {
            menu.addItem(ActionItem("Stop") { [weak self] in self?.stop("Stopped") })
        }
        if !agentBusy {
            let answering = agent.isWaitingForAnswer
            menu.addItem(ActionItem(answering ? "Answer…" : "Run Command…") { [weak self] in self?.promptForCommand() })
        }
        if hasAssistant {
            switch assistant.state {
            case .idle:
                if !agent.isRunning {
                    menu.addItem(ActionItem("Start Voice Assistant") { [weak self] in self?.startAssistant() })
                }
            case .connecting:
                menu.addItem(label("Connecting Voice Assistant…"))
            case .active:
                menu.addItem(ActionItem("Stop Voice Assistant") { [weak self] in self?.assistant.stop() })
            }
        }
        let listen = ActionItem("Listen to Microphone") { [weak self] in self?.toggleListening() }
        listen.state = listening ? .on : .off
        menu.addItem(listen)
        let awake = ActionItem("Keep Mac Awake") { [weak self] in
            guard let self else { return }
            let enabled = self.awakeActivity == nil
            self.keepAwake(enabled)
            UserDefaults.standard.set(enabled, forKey: "keepMacAwake")
        }
        awake.state = awakeActivity == nil ? .off : .on
        awake.toolTip = "Prevent idle sleep while potato is running. The display can still turn off."
        menu.addItem(awake)
        menu.addItem(.separator())

        let provider = connection.provider.rawValue
        menu.addItem(ActionItem("Connection: \(provider)…") { [weak self] in self?.setup.show(at: .model) })
        let direct = connection.provider == .openAI
        if direct {
            menu.addItem(label("Model: \(OpenAIAPI.modelName)"))
        } else {
            addOpenRouterModels(to: menu)
        }
        addReasoning(to: menu)
        let astra = direct || connection.openRouterModel == .astra
        let fastItem = ActionItem(astra ? "Fast Mode (priority tier, 2× price)" : "Fast Mode (fastest provider)") { [weak self] in
            if direct { self?.connection.openAIFast.toggle() }
            else { self?.fast.toggle() }
        }
        fastItem.state = (direct ? connection.openAIFast : fast) ? .on : .off
        menu.addItem(fastItem)
        let search = ActionItem("Web Search") { [weak self] in self?.connection.webSearch.toggle() }
        search.state = connection.webSearch ? .on : .off
        search.toolTip = "Look up current information without opening a browser. Searches may cost extra."
        menu.addItem(search)
        addAboutMe(to: menu)
        addVoiceMenu(to: menu)
        if remote.relay != nil { addRemoteMenu(to: menu) }
        menu.addItem(ActionItem("Setup…") { [weak self] in self?.setup.show() })
        menu.addItem(permissionsMenu())
        menu.addItem(.separator())
        menu.addItem(ActionItem("About potato") { AboutPanel.shared.show() })
        menu.addItem(ActionItem("Quit Potato") { NSApp.terminate(nil) })
    }

    private func showRemotePairing() {
        if remote.pairing == nil, !remote.pair() {
            return notice("Couldn’t save the pairing key in Keychain.")
        }
        if let pairing = remote.pairing { remotePairing.show(pairing.link) }
    }

    private func addRemoteMenu(to menu: NSMenu) {
        guard remote.pairing != nil else {
            menu.addItem(ActionItem("Pair iPhone…") { [weak self] in self?.showRemotePairing() })
            return
        }
        let item = NSMenuItem(title: "iPhone Remote", action: nil, keyEquivalent: "")
        let options = NSMenu()
        options.addItem(label(remote.phones > 0 ? "iPhone connected" : "iPhone not connected"))
        options.addItem(ActionItem("Show Pairing Code…") { [weak self] in self?.showRemotePairing() })
        options.addItem(ActionItem("Unpair") { [weak self] in
            guard let self else { return }
            guard self.remote.unpair() else { return self.notice("Couldn’t remove the pairing from Keychain.") }
            self.remotePairing.close()
        })
        item.submenu = options
        menu.addItem(item)
    }

    private func addVoiceMenu(to menu: NSMenu) {
        let options = NSMenu()
        for provider in VoiceProvider.allCases {
            let item = ActionItem(provider.rawValue) { [weak self] in
                guard let self else { return }
                self.connection.selectVoice(provider)
                if self.connection.pendingVoice != nil { self.setup.show(at: .voice) }
            }
            item.state = provider == connection.voiceProvider ? .on : .off
            options.addItem(item)
        }
        options.addItem(.separator())
        options.addItem(ActionItem("Voice Settings…") { [weak self] in self?.setup.show(at: .voice) })
        let item = NSMenuItem(title: "Voice Assistant: \(connection.voiceProvider.rawValue)", action: nil, keyEquivalent: "")
        item.submenu = options
        menu.addItem(item)
    }

    private func addOpenRouterModels(to menu: NSMenu) {
        let models = NSMenu()
        let model = connection.openRouterModel
        for choice in ModelConnection.OpenRouterModel.allCases {
            let item = ActionItem(choice.title) { [weak self] in self?.connection.openRouterModel = choice }
            item.state = choice == model ? .on : .off
            models.addItem(item)
        }
        let modelItem = NSMenuItem(title: "Model: \(model.title)", action: nil, keyEquivalent: "")
        modelItem.submenu = models
        menu.addItem(modelItem)
    }

    private static func reasoningTitle(_ effort: String) -> String {
        effort == "xhigh" ? "Extra High" : effort.capitalized
    }

    private func addReasoning(to menu: NSMenu) {
        guard !connection.reasoningLevels.isEmpty else { return }
        let levels = NSMenu()
        for level in connection.reasoningLevels {
            let item = ActionItem(Self.reasoningTitle(level)) { [weak self] in self?.connection.reasoning = level }
            item.state = level == connection.reasoning ? .on : .off
            levels.addItem(item)
        }
        let reasoningItem = NSMenuItem(title: "Reasoning: \(Self.reasoningTitle(connection.reasoning))", action: nil, keyEquivalent: "")
        reasoningItem.submenu = levels
        menu.addItem(reasoningItem)
    }

    private func addAboutMe(to menu: NSMenu) {
        menu.addItem(ActionItem("About Me…") { [weak self] in
            guard let about = Prompt.ask(
                title: "About me",
                message: "Details potato may use when a task needs them, like filling in a form. Sent to the model with every task. ⌘Return saves.",
                symbol: "person.crop.circle",
                initial: Keychain.read(Keychain.aboutMe) ?? "",
                multiline: true
            ) else { return }
            guard Keychain.save(about, service: Keychain.aboutMe) else {
                self?.notice("Couldn’t save About Me in Keychain.")
                return
            }
            self?.setup.model.setSavedAboutMe(about)
            self?.notice(about.isEmpty ? "About Me cleared" : "About Me saved")
        })
    }

    private func toggleListening() {
        listening.toggle()
        if listening { startListening() } else { voice.stop() }
    }

    private func promptForCommand() {
        let answering = agent.isWaitingForAnswer ? askedQuestion : nil
        if answering == nil { LocalTriage.warmUp() }
        guard let goal = Prompt.ask(
            title: answering == nil ? "Run a command" : "Answer potato",
            message: answering ?? "potato will do this on your screen. Touch the mouse or keyboard to stop it.",
            symbol: answering == nil ? "sparkles" : "questionmark.bubble",
            placeholder: answering == nil ? "Open a new tab and search for the weather" : "Your answer",
            confirm: answering == nil ? "Run" : "Send"
        ), !goal.isEmpty else { return }
        NSApp.hide(nil)
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            run(.text(goal))
        }
    }

}

final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}
