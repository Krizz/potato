import AppKit
import Observation
import SwiftUI

/// First-run setup: permissions with live status, the model key checked as it's pasted, a live push-to-talk test,
/// and optional extras. Settings write straight to the same UserDefaults and keychain items the app reads.
@MainActor
@Observable
final class SetupModel {
    enum Step: Int, CaseIterable { case welcome, permissions, model, voice, tryIt, extras, done }

    enum Check: Equatable {
        case idle, checking
        case good(String)
        case bad(String)
    }

    enum Trial: Equatable {
        case idle, keyDetected, running(Int), done, retry(String)
    }

    var step: Step {
        didSet {
            if step != .permissions { waitingForGrant = nil }
            if step != .tryIt { trial = .idle }
            UserDefaults.standard.set(step.rawValue, forKey: "setupStep")
        }
    }
    var granted: [Permission: Bool] = [:]
    let connection: ModelConnection
    var openRouterKey = ""
    var openRouterCheck: Check = .idle
    private(set) var trial: Trial = .idle
    private(set) var keySuffix: [VoiceProvider: String] = [:]
    var appleScript = UserDefaults.standard.bool(forKey: "appleScript") {
        didSet { UserDefaults.standard.set(appleScript, forKey: "appleScript") }
    }
    var aboutMe = ""
    private var savedAboutMe: String?
    var moveError: String?
    let claudeInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
    var finish: () -> Void = {}
    var bringToFront: () -> Void = {}
    var permissionFinished: () -> Void = {}
    var waitingForGrant: Permission?
    private var screenRecordingRequested = false
    private(set) var requesting: Permission?

    let phone: Phone
    let location: LocationSharing
    var showPhonePairing = false
    var relayAddress = "" {
        didSet { relayError = nil }
    }
    var relayURL: URL? { RemotePairing.relayURL(relayAddress) }
    private(set) var relayError: String?
    var applyRelay: (URL?) -> Bool = { _ in true }
    var showRemotePairing: () -> Void = {}
    private let openRouter = OpenRouterSignIn()

    init(phone: Phone, connection: ModelConnection, location: LocationSharing) {
        self.connection = connection
        self.phone = phone
        self.location = location
        step = Step(rawValue: UserDefaults.standard.integer(forKey: "setupStep")) ?? .welcome
    }

    var permissionsReady: Bool { Permission.allCases.allSatisfy { granted[$0] == true } }

    func saveRelay() -> Bool {
        let url = relayURL
        guard url != nil || relayAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            relayError = "Use an HTTPS address without a path, credentials or pairing code."
            return false
        }
        guard applyRelay(url) else {
            relayError = "Couldn’t remove the old pairing from Keychain."
            return false
        }
        relayAddress = url?.absoluteString ?? ""
        return true
    }

    func setSavedAboutMe(_ value: String) {
        savedAboutMe = value
        aboutMe = value
    }

    func loadAboutMe() {
        if savedAboutMe == nil { setSavedAboutMe(Keychain.read(Keychain.aboutMe) ?? "") }
    }

    func loadKeySuffix(for provider: VoiceProvider) {
        guard let service = provider.service, keySuffix[provider] == nil else { return }
        keySuffix[provider] = Keychain.read(service).map { String($0.suffix(4)) }
    }

    func saveKey(_ key: String, for provider: VoiceProvider) -> Bool {
        guard let service = provider.service, Keychain.save(key, service: service) else { return false }
        keySuffix[provider] = key.isEmpty ? nil : String(key.suffix(4))
        connection.keyChanged(for: provider)
        return true
    }

    var modelReady: Bool {
        switch connection.provider {
        case .openAI: keySuffix[.openAI] != nil || connection.hasAPIKey
        case .openRouter: connection.hasAPIKey
        }
    }

    /// Started from Downloads or straight from the disk image rather than the Applications folder.
    var outsideApplications: Bool { !Bundle.main.bundlePath.hasPrefix("/Applications/") }

    func offersSettings(for permission: Permission) -> Bool {
        permission == .screenRecording && screenRecordingRequested
    }

    func requestPermission(_ permission: Permission, retry: Bool = false) async {
        guard requesting == nil, !permission.isGranted else { return }
        requesting = permission
        defer { requesting = nil }
        if offersSettings(for: permission) && !retry {
            if permission.openSettings() { requested(permission, result: .openedSettings) }
        } else {
            requested(permission, result: await permission.request())
        }
        refresh()
    }

    func requested(_ permission: Permission, result: Permission.RequestResult) {
        if result == .awaitingScreenAccess { screenRecordingRequested = true }
        guard step == .permissions else { return }
        waitingForGrant = result == .finished ? nil : permission
        if result == .finished { permissionFinished() }
    }

    func refresh(isGranted: @MainActor (Permission) -> Bool = { $0.isGranted }) {
        for permission in Permission.allCases { granted[permission] = isGranted(permission) }
        if let waitingForGrant, granted[waitingForGrant] == true {
            self.waitingForGrant = nil
            permissionFinished()
        }
    }

    func signInWithOpenRouter() {
        openRouterCheck = .checking
        Task {
            do {
                openRouterKey = try await openRouter.signIn()
                bringToFront()
                checkOpenRouterKey()
            } catch is CancellationError {
                openRouterCheck = .bad("Sign-in was cancelled or timed out.")
            } catch {
                bringToFront()
                openRouterCheck = .bad(error.localizedDescription)
            }
        }
    }

    func checkOpenRouterKey() {
        let key = openRouterKey.filter { !$0.isWhitespace }
        guard !key.isEmpty else {
            openRouterCheck = .bad("Paste a key first.")
            return
        }
        openRouterCheck = .checking
        Task {
            let (status, _) = await Self.get("https://openrouter.ai/api/v1/key", bearer: key)
            switch status {
            case 200:
                guard Keychain.save(key) else {
                    openRouterCheck = .bad("Couldn’t save the key in Keychain.")
                    return
                }
                openRouterKey = key
                let (_, credits) = await Self.get("https://openrouter.ai/api/v1/credits", bearer: key)
                let data = credits["data"] as? [String: Any]
                if let total = data?["total_credits"] as? Double, let used = data?["total_usage"] as? Double {
                    openRouterCheck = .good(String(format: "Key works · $%.2f credit left", total - used))
                } else {
                    openRouterCheck = .good("Key works")
                }
            case 401, 403: openRouterCheck = .bad("OpenRouter rejected this key.")
            case 0: openRouterCheck = .bad("Couldn't reach OpenRouter. Check your connection.")
            default: openRouterCheck = .bad("OpenRouter answered with HTTP \(status).")
            }
        }
    }

    private static func get(_ address: String, bearer: String) async -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: address)!)
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.providerAPI.data(for: request) else { return (0, [:]) }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }

    func moveToApplications() {
        let source = URL(fileURLWithPath: Bundle.main.bundlePath)
        let target = URL(fileURLWithPath: "/Applications/potato.app")
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.trashItem(at: target, resultingItemURL: nil)
            }
            try FileManager.default.copyItem(at: source, to: target)
            // A copy left in Downloads would keep being found by Spotlight; the disk image is read-only, so leave that.
            if !source.path.hasPrefix("/Volumes/") {
                try? FileManager.default.trashItem(at: source, resultingItemURL: nil)
            }
            Permission.relaunch(at: target.path)
        } catch {
            moveError = "Couldn't move it: \(error.localizedDescription) Drag potato into Applications instead."
        }
    }

    func noteTalkKey() {
        if step == .tryIt { trial = .keyDetected }
    }

    func startTrial(runID: Int) {
        if trial == .keyDetected { trial = .running(runID) }
    }

    func finishTrial(runID: Int, message: String?) {
        guard trial == .running(runID) else { return }
        if let message {
            if Agent.isIgnored(message) {
                trial = .retry("I didn’t catch that. Hold right ⌥ and try again.")
            } else if Agent.isFailure(message) {
                trial = .retry(Agent.displayText(message))
            } else {
                trial = .done
            }
        } else {
            trial = .retry("Command stopped. Hold right ⌥ to try again.")
        }
        bringToFront()
    }

    func resetTrial() { trial = .idle }

    func complete() {
        if let savedAboutMe, aboutMe != savedAboutMe {
            let value = aboutMe.trimmingCharacters(in: .whitespacesAndNewlines)
            if Keychain.save(value, service: Keychain.aboutMe) { setSavedAboutMe(value) }
        }
        step = .welcome
        UserDefaults.standard.removeObject(forKey: "setupStep")
        finish()
    }
}

/// The setup window; it keeps polling while visible and handles copy/paste for its text fields.
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    let model: SetupModel
    private var window: NSPanel?
    private var timer: Timer?
    private var keyMonitor: Any?
    private var activationObserver: Any?
    private var displacedByPrompt = false
    private var frontmost: NSRunningApplication?
    private var returnToSetup: Task<Void, Never>?

    init(phone: Phone, connection: ModelConnection, location: LocationSharing) {
        model = SetupModel(phone: phone, connection: connection, location: location)
        super.init()
        model.finish = { [weak self] in self?.close() }
        model.bringToFront = { [weak self] in self?.show() }
        model.permissionFinished = { [weak self] in self?.restoreAfterPrompt() }
    }

    var isVisible: Bool { window?.isVisible == true }
    var isKey: Bool { window?.isKeyWindow == true }

    func show(at step: SetupModel.Step? = nil) {
        if let step { model.step = step }
        if window == nil {
            // A menu-bar app may be refused activation after another app opens.
            let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.hidesOnDeactivate = false
            window.contentViewController = NSHostingController(rootView: SetupView(model: model))
            window.titlebarAppearsTransparent = true
            window.title = "potato Setup"
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 580, height: 600))
            window.center()
            self.window = window
        }
        model.refresh()
        bringForward()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible || self.model.waitingForGrant != nil else { return }
                self.model.refresh()
            }
        }
        if activationObserver == nil {
            frontmost = NSWorkspace.shared.frontmostApplication
            // Some prompts, like Local Network, have no completion callback.
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { self?.activated(app) }
            }
        }
        if keyMonitor == nil {
            // Accessory apps have no Edit menu, so ⌘V and friends never reach SwiftUI text fields on their own.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let window = self?.window, window.isKeyWindow || window.attachedSheet?.isKeyWindow == true,
                      editShortcut(event, from: nil) else { return event }
                return nil
            }
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.resetTrial()
        stopWatching()
    }

    private func bringForward() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    private func restoreAfterPrompt() {
        returnToSetup?.cancel()
        let step = model.step
        returnToSetup = Task { [weak self] in
            // macOS can restore the previous app just after the permission callback.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self, self.timer != nil, self.model.step == step,
                  self.model.waitingForGrant == nil, !self.model.location.requestingPermission else { return }
            self.bringForward()
        }
    }

    private func activated(_ app: NSRunningApplication?) {
        defer { frontmost = app }
        guard isVisible, let app, model.step != .permissions else {
            displacedByPrompt = false
            return
        }
        if app == .current {
            displacedByPrompt = false
        } else if Self.isSystemPrompt(app) {
            if frontmost == .current { displacedByPrompt = true }
        } else if displacedByPrompt, app.activationPolicy == .regular {
            displacedByPrompt = false
            if app.bundleIdentifier != "com.apple.systempreferences" { restoreAfterPrompt() }
        }
    }

    /// Apple's background agents host permission prompts; launchers like Spotlight or Raycast are left alone.
    private static func isSystemPrompt(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy != .regular, let id = app.bundleIdentifier else { return false }
        return id.hasPrefix("com.apple.") && id != "com.apple.Spotlight"
    }

    private func stopWatching() {
        returnToSetup?.cancel()
        returnToSetup = nil
        model.waitingForGrant = nil
        timer?.invalidate()
        timer = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        displacedByPrompt = false
    }
}

// MARK: Views

private struct SetupView: View {
    @Bindable var model: SetupModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(SetupModel.Step.allCases, id: \.self) { step in
                    Capsule()
                        .fill(step.rawValue <= model.step.rawValue ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(width: step == model.step ? 22 : 8, height: 6)
                }
            }
            .padding(.top, 36)
            .animation(.easeInOut(duration: 0.25), value: model.step)

            Group {
                switch model.step {
                case .welcome: WelcomeStep(model: model)
                case .permissions: PermissionsStep(model: model)
                case .model: ModelStep(model: model)
                case .voice: VoiceStep(model: model)
                case .tryIt: TryStep(model: model)
                case .extras: ExtrasStep(model: model)
                case .done: DoneStep(model: model)
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack(spacing: 18) {
                Spacer()
                if let previous = SetupModel.Step(rawValue: model.step.rawValue - 1) {
                    Button("Back") { model.step = previous }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
                if let next = SetupModel.Step(rawValue: model.step.rawValue + 1) {
                    if model.step == .voice, model.connection.pendingVoice != nil {
                        Button("Continue without conversations") {
                            model.connection.selectVoice(.off)
                            model.step = next
                        }
                    } else {
                        Button {
                            if model.step == .extras && !model.saveRelay() { return }
                            model.step = next
                        } label: {
                            Text("Continue").frame(minWidth: 76)
                        }
                            .disabled(model.step == .model && model.connection.provider != .openRouter && !model.modelReady)
                            .keyboardShortcut(.defaultAction)
                    }
                } else {
                    Button(action: model.complete) {
                        Text("Finish").frame(minWidth: 76)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 36)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
        .frame(width: 580, height: 600)
        .sheet(isPresented: $model.showPhonePairing) {
            PhonePairingView(phone: model.phone)
        }
        .onChange(of: model.phone.enabled) {
            if !model.phone.enabled { model.showPhonePairing = false }
        }
    }
}

private struct Heading: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title.bold())
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 6)
    }
}

private struct Bullet: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(.tint).frame(width: 22)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CheckLine: View {
    let check: SetupModel.Check

    var body: some View {
        switch check {
        case .idle: EmptyView()
        case .checking: HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
        case let .good(text): Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case let .bad(text): Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

private struct Callout: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct WelcomeStep: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Heading(title: "Welcome to potato",
                    detail: "potato does things on your Mac, and on your Android phone if you like, when you ask by voice or text.")
            Bullet(icon: "option", text: "Hold right ⌥ and say what you want. Tap it to stop.")
            Bullet(icon: "hand.raised", text: "Touch the mouse or keyboard and potato stops immediately.")
            Bullet(icon: "lock", text: "Screenshots and what you say go to the AI model you choose. Your keys stay in this Mac's keychain.")
            if model.outsideApplications {
                VStack(alignment: .leading, spacing: 8) {
                    Callout(icon: "folder", text: "potato isn't in your Applications folder yet. Move it there so it stays put and keeps its permissions.")
                    Button("Move to Applications") { model.moveToApplications() }
                    if let error = model.moveError { Text(error).font(.callout).foregroundStyle(.orange) }
                }
                .padding(.top, 4)
            }
        }
    }
}

private struct PermissionsStep: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Heading(title: "Allow access",
                    detail: "Click Allow for each permission. If System Settings opens, turn on potato there.")
            row(.screenRecording, icon: "rectangle.dashed.badge.record", name: "Screen Recording", why: "Lets potato see your screen.")
            if model.offersSettings(for: .screenRecording) && model.granted[.screenRecording] != true {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("No Screen Recording prompt?")
                        Button("Try again") { Task { await model.requestPermission(.screenRecording, retry: true) } }
                            .controlSize(.small)
                    }
                    HStack {
                        Text("Already switched it on?")
                        Button("Relaunch potato") { Permission.relaunch() }.controlSize(.small)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.leading, 40)
            }
            row(.accessibility, icon: "accessibility", name: "Accessibility", why: "Lets potato click and type for you.")
            row(.microphone, icon: "mic", name: "Microphone", why: "Hold right ⌥ to talk. Continuous listening is off by default.")
            if model.permissionsReady {
                Label("All set.", systemImage: "checkmark.seal.fill").foregroundStyle(.green).padding(.top, 6)
            }
        }
    }

    private func row(_ permission: Permission, icon: String, name: String, why: String) -> some View {
        PermissionRow(model: model, permission: permission, icon: icon, name: name, why: why)
    }
}

/// The whole card is clickable: it opens the permission's System Settings page, or asks for it when it's off.
private struct PermissionRow: View {
    let model: SetupModel
    let permission: Permission
    private var granted: Bool { model.granted[permission] == true }
    private var showSettings: Bool { model.offersSettings(for: permission) }
    let icon: String
    let name: String
    let why: String
    @State private var hovering = false

    var body: some View {
        Button {
            if granted {
                permission.openSettings()
            } else {
                Task { await model.requestPermission(permission) }
            }
        } label: {
            card
        }
        .buttonStyle(.plain)
        .disabled(model.requesting != nil)
        .help(granted || showSettings ? "Open in System Settings" : "")
    }

    private var card: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(why).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.requesting == permission {
                ProgressView().controlSize(.small)
            } else if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            } else {
                Text(showSettings ? "Open Settings…" : "Allow…")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .background(.quaternary.opacity(hovering ? 0.9 : 0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

private struct ModelStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        @Bindable var connection = model.connection
        VStack(alignment: .leading, spacing: 16) {
            Heading(title: "Connect a model", detail: "Choose the AI that reads your screen and controls your computer.")
            Picker("Connection", selection: $connection.provider) {
                ForEach(ModelConnection.Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.large)
            ScrollView {
                switch connection.provider {
                case .openAI: OpenAIPane(model: model)
                case .openRouter: openRouterPane
                }
            }
        }
    }

    private var openRouterPane: some View {
        @Bindable var connection = model.connection
        return VStack(alignment: .leading, spacing: 12) {
            Text("Sign in to create a key for potato and set a spending limit on OpenRouter.")
                .foregroundStyle(.secondary)
            Button { model.signInWithOpenRouter() } label: {
                Label("Sign in with OpenRouter", systemImage: "person.crop.circle.badge.checkmark")
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            Text("Or use a key from [your OpenRouter keys](https://openrouter.ai/keys):")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.top, 4)
            KeyField(placeholder: "sk-or-v1-…", key: $model.openRouterKey, check: model.openRouterCheck, submit: model.checkOpenRouterKey)
            Text("Model").font(.headline).padding(.top, 8)
            Picker("Model", selection: $connection.openRouterModel) {
                ForEach(ModelConnection.OpenRouterModel.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            Text("Spoken commands go to the selected model as audio along with screenshots and task details.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear {
            guard model.openRouterCheck == .idle else { return }
            if model.openRouterKey.isEmpty { model.openRouterKey = Keychain.read() ?? "" }
            if !model.openRouterKey.isEmpty { model.checkOpenRouterKey() }
        }
    }
}

private struct OpenAIPane: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect directly with an [OpenAI API key](https://platform.openai.com/api-keys). API usage is billed separately from your ChatGPT plan.")
                .foregroundStyle(.secondary)
            ProviderKeyForm(model: model, provider: .openAI, forVoice: false)
            Divider()
            Label(OpenAIAPI.modelName, systemImage: "waveform").font(.headline)
            Text("Hold right ⌥ to speak and release to send. Tap to stop a task.")
            Text("potato sends spoken commands as audio, along with screenshots and task details, directly to OpenAI. Your key is stored in Keychain.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct VoiceStep: View {
    let model: SetupModel

    var body: some View {
        let choice = model.connection.voiceChoice
        VStack(alignment: .leading, spacing: 12) {
            Heading(title: "Voice conversations", detail: "You can already hold right ⌥ to give commands. Choose an optional assistant to talk back and forth.")
            VStack(spacing: 6) {
                option(.off, "text.bubble", "Give spoken commands and get results on screen.")
                option(.openAI, "waveform", "Talk with GPT-Live 1.2 using your OpenAI API key.")
                option(.elevenLabs, "person.wave.2", "Use your ElevenLabs agent and its chosen voice.")
            }
            if choice == .off {
                Label("You can turn this on later in the Voice Assistant menu.", systemImage: "menubar.rectangle")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if choice == .openAI {
                            Text("Connect an [OpenAI API key](https://platform.openai.com/api-keys). If you use OpenAI for computer control, both features share this key.")
                        } else {
                            Text("Create an agent named **potato** in [ElevenLabs](https://elevenlabs.io/app/agents), then connect your [API key](https://elevenlabs.io/app/developers/api-keys).")
                            Text("For Mac control, add [client tools](https://elevenlabs.io/docs/eleven-agents/customization/tools/client-tools) named `run_task` (required text field `task`), `task_status` and `stop_task`. Enable **Wait for response**.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ProviderKeyForm(model: model, provider: choice, forVoice: true).id(choice)
                        Text("Double-tap right ⌥ to start a conversation. Tap once to end it. \(choice.rawValue) receives microphone audio and task updates during a call. Voice usage may cost extra.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func option(_ provider: VoiceProvider, _ icon: String, _ detail: String) -> some View {
        let selected = model.connection.voiceChoice == provider
        return Button { model.connection.selectVoice(provider) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).frame(width: 28).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.rawValue).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
            }
            .padding(11)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ProviderKeyForm: View {
    let model: SetupModel
    let provider: VoiceProvider
    let forVoice: Bool
    @State private var draft = ""
    @State private var editing = false
    @State private var availableModels: Set<String>?
    @State private var check: SetupModel.Check = .idle
    @State private var pending: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let suffix = model.keySuffix[provider], !editing {
                HStack {
                    Label("Saved in Keychain · …\(suffix)", systemImage: "lock.fill")
                    Spacer()
                    Button("Change") { editing = true; check = .idle; availableModels = nil }
                    Button("Forget") {
                        if model.saveKey("", for: provider) {
                            availableModels = nil
                            check = .idle
                        } else { check = .bad("Couldn’t remove the key from Keychain.") }
                    }
                }
            } else {
                HStack {
                    SecureField("\(provider.rawValue) API key", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .disabled(check == .checking)
                        .onSubmit(connect)
                    Button("Check and save", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.isEmpty || check == .checking)
                    if editing || check == .checking {
                        Button("Cancel") { reset() }
                    }
                }.controlSize(.large)
            }
            if check != .idle { CheckLine(check: check) }
            if let availableModels, !availableModels.contains(forVoice ? OpenAILive.model : OpenAIAPI.model) {
                Label("Your project didn’t list this model. Check API access.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.loadKeySuffix(for: provider) }
        .onDisappear { reset() }
    }

    private func reset() {
        pending?.cancel()
        pending = nil
        draft = ""
        editing = false
        check = .idle
    }

    private func connect() {
        guard check != .checking else { return }
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard provider != .openAI || OpenAIAPI.validKey(key) else {
            check = .bad("Enter an OpenAI API key starting with sk-.")
            return
        }
        guard provider != .elevenLabs || !key.hasPrefix("sk-") else {
            check = .bad("That looks like an OpenAI or OpenRouter key. Use your ElevenLabs key.")
            return
        }
        check = .checking
        pending = Task {
            do {
                if provider == .openAI {
                    availableModels = try await OpenAIAPI.models(key: key)
                } else {
                    _ = try await VoiceAssistant.agentID(apiKey: key, refresh: true)
                }
                guard !Task.isCancelled,
                      forVoice ? model.connection.voiceChoice == provider : model.connection.provider == .openAI else { return }
                guard model.saveKey(key, for: provider) else {
                    check = .bad("Couldn’t save the key in Keychain.")
                    return
                }
                draft = ""
                editing = false
                check = .good("Key verified")
            } catch {
                if !Task.isCancelled { check = .bad(error.localizedDescription) }
            }
        }
    }
}

private struct TryStep: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading(title: "Try it", detail: "Hold right ⌥, say “open Safari”, then let go.")
            HStack(spacing: 10) {
                Text("right ⌥")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(.secondary.opacity(0.4)))
                Image(systemName: "waveform").foregroundStyle(.tint)
            }
            progress(model.trial != .idle, "Right ⌥ detected")
            progress(model.trial != .idle && model.trial != .keyDetected, "Heard you")
            switch model.trial {
            case .idle, .keyDetected: progress(false, "Done")
            case .running:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Working…")
                }
            case .done: progress(true, "Done")
            case .retry(let reason):
                Label(reason, systemImage: "arrow.clockwise").foregroundStyle(.orange).lineLimit(2)
            }
            if model.claudeInstalled, model.trial == .idle {
                Callout(icon: "exclamationmark.triangle",
                        text: "Claude can also use right ⌥. If Claude opens too, change its shortcut in Claude › Settings (⌘,) so only potato reacts.")
            }
            if model.connection.voiceProvider != .off {
                Bullet(icon: "waveform", text: "Double-tap right ⌥ to talk with \(model.connection.voiceProvider.rawValue). Tap once to end the conversation.")
            }
            Bullet(icon: "hand.tap", text: "During a task, tap right ⌥ to stop it.")
            Text("Prefer typing? Use Run Command… in the menu bar.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func progress(_ done: Bool, _ text: String) -> some View {
        Label(text, systemImage: done ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(done ? .green : .secondary)
            .animation(.easeInOut, value: done)
    }
}

private struct ExtrasStep: View {
    @Bindable var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading(title: "Extras", detail: "All optional. You can change these later in Setup.")
            Form {
                Section {
                    OptionLabel(icon: "person.text.rectangle", title: "About me",
                                detail: "What potato should know about you, like your name for forms or which app you order food with. Sent with every task.")
                    TextField("About me", text: $model.aboutMe, prompt: Text("Name, phone, address…"), axis: .vertical)
                        .onAppear { model.loadAboutMe() }
                        .lineLimit(3...6)
                        .labelsHidden()
                }
                Section {
                    @Bindable var phone = model.phone
                    Toggle(isOn: $phone.enabled) {
                        OptionLabel(icon: "smartphone", title: "Android phone", detail: phoneDetail)
                    }
                    if phone.enabled, phone.connection != .missingADB {
                        Button {
                            model.showPhonePairing = true
                        } label: {
                            Label("Connect over Wi-Fi…", systemImage: "wifi")
                        }
                    }
                    Toggle(isOn: Binding(get: { model.location.enabled }, set: model.location.setEnabled)) {
                        OptionLabel(icon: "location", title: LocationSharing.title, detail: LocationSharing.detail)
                    }
                    .onChange(of: model.location.requestingPermission) {
                        if !model.location.requestingPermission { model.permissionFinished() }
                    }
                    if model.location.blocked {
                        Button("Open Location Services…") { model.location.openSettings() }
                    }
                    Toggle(isOn: $model.appleScript) {
                        OptionLabel(icon: "applescript", title: "AppleScript automation",
                                    detail: "Faster in apps like Safari and Mail, but scripts run unseen, so touching the Mac can't stop them.")
                    }
                }
                .toggleStyle(.switch)
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        OptionLabel(icon: "network", title: "iPhone relay",
                                    detail: "Use a trusted HTTPS relay. Changing or clearing it unpairs your iPhone.")
                        HStack {
                            TextField("iPhone relay address", text: $model.relayAddress, prompt: Text("https://relay.example.com"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            if model.relayURL != nil {
                                Button("Pair iPhone…") {
                                    if model.saveRelay() { model.showRemotePairing() }
                                }
                            }
                        }
                        if let error = model.relayError {
                            Text(error).font(.callout).foregroundStyle(.orange)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, -20)
        }
    }

    private var phoneDetail: String {
        guard model.phone.enabled else { return "Let potato tap and type on your phone over USB or Wi-Fi." }
        if model.phone.connection == .disconnected {
            return "No phone connected. Connect over Wi-Fi below or plug in and allow USB debugging."
        }
        return model.phone.status
    }
}

private struct OptionLabel: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A saved key is one row (status, shortened key, Change) that keeps its height while it's checked;
/// the editable field shows only while typing a key or after a rejected one.
private struct KeyField: View {
    let placeholder: String
    @Binding var key: String
    let check: SetupModel.Check
    let submit: () -> Void
    @State private var editing: Bool

    init(placeholder: String, key: Binding<String>, check: SetupModel.Check, submit: @escaping () -> Void) {
        self.placeholder = placeholder
        _key = key
        self.check = check
        self.submit = submit
        _editing = State(initialValue: key.wrappedValue.isEmpty)
    }

    var body: some View {
        Group {
            if showsSaved {
                HStack {
                    CheckLine(check: check)
                    Spacer()
                    Text("…\(key.suffix(4))")
                        .font(.callout.monospaced()).foregroundStyle(.secondary)
                    Button("Change") { editing = true }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SecureField(placeholder, text: $key)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .labelsHidden()
                            .onSubmit(done)
                        Button("Check", action: done)
                    }
                    if check == .checking || isBad { CheckLine(check: check) }
                }
            }
        }
        .onChange(of: check) { if case .good = check { editing = false } }
    }

    private var isBad: Bool {
        if case .bad = check { true } else { false }
    }

    private var showsSaved: Bool { !key.isEmpty && !editing && !isBad }

    private func done() {
        editing = false
        submit()
    }
}

private struct DoneStep: View {
    let model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 38)).foregroundStyle(.green)
            Heading(title: "You're set", detail: "potato lives in the menu bar. Here's all you need:")
            Bullet(icon: "option", text: "Hold right ⌥ to talk. Let go to send.")
            Bullet(icon: "hand.tap", text: model.connection.voiceProvider == .off
                   ? "Tap right ⌥ to stop a task."
                   : "Double-tap right ⌥ to start the voice assistant. Tap once to stop a task or conversation.")
            Bullet(icon: "hand.raised", text: "Touch the mouse or keyboard to stop potato at any time.")
            Bullet(icon: "menubar.arrow.up.rectangle", text: "The menu bar icon has typed commands, models and Setup… to come back here.")
            if !model.permissionsReady {
                Callout(icon: "exclamationmark.triangle", text: "Some permissions are still off, so potato can't act yet. Go Back to Allow access.")
            } else if !model.modelReady {
                Callout(icon: "exclamationmark.triangle", text: "Go back to Connect a model to finish setting up your connection.")
            }
        }
    }
}
