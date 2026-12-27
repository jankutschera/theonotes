// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Observation
import SwiftUI
import TheoNotesCore
import UserNotifications

/// Holds the model of AI access for one library, made when it is first needed. In a build without the feature nothing here
/// is ever made: the settings do not show it, and an approval link finds no host to hand its code to.
@MainActor @Observable
final class AIAccessHost {
    private(set) var model: AIAccessSettingsModel?
    private(set) var scheduler: AIAccessScheduler?
    /// Shown instead of the settings while there is no key on this device, in words for a person.
    private(set) var waiting: String?
    /// An approval link was opened and its window is up.
    var presenting = false

    @ObservationIgnored private let database: AppDatabase
    @ObservationIgnored private let store: NoteStore
    @ObservationIgnored private let infoDictionary: [String: Any]?
    @ObservationIgnored private let notifier: ChangeNotifier?
    @ObservationIgnored private let ownKey: any AIAccessSecretStore
    @ObservationIgnored private let licenceKeys: any AIAccessSecretStore
    /// How this library's own sync stands; the app sets it to the iCloud sync's state, the default is "no sync".
    @ObservationIgnored var gate: any AIAccessSyncGate
    @ObservationIgnored private var watcher: AIAccessSaveWatcher?
    @ObservationIgnored private var modelUsesOwnKey = false
    /// How this library's iCloud sync stands now; the default reads the real sync state and Keychain.
    @ObservationIgnored private let syncSource: @MainActor () -> SyncKeys

    struct SyncKeys {
        var on: Bool
        var accountId: String?
        var seed: (String) throws -> Data?
    }

    /// `infoDictionary` is the build's: tests pass one without the switch to see the hidden state.
    init(database: AppDatabase, store: NoteStore, notifier: ChangeNotifier? = nil, infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
         gate: any AIAccessSyncGate = AIAccessNoSyncGate(),
         ownKey: any AIAccessSecretStore = AIAccessKeychainItem.deviceKey(),
         licenceKeys: any AIAccessSecretStore = AIAccessKeychainItem.subscriptionKey(),
         syncSource: (@MainActor () -> SyncKeys)? = nil) {
        self.database = database; self.store = store; self.notifier = notifier; self.infoDictionary = infoDictionary; self.gate = gate
        self.ownKey = ownKey; self.licenceKeys = licenceKeys
        let seeds = self.seeds
        self.syncSource = syncSource ?? {
            let sync = CloudSyncStore(database: database)
            return SyncKeys(on: (try? sync.backend()) == .cloudkit, accountId: (try? sync.keyState().accountId) ?? nil,
                            seed: { try seeds.seed(accountId: $0) })
        }
    }

    /// Tests and previews bring their own model.
    func use(model: AIAccessSettingsModel) { self.model = model }

    private let seeds = KeychainCloudKeySeedStore(namespace: "ai-access")

    private func resolve() -> AIAccessKeySource.Resolution {
        let sync = syncSource()
        return AIAccessKeySource.resolve(syncOn: sync.on, accountId: sync.accountId, syncSeed: sync.seed, own: ownKey,
                                         featureOn: model?.isOn ?? AIAccessSettingsModel.storedIsOn(db: database))
    }

    private var syncKeyIsHere: Bool {
        let sync = syncSource()
        return sync.on && AIAccessSeedSource.keys(accountId: sync.accountId, seed: sync.seed) != nil
    }

    /// Makes the model when the build offers AI access and this device has a key: the one iCloud sync shares, or its own
    /// (a Mac without sync makes one when the settings are first opened). An existing model is refreshed, so opening the
    /// settings always reads the service again. `refresh` is false for the scheduler's runs: they must not contact the
    /// service on their own.
    func prepare(refresh: Bool = true) async {
        guard AIAccessAvailability.isAvailable(infoDictionary: infoDictionary) else { return }
        if let model {
            // Made with the own key while AI access is off, and the sync key is here now (sync turned on while the app runs).
            if modelUsesOwnKey, !model.isOn, syncKeyIsHere { drop() } else {
                if refresh { await model.refresh() }
                return
            }
        }
        let resolution = resolve()
        switch resolution {
        case .waitingForSync:
            waiting = "Waiting for iCloud sync to bring the key of your other devices. This can take a minute."
            return
        case .unavailable:
            waiting = "The Keychain of this Mac is not available."
            return
        case .keys(let keys, let own):
            waiting = nil
            modelUsesOwnKey = own
            let service = AIAccessHTTPTransport(baseURL: AIAccessAvailability.baseURL(), keys: keys)
            let made = AIAccessSettingsModel(db: database, store: store, service: service, keys: keys, licenceKeys: licenceKeys, gate: gate)
            made.onEnded = { Self.tellThatItEnded() }
            made.onTurnedOff = { [weak self] in self?.turnedOff() }
            made.onTurnedOn = { [weak self] in self?.startWatcher() }
            model = made
            scheduler = AIAccessScheduler(available: true, isOn: { made.isOn }, gate: gate, work: made)
            if made.isOn { startWatcher() }
            if refresh { await made.refresh() }
        }
    }

    /// The save watcher costs a query over the library after every save: it runs only while AI access is on.
    private func startWatcher() {
        guard watcher == nil, let scheduler else { return }
        watcher = AIAccessSaveWatcher(db: database, notifier: notifier) { Task { @MainActor in scheduler.noteSaved() } }
    }

    private func drop() {
        watcher?.stop(); watcher = nil; scheduler = nil; model = nil
    }

    /// A device that uses its own key stays on it until AI access is turned off. If iCloud sync's key is here by then, the
    /// own key is let go, so the next turn-on uses the sync key. Without it the own key stays: a new one would be a new account.
    private func turnedOff() {
        if syncKeyIsHere { try? ownKey.remove() }
        drop()
        Task { await prepare() }
    }

    /// One notification when the subscription first ends, only where the app may already show notifications.
    private static func tellThatItEnded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "AI access has ended"
            content.body = "Your subscription has ended. The copy of your notes on our server will be deleted."
            center.add(UNNotificationRequest(identifier: "ai-access-ended", content: content, trigger: nil))
        }
    }

    /// Launch, foreground or background refresh. A build without the feature does nothing; neither does a Mac with AI access
    /// off (no key, no model, no watcher, no request) or one without the key.
    @discardableResult func trigger(_ reason: AIAccessScheduler.Trigger) async -> Bool {
        guard AIAccessAvailability.isAvailable(infoDictionary: infoDictionary) else { return false }
        guard model?.isOn ?? AIAccessSettingsModel.storedIsOn(db: database) else { return false }
        await prepare(refresh: false)
        return await scheduler?.trigger(reason) ?? false
    }

    /// A `theonotes://ai-approve` link: ignored in a build without the feature.
    func receive(_ url: URL) -> Bool {
        guard let code = AIAccessAvailability.approvalCode(from: url, infoDictionary: infoDictionary) else { return false }
        presenting = true
        Task {
            await prepare()
            model?.beginApproval(code: code)
        }
        return true
    }
}

enum AIAccessControl {
    static let toggle = "ai-access-toggle"
    static let save = "ai-access-save-choice"
    static let turnOff = "ai-access-turn-off"
    static let changeKey = "ai-access-change-key"
    static let cancelKeyChange = "ai-access-cancel-key-change"
    static let approve = "ai-access-approve"
    static let cancel = "ai-access-cancel"
    static let number = "ai-access-number"
    static let code = "ai-access-code"
    static let enterKey = "ai-access-enter-key"
    static let keyField = "ai-access-key-field"
    static let useKey = "ai-access-use-key"
    static let useStoredKey = "ai-access-use-stored-key"
}

enum AIAccessLinks {
    static let learnMore = URL(string: "https://theonotes.app/ai/")!
    static let manage = URL(string: "https://theonotes.app/plus/manage/")!
}

/// Says a change aloud to a screen reader without moving its focus; `post` is replaced by tests.
@MainActor
enum AIAccessAnnouncer {
    static var post: (String) -> Void = { text in
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    static func announce(_ text: String) { post(text) }
}

/// A warning or an error: the text in the normal colour (orange text on a light window is too faint to read), only the
/// symbol in orange, and the text is announced when it appears or changes.
struct AIAccessNotice: View {
    let text: String
    var symbol = "exclamationmark.triangle"
    var font: Font?

    var body: some View {
        Label { Text(text).font(font) } icon: { Image(systemName: symbol).foregroundStyle(.orange) }
            .onAppear { AIAccessAnnouncer.announce(text) }
            .onChange(of: text) { _, new in AIAccessAnnouncer.announce(new) }
    }
}

/// The field for pasting a subscription key. The key goes to the service and into the Keychain, nowhere else.
struct AIAccessKeySheet: View {
    let model: AIAccessSettingsModel
    @Binding var text: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter subscription key").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Paste the key from your email. Spaces and line breaks do no harm.").foregroundStyle(.secondary)
            TextField("Subscription key", text: $text, axis: .vertical)
                .lineLimit(3...6)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityLabel("Subscription key")
                .accessibilityIdentifier(AIAccessControl.keyField)
            if let problem = model.keyProblem { AIAccessNotice(text: problem) }
            HStack {
                if model.busy { ProgressView().controlSize(.small).accessibilityLabel("Checking the key") }
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("Use Key") {
                    Task { await model.enterKey(text); if model.keyProblem == nil { text = ""; close() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || AIAccessSettingsModel.cleanKey(text).isEmpty)
                .accessibilityIdentifier(AIAccessControl.useKey)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

// MARK: Settings

/// The sections of AI access, for the Form of Automation (Mac) or of its own page (iPhone, iPad).
struct AIAccessSettingsSections: View {
    let host: AIAccessHost
    @State private var onlyTags = ""
    @State private var excludeTags = ""
    @State private var sharesAll = false
    @State private var confirmingTurnOff = false
    @State private var confirmingKeyChange = false
    @State private var enteringKey = false
    @State private var pastedKey = ""

    var body: some View {
        Group {
            if let model = host.model { content(model) } else if let waiting = host.waiting {
                Section("AI access from anywhere") {
                    Text(waiting).foregroundStyle(.secondary)
                }
            }
        }
        .task {
            await host.prepare()
            if let model = host.model { load(model) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await host.model?.refreshConnections() }
        }
    }

    /// The subscription: the requirement and the key field, or its state and a link to manage it.
    @ViewBuilder private func subscription(_ model: AIAccessSettingsModel) -> some View {
        if let line = model.subscriptionLine {
            Label(line, systemImage: model.isEntitled ? "checkmark.seal" : "exclamationmark.circle").foregroundStyle(.secondary)
        } else if let requirement = model.requirement {
            Label(requirement, systemImage: "lock").foregroundStyle(.secondary)
        }
        if let note = model.checkNote { Text(note).font(.callout).foregroundStyle(.secondary) }
        if !model.isEntitled {
            if model.canUseStoredKey {
                Button("Use my subscription on this Mac") { Task { await model.useStoredKey() } }
                    .disabled(model.busy)
                    .accessibilityIdentifier(AIAccessControl.useStoredKey)
                Text("It moves here from where you used it before. To use it on several Macs, turn on iCloud sync.")
                    .font(.callout).foregroundStyle(.secondary)
                if let problem = model.keyProblem { AIAccessNotice(text: problem, font: .callout) }
            }
            Button("Enter subscription key") { pastedKey = ""; enteringKey = true }
                .accessibilityIdentifier(AIAccessControl.enterKey)
            if !model.canManageSubscription {
                Link("Learn more", destination: AIAccessLinks.learnMore)
            }
        }
        if model.canManageSubscription { Link("Manage subscription", destination: AIAccessLinks.manage) }
    }

    @ViewBuilder private func content(_ model: AIAccessSettingsModel) -> some View {
        Section {
            Toggle("AI access from anywhere", isOn: Binding(
                get: { model.isOn },
                set: { on in
                    if on { Task { await model.turnOn(); load(model) } } else { confirmingTurnOff = true }
                }))
                .disabled(model.busy || (model.requirement != nil && !model.isOn))
                .accessibilityIdentifier(AIAccessControl.toggle)
            subscription(model)
            if let message = model.message { AIAccessNotice(text: message) }
        } header: {
            Text("AI access from anywhere")
        } footer: {
            Text("""
                Claude and ChatGPT can reach the notes you share, also when your devices are off. An encrypted copy of those \
                notes is kept on our server.
                """)
        }
        .sheet(isPresented: $enteringKey) { AIAccessKeySheet(model: model, text: $pastedKey, close: { enteringKey = false }) }
        .confirmationDialog("Turn off AI access and delete the copy?", isPresented: $confirmingTurnOff, titleVisibility: .visible) {
            Button("Turn Off and Delete Copy", role: .destructive) { Task { await model.turnOff() } }
                .accessibilityIdentifier(AIAccessControl.turnOff)
            Button("Keep On", role: .cancel) {}
        } message: {
            Text("The copy on our server and every connection are deleted at once. Your notes on your devices stay as they are.")
        }

        if model.isOn {
            scopeSection(model)
            connectionsSection(model)
            keySection(model)
        }
    }

    private func load(_ model: AIAccessSettingsModel) {
        sharesAll = model.scope.allNotes
        onlyTags = model.scope.onlyTags.joined(separator: ", ")
        excludeTags = model.scope.excludeTags.joined(separator: ", ")
    }

    private func scopeSection(_ model: AIAccessSettingsModel) -> some View {
        Section {
            Picker("Share", selection: $sharesAll) {
                Text("Only tags I choose").tag(false)
                Text("All notes").tag(true)
            }
            if !sharesAll {
                LabeledContent("Only these tags") {
                    TextField("Only these tags", text: $onlyTags, prompt: Text("work, home/kids")).labelsHidden()
                        .multilineTextAlignment(.trailing).autocorrectionDisabledCompat()
                }
            }
            LabeledContent("Never these tags") {
                TextField("Never these tags", text: $excludeTags, prompt: Text("private")).labelsHidden()
                    .multilineTextAlignment(.trailing).autocorrectionDisabledCompat()
            }
            if model.conflict != nil {
                AIAccessNotice(text: "Changed on another device. The choice above is the one saved there; change it again if you want something else.",
                               symbol: "arrow.triangle.2.circlepath")
            }
            Button("Save Choice") {
                let scope = AIAccessScope(allNotes: sharesAll, onlyTags: AIAccessSettingsModel.tags(from: onlyTags),
                                          excludeTags: AIAccessSettingsModel.tags(from: excludeTags))
                Task { await model.saveScope(scope); load(model) }
            }
            .disabled(model.busy)
            .accessibilityIdentifier(AIAccessControl.save)
            if let notes = model.copyNotes {
                LabeledContent("Shared") {
                    Text(sizeText(notes: notes, bytes: model.copyBytes ?? 0)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if model.tooLarge {
                AIAccessNotice(text: AIAccessSettingsModel.tooLargeText)
            }
        } header: {
            Text("Shared notes")
        } footer: {
            Text("Locked notes and notes in the Trash are never shared. Tags also match the tags nested inside them.")
        }
        .onAppear { load(model) }
    }

    private func sizeText(notes: Int, bytes: Int) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "\(notes) \(notes == 1 ? "note" : "notes"), \(size)"
    }

    private func connectionsSection(_ model: AIAccessSettingsModel) -> some View {
        Section {
            if model.grants.isEmpty {
                Text("No AI app is connected. Start connecting from Claude or ChatGPT; Theo Notes opens when it is time to approve.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.grants, id: \.id) { grant in
                LabeledContent {
                    Button("Disconnect", role: .destructive) { Task { await model.disconnect(grantId: grant.id) } }
                        .accessibilityLabel("Disconnect \(grant.client)")
                } label: {
                    Text(grant.client)
                    Text(grant.lastUsed.map { "Last used " + Date(timeIntervalSince1970: TimeInterval($0)).formatted(.relative(presentation: .named)) } ?? "Not used yet")
                }
            }
        } header: {
            Text("Connections")
        }
    }

    private func keySection(_ model: AIAccessSettingsModel) -> some View {
        Section {
            if model.keyChange == .waiting {
                HStack {
                    ProgressView().accessibilityLabel("Changing the key")
                    Text("Changing the key. This can take up to 3 minutes.")
                        .onAppear { AIAccessAnnouncer.announce("Changing the key. This can take up to 3 minutes.") }
                    Spacer()
                    Button("Cancel") { model.cancelKeyChange() }.accessibilityIdentifier(AIAccessControl.cancelKeyChange)
                }
                .accessibilityElement(children: .contain)
            } else {
                Button("Disconnect All and Change Key", role: .destructive) { confirmingKeyChange = true }
                    .accessibilityIdentifier(AIAccessControl.changeKey)
            }
        } header: {
            Text("Security")
        } footer: {
            Text("Ends every connection and makes a new key. Claude and ChatGPT must be connected again.")
        }
        .confirmationDialog("Disconnect all and change the key?", isPresented: $confirmingKeyChange, titleVisibility: .visible) {
            Button("Disconnect All", role: .destructive) { Task { await model.changeKey() } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private extension View {
    func autocorrectionDisabledCompat() -> some View { autocorrectionDisabled() }
}

// MARK: Approval and number

/// What the sheet or window of an approval link shows, whatever state the app is in when the link arrives.
struct AIAccessApprovalScreen: View {
    let host: AIAccessHost
    let close: () -> Void

    var body: some View {
        Group {
            if let model = host.model, case .none = model.approval, model.message == nil, !model.isOn {
                note("Turn on AI access from anywhere in Settings first, then start connecting again.")
            } else if let model = host.model {
                if case .none = model.approval { note(model.message ?? "Nothing to approve. Start connecting again from Claude or ChatGPT.") }
                else { AIAccessApprovalView(model: model, close: finish) }
            } else if let waiting = host.waiting {
                note(waiting)
            } else {
                ProgressView().padding(40)
            }
        }
        .task { await host.prepare(refresh: false) }
    }

    private func finish() { host.presenting = false; close() }

    private func note(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(text)
            HStack { Spacer(); Button("Done", action: finish).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
        }
        .onAppear { AIAccessAnnouncer.announce(text) }
        .onExitCommand(perform: finish)
        .padding(24)
        .frame(maxWidth: 480)
    }
}

/// The approval sheet and, after Approve, the number screen.
struct AIAccessApprovalView: View {
    let model: AIAccessSettingsModel
    let close: () -> Void
    @State private var write = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.appBecameActive() } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.approval {
            case .none: EmptyView().onAppear(perform: close)
            case .review: review
            case .number(let screen): numberScreen(screen)
            case .connected: result("checkmark.circle", "Connected.", "You can go back to your AI app.")
            case .expired:
                result("clock", "This approval ran out of time.", "Nothing was connected. Start again from Claude or ChatGPT.")
            case .failed(let text): result("exclamationmark.triangle", "Nothing was connected.", text)
            }
        }
        .padding(24)
        // A fixed width and a height that follows the text: the window is sized from this, and text wrapped to more
        // lines than the height allows was cut with "…" on a Retina display.
        .frame(width: 380, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var review: some View {
        guard case .review(let code) = model.approval else { return AnyView(EmptyView()) }
        return AnyView(Group {
            Text("Connect an AI app").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Only continue if you started connecting Claude or ChatGPT yourself, just now.").font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("Approval code").font(.subheadline).foregroundStyle(.secondary)
                Text(code)
                    .font(.system(.title, design: .monospaced).weight(.semibold))
                    .tracking(4)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .textSelection(.enabled)
                    .accessibilityLabel(Self.spoken(code: code))
                    .accessibilityIdentifier(AIAccessControl.code)
                Text("The page in your browser shows the same code. If it is a different one, do not approve.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 6) {
                Text("Allow").font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
                Picker("Allow", selection: $write) {
                    Text("Read notes only").tag(false)
                    Text("Read and add notes").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Text(AIAccessApprovalView.privacyText).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", role: .cancel) { model.cancelApproval(); close() }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier(AIAccessControl.cancel)
                Spacer()
                Button("Approve") { Task { await model.approve(write: write) } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(model.busy)
                    .accessibilityIdentifier(AIAccessControl.approve)
            }
        })
    }

    /// One character at a time, so a screen reader never reads the code or the number as a word or a large number.
    static func spoken(code: String) -> String { code.map(String.init).joined(separator: ", ") }
    static func spoken(number: String) -> String { "Number: " + number.map(String.init).joined(separator: " ") }

    static let privacyText = """
        Our server cannot read the copy it stores. When Claude or ChatGPT asks, it opens your shared notes in memory with a key \
        your AI app sends, answers and keeps nothing. This depends on our server code doing what we say, and you cannot inspect \
        that code, so you have to trust us on it. Claude and ChatGPT see every note they fetch.
        """

    private func numberScreen(_ screen: AIAccessSettingsModel.NumberScreen) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your number").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("\(screen.client), \(screen.redirectHost). Started \(startedText(screen.startedMinutesAgo)). \(screen.write ? "Can read and add notes." : "Can read notes only.")")
                .foregroundStyle(.secondary)
            Text(screen.number)
                .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel(Self.spoken(number: screen.number))
                .accessibilityIdentifier(AIAccessControl.number)
            Text("Type this number into the Theo Notes page in your browser. Never tell it to anyone.").font(.headline)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = screen.secondsLeft(now: context.date)
                Text("Valid for \(left / 60):\(String(format: "%02d", left % 60))").monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityLabel("Valid for \(left / 60) minutes and \(left % 60) seconds")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.cancelApproval(); close() }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier(AIAccessControl.cancel)
            }
        }
        .onAppear { AIAccessAnnouncer.announce("Your number is ready. Type it into the Theo Notes page in your browser.") }
        .task { await model.poll() }
    }

    private func startedText(_ minutes: Int) -> String {
        minutes < 1 ? "less than a minute ago" : minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
    }

    private func result(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: symbol).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { model.cancelApproval(); close() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { AIAccessAnnouncer.announce("\(title) \(text)") }
        .onExitCommand { model.cancelApproval(); close() }
    }
}

/// Lets a main-actor object be read from the closures of `AIAccessICloudGate`, which read it only on the main actor.
struct UncheckedSendable<Value>: @unchecked Sendable { let value: Value }
