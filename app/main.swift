// Claude Accounts — menu bar front end for ~/.claude-accounts/bin/claude-account.
// All changes go through that script, so the terminal, VS Code and this app agree.
// The app never touches login tokens itself: it only reads `claude auth status`
// and asks before anything that could sign an account out.
import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications

let home = FileManager.default.homeDirectoryForCurrentUser.path
let root = home + "/.claude-accounts"
let tool = root + "/bin/claude-account"

// MARK: - Models

struct UsageWindow {
    let percent: Double
    let resetsAt: Date?
    /// The cached figure is from before the window reset, so it is really 0 now.
    var hasReset: Bool { resetsAt.map { $0 < Date() } ?? false }
    var current: Double { hasReset ? 0 : percent }
}

struct AuthInfo { let loggedIn: Bool; let email: String?; let endsAt: Date?; let method: String? }

struct Account: Identifiable {
    let id: String
    var name: String
    var email: String?
    var plan: String?
    var fiveHour: UsageWindow?
    var sevenDay: UsageWindow?
    var fetchedAt: Date?
    var isDefault = false
    var auth: AuthInfo?

    var signedIn: Bool { auth?.loggedIn ?? (email != nil) }
    /// Had a login before, but `claude auth status` now says it's gone.
    var lostLogin: Bool { auth?.loggedIn == false && email != nil }
    var displayEmail: String? { auth?.email ?? email }
    var daysLeft: Double? { auth?.endsAt.map { $0.timeIntervalSinceNow / 86400 } }
    var isSubscription: Bool { auth?.method.map { $0.contains("claude") } ?? (plan != nil) }
    /// The tighter of the two limits: what decides whether this account has room.
    var pressure: Double? { [fiveHour?.current, sevenDay?.current].compactMap { $0 }.max() }
}

struct Pin: Identifiable { let path: String; let accountId: String; var id: String { path } }

enum LoginMethod: String, CaseIterable, Identifiable {
    case subscription, console, sso
    var id: String { rawValue }
    var flag: String { ["subscription": "--claudeai", "console": "--console", "sso": "--sso"][rawValue]! }
    var title: String {
        switch self {
        case .subscription: return "Claude subscription"
        case .console: return "Anthropic Console"
        case .sso: return "Company SSO"
        }
    }
    var detail: String {
        switch self {
        case .subscription: return "Pro, Max or Team plan. Usage bars show its limits."
        case .console: return "API account billed per use. No 5-hour or 7-day limits."
        case .sso: return "Sign in through your organisation's identity provider."
        }
    }
}

// MARK: - Reading state

func readLines(_ file: String) -> [[String]] {
    guard let text = try? String(contentsOfFile: root + "/" + file, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
}

func parseDate(_ s: Any?) -> Date? {
    guard let s = s as? String else { return nil }
    let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
    return ISO8601DateFormatter().date(from: trimmed)
}

func planLabel(_ oauth: [String: Any]) -> String? {
    let tier = (oauth["userRateLimitTier"] as? String) ?? ""
    return tier.contains("max_20x") ? "Max 20x" : tier.contains("max_5x") ? "Max 5x" : tier.contains("pro") ? "Pro" : nil
}

extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

func loadAccount(id: String, name: String) -> Account {
    var acc = Account(id: id, name: name)
    let state = id == "default" ? home + "/.claude.json" : root + "/" + id + "/.claude.json"
    guard let data = FileManager.default.contents(atPath: state),
          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return acc }
    if let oauth = json["oauthAccount"] as? [String: Any] {
        acc.email = oauth["emailAddress"] as? String
        acc.plan = [oauth["organizationName"] as? String, planLabel(oauth)].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }
    if let cache = json["cachedUsageUtilization"] as? [String: Any],
       let util = cache["utilization"] as? [String: Any] {
        func window(_ key: String) -> UsageWindow? {
            guard let w = util[key] as? [String: Any], let p = (w["utilization_precise"] ?? w["utilization"]) as? Double else { return nil }
            return UsageWindow(percent: p, resetsAt: parseDate(w["resets_at"]))
        }
        acc.fiveHour = window("five_hour")
        acc.sevenDay = window("seven_day")
        if let ms = cache["fetchedAtMs"] as? Double { acc.fetchedAt = Date(timeIntervalSince1970: ms / 1000) }
    }
    return acc
}

// MARK: - Running claude-account

/// Apps started from Finder get a bare PATH; borrow the login shell's so the real `claude` is found.
let shellPath: String = {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-ilc", "printf '__PATH__%s__PATH__' \"$PATH\""]
    let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "/usr/bin:/bin" }
    p.waitUntilExit()
    let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let parts = text.components(separatedBy: "__PATH__")
    return parts.count >= 3 ? parts[1] : "/usr/bin:/bin"
}()

func toolProcess(_ args: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = [tool] + args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = shellPath
    env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
    env.removeValue(forKey: "CLAUDE_ACCOUNT")
    p.environment = env
    return p
}

/// Runs a claude-account command to completion; returns (exit status, output).
func runTool(_ args: [String], input: String? = nil) -> (Int32, String) {
    let p = toolProcess(args)
    let out = Pipe(); p.standardOutput = out; p.standardError = out
    let inPipe = Pipe(); p.standardInput = inPipe
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    if let input { inPipe.fileHandleForWriting.write(input.data(using: .utf8)!) }
    try? inPipe.fileHandleForWriting.close()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
}

/// Read-only: asks the CLI whether this account is signed in and until when.
func authStatus(_ id: String) -> AuthInfo? {
    let (code, text) = runTool(["auth", id, "status", "--json"])
    guard let start = text.firstIndex(of: "{"),
          let json = (try? JSONSerialization.jsonObject(with: Data(text[start...].utf8))) as? [String: Any] else { return nil }
    _ = code  // logged-out accounts exit non-zero but still print JSON
    return AuthInfo(loggedIn: json["loggedIn"] as? Bool ?? false,
                    email: json["email"] as? String,
                    endsAt: parseDate(json["loginExpiresAt"]),
                    method: json["authMethod"] as? String)
}

/// Asks Claude Code for this account's live usage. `/usage` is a built-in command, so it
/// sends nothing to the model; Claude Code handles the login and saves the result to the
/// account's state file, which `loadAccount` reads. Counts usage from every device.
func fetchUsage(_ id: String) {
    let dir = root + "/usage-probe"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let p = toolProcess(["run", id, "-p", "/usage", "--no-session-persistence", "--strict-mcp-config", "--setting-sources", ""])
    p.currentDirectoryURL = URL(fileURLWithPath: dir)
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
    p.waitUntilExit()
    killer.cancel()
}

/// A `claude auth login` running in the background for one account.
final class LoginSession: ObservableObject {
    let accountId: String
    let expectedEmail: String?
    let process: Process
    let input = Pipe()
    @Published var url: URL?
    @Published var output = ""

    init(accountId: String, method: LoginMethod = .subscription, email: String = "") {
        self.accountId = accountId
        let e = email.trimmingCharacters(in: .whitespaces)
        expectedEmail = e.nilIfEmpty
        process = toolProcess(["auth", accountId, "login", method.flag] + (e.isEmpty ? [] : ["--email", e]))
    }

    func sendCode(_ code: String) {
        input.fileHandleForWriting.write((code.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").data(using: .utf8)!)
    }
}

// MARK: - Notifications

enum Notifier {
    static let enabled = Bundle.main.bundleIdentifier != nil

    static func requestPermission() {
        guard enabled else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Sends at most once per `key` per day.
    static func send(_ title: String, _ body: String, key: String) {
        guard enabled else { return }
        let stamp = "notified." + key
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        if UserDefaults.standard.string(forKey: stamp) == today { return }
        UserDefaults.standard.set(today, forKey: stamp)
        let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: c, trigger: nil))
    }
}

// MARK: - Store

enum Page: Hashable { case overview, account(String), pins, settings }

enum Pending: Equatable { case signOut(String), remove(String), replaceLogin(String) }

@MainActor
final class Store: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var pins: [Pin] = []
    @Published var message: String?
    @Published var login: LoginSession?
    @Published var choosing: (id: String, email: String)?
    @Published var pending: Pending?
    @Published var checking = false
    @Published var page: Page? = .overview
    @Published var refreshingUsage: Set<String> = []
    @AppStorage("usageMinutes") var usageMinutes = 5.0 { willSet { objectWillChange.send() } }
    @AppStorage("usageAlerts") var usageAlerts = true { willSet { objectWillChange.send() } }
    private var lastUsageRefresh = Date.distantPast
    @AppStorage("autoSwitch") var autoSwitch = false { willSet { objectWillChange.send() } }
    @AppStorage("autoSwitchAt") var autoSwitchAt = 90.0 { willSet { objectWillChange.send() } }

    private var authCache: [String: AuthInfo] = [:]
    private var lastAuthCheck = Date.distantPast
    private var timer: Timer?

    init(live: Bool = true) {
        reload()
        guard live else { return }
        Notifier.requestPermission()
        checkLogins()
        refreshUsage()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in
                self.reload()
                if Date().timeIntervalSince(self.lastAuthCheck) > 600 { self.checkLogins() }
                if Date().timeIntervalSince(self.lastUsageRefresh) > self.usageMinutes * 60 { self.refreshUsage() }
            }
        }
    }

    var defaultAccount: Account? { accounts.first { $0.isDefault } }
    func name(of id: String) -> String { accounts.first { $0.id == id }?.name ?? id }
    func account(_ id: String) -> Account? { accounts.first { $0.id == id } }

    /// Signed-in subscription account with the most 5-hour room, if it beats the default.
    var suggestion: Account? {
        guard let d = defaultAccount, let used = d.pressure, used >= 50 else { return nil }
        return accounts
            .filter { !$0.isDefault && $0.signedIn && $0.isSubscription }
            .min { ($0.pressure ?? 0) < ($1.pressure ?? 0) }
            .flatMap { ($0.pressure ?? 0) + 20 < used ? $0 : nil }
    }

    /// Set for screenshots with made-up accounts, so nothing reloads real data over them.
    var frozen = false

    func reload() {
        guard !frozen else { return }
        if !FileManager.default.fileExists(atPath: root + "/accounts.tsv") { _ = runTool(["list"]) }
        let active = (try? String(contentsOfFile: root + "/active", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "default"
        accounts = readLines("accounts.tsv").compactMap { row in
            guard row.count >= 2, !row[0].isEmpty else { return nil }
            var a = loadAccount(id: row[0], name: row[1])
            a.isDefault = row[0] == active
            a.auth = authCache[row[0]]
            return a
        }
        if !accounts.contains(where: \.isDefault), !accounts.isEmpty { accounts[0].isDefault = true }
        pins = readLines("pins.tsv").compactMap { $0.count >= 2 && !$0[0].isEmpty ? Pin(path: $0[0], accountId: $0[1]) : nil }
        autoSwitchIfNeeded()
    }

    /// Asks `claude auth status` for every account in the background (read-only).
    func checkLogins() {
        guard !checking else { return }
        checking = true
        lastAuthCheck = Date()
        let ids = accounts.map(\.id)
        DispatchQueue.global(qos: .utility).async {
            var results: [String: AuthInfo] = [:]
            for id in ids { if let info = authStatus(id) { results[id] = info } }
            DispatchQueue.main.async {
                self.authCache.merge(results) { $1 }
                self.checking = false
                self.reload()
                self.alertAboutLogins()
            }
        }
    }

    /// Fetches live usage for every signed-in subscription account, one after another.
    func refreshUsage() {
        guard refreshingUsage.isEmpty else { return }
        lastUsageRefresh = Date()
        let ids = accounts.filter { $0.signedIn && $0.isSubscription }.map(\.id)
        guard !ids.isEmpty else { return }
        refreshingUsage = Set(ids)
        DispatchQueue.global(qos: .utility).async {
            for id in ids {
                fetchUsage(id)
                DispatchQueue.main.async { self.refreshingUsage.remove(id); self.reload() }
            }
            DispatchQueue.main.async { self.alertAboutUsage() }
        }
    }

    private func alertAboutUsage() {
        guard usageAlerts else { return }
        for a in accounts where a.signedIn {
            if let w = a.fiveHour, w.current >= 80 {
                Notifier.send("\(a.name) is at \(Int(w.current))% of its 5-hour limit", "\(resetText(w).capitalized). Shared accounts include teammates' usage.",
                              key: "u5.\(a.id).\(Int((w.resetsAt ?? Date()).timeIntervalSince1970))")
            }
            if let w = a.sevenDay, w.current >= 90 {
                Notifier.send("\(a.name) is at \(Int(w.current))% of its weekly limit", "\(resetText(w).capitalized). Consider moving work to another account.",
                              key: "u7.\(a.id).\(Int((w.resetsAt ?? Date()).timeIntervalSince1970))")
            }
        }
    }

    private func alertAboutLogins() {
        for a in accounts {
            if a.lostLogin {
                Notifier.send("\(a.name) is signed out", "Open Claude Accounts and sign it in again.", key: "lost.\(a.id)")
            } else if let days = a.daysLeft, days < 3 {
                Notifier.send("\(a.name)'s sign-in ends soon",
                              "It ends in \(days < 1 ? "less than a day" : "\(Int(days.rounded())) days"). Renew it from Claude Accounts to stay signed in.",
                              key: "expiry.\(a.id)")
            }
        }
    }

    private func autoSwitchIfNeeded() {
        guard autoSwitch, let d = defaultAccount, let used = d.pressure, used >= autoSwitchAt,
              let fetched = d.fetchedAt, Date().timeIntervalSince(fetched) < 3600,
              let target = suggestion else { return }
        guard runTool(["use", target.id]).0 == 0 else { return }
        message = "Switched default to \(target.name): \(d.name) was at \(Int(used))%."
        Notifier.send("Switched to \(target.name)", "\(d.name) reached \(Int(used))% of a usage limit. New sessions now use \(target.name).", key: "switch.\(target.id).\(Int(Date().timeIntervalSince1970 / 3600))")
        reload()
    }

    @discardableResult
    func run(_ args: [String], input: String? = nil) -> Bool {
        let (code, text) = runTool(args, input: input)
        message = text.split(separator: "\n").last.map(String.init)
        reload()
        return code == 0
    }

    func makeDefault(_ a: Account) { run(["use", a.id]) }
    func rename(_ a: Account, to new: String) { run(["rename", a.id, new]) }
    func unpin(_ p: Pin) { run(["unpin", p.path]) }
    func add(_ name: String) -> Bool { run(["add", name]) }

    // Anything that ends a login goes through `pending` first, so the UI can ask.
    func confirm() {
        guard let p = pending else { return }
        pending = nil
        switch p {
        case .signOut(let id):
            run(["auth", id, "logout"]); authCache[id] = nil; checkLogins()
        case .remove(let id):
            authCache[id] = nil; run(["remove", id], input: "y\n")
        case .replaceLogin(let id):
            if let a = account(id) { choosing = (a.id, "") }
        }
    }

    /// Re-signing an account that is still signed in would replace its login, so ask first.
    func beginSignIn(_ a: Account, renewing: Bool = false) {
        cancelLogin()
        if a.signedIn && !renewing { pending = .replaceLogin(a.id); return }
        choosing = (a.id, renewing || a.lostLogin ? (a.displayEmail ?? "") : "")
    }

    func pinFolder(accountId: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = "Pin to \(name(of: accountId))"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { run(["pin", accountId, url.path]) }
    }

    /// Starts `claude auth login`; it opens the browser itself and exits once sign-in completes.
    func startLogin(_ id: String, method: LoginMethod, email: String) {
        cancelLogin()
        choosing = nil
        let session = LoginSession(accountId: id, method: method, email: email)
        let out = Pipe()
        session.process.standardOutput = out
        session.process.standardError = out
        session.process.standardInput = session.input
        out.fileHandleForReading.readabilityHandler = { h in
            guard let chunk = String(data: h.availableData, encoding: .utf8), !chunk.isEmpty else { return }
            DispatchQueue.main.async {
                session.output += chunk
                if session.url == nil, let r = session.output.range(of: #"https://\S+"#, options: .regularExpression) {
                    session.url = URL(string: String(session.output[r]))
                }
            }
        }
        session.process.terminationHandler = { p in
            out.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard self.login === session else { return }
                self.login = nil
                self.authCache[id] = nil
                self.reload()
                let ok = p.terminationStatus == 0
                let last = session.output.split(separator: "\n").last.map(String.init) ?? ""
                self.message = ok ? "Signed in \(self.name(of: id))." : "Sign-in didn't finish: \(last)"
                if ok, let want = session.expectedEmail, let got = self.account(id)?.email, want.lowercased() != got.lowercased() {
                    self.message = "Heads up: \(self.name(of: id)) is now signed in as \(got), not \(want)."
                }
                self.checkLogins()
            }
        }
        do { try session.process.run(); login = session; message = nil }
        catch { message = "Couldn't start sign-in: \(error.localizedDescription)" }
    }

    func cancelLogin() {
        guard let s = login else { return }
        login = nil
        if s.process.isRunning { s.process.terminate() }
    }

    /// Opens Terminal running a Claude session as this account.
    func openTerminal(_ a: Account) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(a.id).command")
        let script = "#!/bin/zsh\ncd ~\n\"\(tool)\" run \"\(a.id)\"\n"
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)
        } catch { message = "Couldn't open Terminal: \(error.localizedDescription)" }
    }
}

// MARK: - Formatting

func shortPath(_ p: String) -> String { p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p }

func relative(_ d: Date) -> String {
    let f = RelativeDateTimeFormatter(); f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: Date())
}

func resetText(_ w: UsageWindow) -> String {
    guard let d = w.resetsAt else { return "" }
    if w.hasReset { return "reset" }
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDateInToday(d) ? "h:mm a" : "EEE h:mm a"
    return "resets " + f.string(from: d)
}

func usageColor(_ p: Double) -> Color { p >= 80 ? .red : p >= 50 ? .orange : .green }

/// A stable colour per account for its avatar.
func accentFor(_ id: String) -> Color {
    let palette: [Color] = [.blue, .purple, .teal, .pink, .orange, .indigo, .mint, .brown]
    let index = readLines("accounts.tsv").firstIndex { $0.first == id }
        ?? abs(id.unicodeScalars.reduce(7) { $0 &* 31 &+ Int($1.value) })
    return palette[index % palette.count]
}

// MARK: - Views

struct Avatar: View {
    let account: Account
    var body: some View {
        Text(String(account.name.prefix(1)).uppercased())
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(accentFor(account.id).gradient))
            .opacity(account.signedIn ? 1 : 0.45)
    }
}

struct Chip: View {
    let text: String
    var color: Color = .secondary
    var filled = false
    var body: some View {
        Text(text).font(.system(size: 9.5, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(filled ? .white : color)
            .background(Capsule().fill(filled ? color : color.opacity(0.14)))
    }
}

struct UsageBar: View {
    let label: String
    let window: UsageWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(window.current.rounded()))%").font(.caption2.bold()).monospacedDigit()
                Text(resetText(window)).font(.caption2).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(usageColor(window.current).gradient)
                        .frame(width: max(3, geo.size.width * min(window.current, 100) / 100))
                }
            }.frame(height: 5)
        }
    }
}

struct ConfirmStrip: View {
    let text: String
    let action: String
    let destructive: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button(action, role: destructive ? .destructive : nil, action: onConfirm).keyboardShortcut(.defaultAction)
            }.controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill((destructive ? Color.red : Color.orange).opacity(0.1)))
    }
}

struct AccountCard: View {
    @EnvironmentObject var store: Store
    let account: Account
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                Avatar(account: account)
                VStack(alignment: .leading, spacing: 2) {
                    if renaming {
                        HStack {
                            TextField("Name", text: $newName, onCommit: commitRename).textFieldStyle(.roundedBorder).frame(width: 130)
                            Button("Save", action: commitRename)
                            Button("Cancel") { renaming = false }
                        }.controlSize(.small)
                    } else {
                        HStack(spacing: 5) {
                            Text(account.name).font(.system(size: 13, weight: .semibold))
                            if account.isDefault { Chip(text: "DEFAULT", color: .accentColor, filled: true) }
                            loginChip
                        }
                    }
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if !renaming {
                    if !account.isDefault && account.signedIn {
                        Button("Use") { store.makeDefault(account) }.controlSize(.small).help("Make this the default for new sessions")
                    }
                    menu
                }
            }

            if account.lostLogin {
                actionRow("This account was signed out.", button: "Sign in again", color: .red) { store.beginSignIn(account, renewing: true) }
            } else if !account.signedIn {
                actionRow("Not signed in yet.", button: "Sign in…", color: .orange) { store.beginSignIn(account) }
            } else {
                if let w = account.fiveHour { UsageBar(label: "5-hour", window: w) }
                if let w = account.sevenDay { UsageBar(label: "7-day", window: w) }
                if let days = account.daysLeft, days < 5 {
                    actionRow("Sign-in ends \(days < 1 ? "within a day" : "in \(Int(days.rounded())) days").",
                              button: "Renew", color: days < 2 ? .red : .orange) { store.beginSignIn(account, renewing: true) }
                }
                HStack(spacing: 4) {
                    if store.refreshingUsage.contains(account.id) {
                        ProgressView().controlSize(.mini)
                        Text("Updating usage…")
                    } else if !account.isSubscription {
                        Text("Billed per use")
                    } else if let f = account.fetchedAt {
                        Image(systemName: "dot.radiowaves.left.and.right")
                        Text("Live · \(relative(f)) · all devices")
                    } else {
                        Text("Usage loads shortly")
                    }
                }.font(.caption2).foregroundStyle(.tertiary)
            }

            PendingConfirm(account: account)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(account.isDefault ? 0.06 : 0.03))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(account.isDefault ? Color.accentColor.opacity(0.45) : .clear))
        )
    }

    var subtitle: String {
        [account.displayEmail ?? "No login", account.plan].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder var loginChip: some View {
        if account.lostLogin { Chip(text: "SIGNED OUT", color: .red) }
        else if let days = account.daysLeft {
            if days < 5 { Chip(text: "ENDS IN \(max(0, Int(days.rounded())))D", color: days < 2 ? .red : .orange) }
        }
    }

    var menu: some View {
        Menu {
            if account.signedIn {
                Button("Open Claude in Terminal") { store.openTerminal(account) }
                Button("Renew sign-in…") { store.beginSignIn(account, renewing: true) }
            } else {
                Button("Sign in…") { store.beginSignIn(account) }
            }
            Button("Pin a project folder…") { store.pinFolder(accountId: account.id) }
            Button("Rename…") { newName = account.name; renaming = true }
            if let e = account.displayEmail {
                Button("Copy email") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(e, forType: .string) }
            }
            Divider()
            if account.signedIn {
                Button("Sign in with a different login…") { store.beginSignIn(account) }
                Button("Sign out…") { store.pending = .signOut(account.id) }
            }
            if account.id != "default" { Button("Remove account…") { store.pending = .remove(account.id) } }
        } label: { Image(systemName: "ellipsis.circle").font(.system(size: 14)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    func actionRow(_ text: String, button: String, color: Color, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(color)
            Text(text).font(.caption)
            Spacer()
            if store.login?.accountId != account.id && store.choosing?.id != account.id {
                Button(button, action: action).controlSize(.small)
            }
        }
    }

    func commitRename() {
        let n = newName.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty, n != account.name { store.rename(account, to: n) }
        renaming = false
    }
}

struct PendingConfirm: View {
    @EnvironmentObject var store: Store
    let account: Account
    var body: some View {
        let who = account.displayEmail.map { " (\($0))" } ?? ""
        switch store.pending {
        case .signOut(let id) where id == account.id:
            ConfirmStrip(text: "Sign \(account.name)\(who) out? You'll need the browser to sign it in again.",
                         action: "Sign out", destructive: true, onConfirm: store.confirm, onCancel: { store.pending = nil })
        case .remove(let id) where id == account.id:
            ConfirmStrip(text: "Remove \(account.name)\(who)? It is signed out and its pins are deleted. Shared settings, skills and memory stay.",
                         action: "Remove", destructive: true, onConfirm: store.confirm, onCancel: { store.pending = nil })
        case .replaceLogin(let id) where id == account.id:
            ConfirmStrip(text: "\(account.name) is signed in\(who). Signing in with another login replaces it on this Mac.",
                         action: "Continue", destructive: false, onConfirm: store.confirm, onCancel: { store.pending = nil })
        default: EmptyView()
        }
    }
}

struct LoginChooser: View {
    @EnvironmentObject var store: Store
    let account: Account
    @State private var method: LoginMethod = .subscription
    @State private var email: String

    init(account: Account, email: String) {
        self.account = account
        _email = State(initialValue: email)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sign in \(account.name)").font(.caption.bold())
            ForEach(LoginMethod.allCases) { m in
                Button { method = m } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: method == m ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(method == m ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.title).font(.caption)
                            Text(m.detail).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            TextField("Email (optional, pre-fills the sign-in page)", text: $email).textFieldStyle(.roundedBorder).controlSize(.small)
            HStack {
                Spacer()
                Button("Cancel") { store.choosing = nil }
                Button("Continue in browser") { store.startLogin(account.id, method: method, email: email) }.keyboardShortcut(.defaultAction)
            }.controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
    }
}

struct LoginPanel: View {
    @EnvironmentObject var store: Store
    @ObservedObject var session: LoginSession
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Signing in \(store.name(of: session.accountId)) — finish in your browser…").font(.caption.bold())
            }
            Text(session.expectedEmail.map { "Choose \($0) in the browser. This updates by itself when you're done." }
                 ?? "Use the account you want here. This updates by itself when you're done.")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Button("Open sign-in page") { if let u = session.url { NSWorkspace.shared.open(u) } }.disabled(session.url == nil)
                Button("Copy link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.url?.absoluteString ?? "", forType: .string)
                }.disabled(session.url == nil)
                Spacer()
                Button("Cancel") { store.cancelLogin() }
            }.controlSize(.small)
            HStack {
                TextField("Browser showed a code? Paste it here", text: $code, onCommit: submit).textFieldStyle(.roundedBorder)
                Button("Submit", action: submit).controlSize(.small).disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
    }

    func submit() { session.sendCode(code); code = "" }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).tracking(0.5)
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var newAccount = ""
    @State private var pinAccount = "default"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let s = store.suggestion {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.swap").foregroundStyle(Color.accentColor)
                    Text("\(s.name) has more room (\(Int(s.pressure ?? 0))% used).").font(.caption)
                    Spacer()
                    Button("Switch") { store.makeDefault(s) }.controlSize(.small)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
            }

            ScrollView {
                VStack(spacing: 8) { ForEach(store.accounts) { AccountCard(account: $0) } }
            }.frame(maxHeight: 440).fixedSize(horizontal: false, vertical: true)

            // Outside the scroll view so it's always visible, whichever card started it.
            if let c = store.choosing, let a = store.account(c.id) {
                LoginChooser(account: a, email: c.email).id(c.id + c.email)
            }
            if let session = store.login { LoginPanel(session: session) }

            HStack {
                Image(systemName: "plus.circle.fill").foregroundStyle(.secondary)
                TextField("Add an account (name)", text: $newAccount, onCommit: addAccount).textFieldStyle(.plain)
                if !newAccount.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Add", action: addAccount).controlSize(.small)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))

            pinsSection

            if let msg = store.message, !msg.isEmpty {
                Text(msg).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 400)
        .onAppear { store.reload() }
    }

    var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: appIcon).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text("Claude Accounts").font(.system(size: 14, weight: .bold))
                Text(summary).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if store.checking || !store.refreshingUsage.isEmpty { ProgressView().controlSize(.small) }
            Button { store.reload(); store.checkLogins(); store.refreshUsage() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Refresh usage and check every login")
        }
    }

    var summary: String {
        let signed = store.accounts.filter(\.signedIn).count
        let warn = store.accounts.filter { $0.lostLogin || ($0.daysLeft ?? 99) < 5 }.count
        return "\(signed) of \(store.accounts.count) signed in" + (warn > 0 ? " · \(warn) need attention" : "")
    }

    var pinsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Project pins")
            if store.pins.isEmpty {
                Text("Pinned folders always use their account, whatever the default is.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(store.pins) { pin in
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill").foregroundStyle(accentFor(pin.accountId))
                    Text(shortPath(pin.path)).font(.caption).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Chip(text: store.name(of: pin.accountId), color: accentFor(pin.accountId))
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: pin.path)) } label: { Image(systemName: "arrow.up.forward.square") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Show in Finder")
                    Button { store.unpin(pin) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Unpin")
                }
            }
            HStack {
                Picker("", selection: $pinAccount) { ForEach(store.accounts) { Text($0.name).tag($0.id) } }.labelsHidden().frame(width: 130)
                Button("Pin a folder…") { store.pinFolder(accountId: pinAccount) }
            }.controlSize(.small)
        }
    }

    var footer: some View {
        HStack {
            Button { openMain(.overview) } label: { Label("Open window", systemImage: "macwindow") }
                .buttonStyle(.borderless).font(.caption)
            Button { openMain(.settings) } label: { Label("Settings", systemImage: "gearshape") }
                .buttonStyle(.borderless).font(.caption)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.controlSize(.small)
        }
    }

    func openMain(_ page: Page) {
        store.page = page
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    func addAccount() {
        let n = newAccount.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        if store.add(n) {
            newAccount = ""
            if let a = store.accounts.first(where: { $0.name == n }) { store.beginSignIn(a) }
        }
    }
}

// MARK: - Full window

/// Opens at login through a bundled launch agent that passes --background, so only the widget starts.
enum LoginItem {
    static let service = SMAppService.agent(plistName: "io.github.vish4395.claude-accounts.login.plist")
    static var isOn: Bool { service.status == .enabled }
    static func set(_ on: Bool) throws { if on { try service.register() } else { try service.unregister() } }
}

struct RingGauge: View {
    let title: String
    let window: UsageWindow?
    var body: some View {
        let p = window?.current ?? 0
        VStack(spacing: 10) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: 10)
                Circle().trim(from: 0, to: min(p, 100) / 100)
                    .stroke(usageColor(p).gradient, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(window == nil ? "—" : "\(Int(p.rounded()))%").font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("used").font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(width: 104, height: 104)
            VStack(spacing: 2) {
                Text(title).font(.subheadline.bold())
                Text(window.map(resetText) ?? "No data yet").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity).padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    var color: Color = .primary
    var body: some View {
        HStack { Text(label).foregroundStyle(.secondary); Spacer(); Text(value).foregroundStyle(color).textSelection(.enabled) }.font(.callout)
    }
}

struct SidebarRow: View {
    let account: Account
    var body: some View {
        HStack(spacing: 8) {
            Avatar(account: account).scaleEffect(0.85)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(account.name).lineLimit(1)
                    if account.isDefault { Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(Color.accentColor) }
                }
                Text(account.displayEmail ?? "Not signed in").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if account.lostLogin || (account.daysLeft ?? 99) < 5 {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
            } else if let p = account.pressure {
                Text("\(Int(p.rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(usageColor(p))
            }
        }.padding(.vertical, 2)
    }
}

struct AccountDetail: View {
    @EnvironmentObject var store: Store
    let account: Account
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Avatar(account: account).scaleEffect(1.9).frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    if renaming {
                        HStack {
                            TextField("Name", text: $newName, onCommit: commitRename).textFieldStyle(.roundedBorder).frame(width: 200)
                            Button("Save", action: commitRename); Button("Cancel") { renaming = false }
                        }
                    } else {
                        HStack(spacing: 6) {
                            Text(account.name).font(.title2.bold())
                            if account.isDefault { Chip(text: "DEFAULT", color: .accentColor, filled: true) }
                        }
                    }
                    Text([account.displayEmail ?? "Not signed in", account.plan].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if account.signedIn && !account.isDefault {
                    Button { store.makeDefault(account) } label: { Label("Make default", systemImage: "star") }.controlSize(.large)
                }
                if account.signedIn {
                    Button { store.openTerminal(account) } label: { Label("Open Claude", systemImage: "terminal") }.controlSize(.large)
                } else {
                    Button { store.beginSignIn(account, renewing: account.lostLogin) } label: { Label("Sign in…", systemImage: "person.crop.circle.badge.plus") }
                        .controlSize(.large).buttonStyle(.borderedProminent)
                }
            }

            PendingConfirm(account: account)

            if account.signedIn {
                HStack(spacing: 12) {
                    RingGauge(title: "5-hour limit", window: account.fiveHour)
                    RingGauge(title: "7-day limit", window: account.sevenDay)
                }
                Text(store.refreshingUsage.contains(account.id) ? "Updating usage…"
                     : account.fetchedAt.map { "Live usage from Anthropic, updated \(relative($0)). It counts everyone using this account, on any device." }
                     ?? "Usage loads shortly.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            GroupBox {
                VStack(spacing: 8) {
                    InfoRow(label: "Status", value: account.lostLogin ? "Signed out" : account.signedIn ? "Signed in" : "Not signed in",
                            color: account.lostLogin ? .red : account.signedIn ? .green : .orange)
                    if let m = account.auth?.method, account.signedIn { InfoRow(label: "Login type", value: m == "claude.ai" ? "Claude subscription" : m) }
                    if let end = account.auth?.endsAt, account.signedIn {
                        let days = end.timeIntervalSinceNow / 86400
                        InfoRow(label: "Sign-in ends", value: end.formatted(date: .abbreviated, time: .shortened) + " (in \(max(0, Int(days.rounded()))) days)",
                                color: days < 2 ? .red : days < 5 ? .orange : .primary)
                    }
                    InfoRow(label: "Config folder", value: account.id == "default" ? "~/.claude" : "~/.claude-accounts/\(account.id)")
                    HStack {
                        if account.signedIn {
                            Button("Renew sign-in…") { store.beginSignIn(account, renewing: true) }
                            Button("Use a different login…") { store.beginSignIn(account) }
                        }
                        Spacer()
                        Button("Rename…") { newName = account.name; renaming = true }
                        if account.signedIn { Button("Sign out…") { store.pending = .signOut(account.id) } }
                        if account.id != "default" { Button("Remove…", role: .destructive) { store.pending = .remove(account.id) } }
                    }.padding(.top, 4)
                }.padding(6)
            } label: { Label("Sign-in", systemImage: "key") }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    let mine = store.pins.filter { $0.accountId == account.id }
                    if mine.isEmpty { Text("No projects pinned to \(account.name).").foregroundStyle(.secondary).font(.callout) }
                    ForEach(mine) { PinRow(pin: $0) }
                    Button("Pin a project folder…") { store.pinFolder(accountId: account.id) }.padding(.top, 2)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            } label: { Label("Pinned projects", systemImage: "pin") }
        }
    }

    func commitRename() {
        let n = newName.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty, n != account.name { store.rename(account, to: n) }
        renaming = false
    }
}

struct PinRow: View {
    @EnvironmentObject var store: Store
    let pin: Pin
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.fill").foregroundStyle(accentFor(pin.accountId))
            Text(shortPath(pin.path)).lineLimit(1).truncationMode(.head).textSelection(.enabled)
            Spacer()
            Chip(text: store.name(of: pin.accountId), color: accentFor(pin.accountId))
            Button { NSWorkspace.shared.open(URL(fileURLWithPath: pin.path)) } label: { Image(systemName: "arrow.up.forward.square") }
                .buttonStyle(.borderless).help("Show in Finder")
            Button { store.unpin(pin) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Unpin")
        }.font(.callout)
    }
}

struct PinsPage: View {
    @EnvironmentObject var store: Store
    @State private var pinAccount = "default"
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Project pins").font(.title2.bold())
            Text("A pinned folder, and everything inside it, always uses its account in the terminal and in VS Code, whatever the default is.")
                .foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    if store.pins.isEmpty { Text("No pins yet.").foregroundStyle(.secondary) }
                    ForEach(store.pins) { PinRow(pin: $0) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            HStack {
                Picker("Account", selection: $pinAccount) { ForEach(store.accounts) { Text($0.name).tag($0.id) } }.frame(width: 220)
                Button("Pin a folder…") { store.pinFolder(accountId: pinAccount) }
            }
        }
    }
}

struct SettingsPage: View {
    @EnvironmentObject var store: Store
    @State private var launchAtLogin = LoginItem.isOn
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Settings").font(.title2.bold())
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Check live usage every", selection: $store.usageMinutes) {
                        ForEach([2.0, 5, 10, 15, 30], id: \.self) { Text("\(Int($0)) minutes").tag($0) }
                    }.frame(width: 320)
                    Text("Usage comes from Anthropic, so shared accounts include teammates' usage on other machines. Checking sends no prompt and uses none of your limits.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Notify me at 80% of a 5-hour limit or 90% of a weekly limit", isOn: $store.usageAlerts)
                    Divider()
                    Toggle("Switch the default account automatically", isOn: $store.autoSwitch)
                    Text("When the default reaches the level below on either limit, new sessions move to the signed-in account with the most room. Pinned projects keep their account.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text("Switch at \(Int(store.autoSwitchAt))% of either limit").frame(width: 230, alignment: .leading)
                        Slider(value: $store.autoSwitchAt, in: 60...100, step: 5)
                    }.disabled(!store.autoSwitch)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            } label: { Label("Usage", systemImage: "gauge.with.dots.needle.33percent") }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    // A custom binding instead of onChange(of:initial:), which needs macOS 14
                    Toggle("Open at login (menu bar only)", isOn: Binding(get: { launchAtLogin }, set: { on in
                        launchAtLogin = on
                        do { try LoginItem.set(on) } catch { store.message = "Open at login: \(error.localizedDescription)"; launchAtLogin = LoginItem.isOn }
                    }))
                    Text("Every login is checked every 10 minutes. You get a notification if one is signed out or ends within 3 days, and a one-click Renew.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            } label: { Label("General", systemImage: "gearshape") }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    InfoRow(label: "Accounts", value: "~/.claude-accounts")
                    InfoRow(label: "Shared config", value: "~/.claude")
                    InfoRow(label: "Command", value: "claude-account help")
                    HStack {
                        Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: root)) }
                        Button("Quit Claude Accounts") { NSApp.terminate(nil) }
                    }.padding(.top, 4)
                }.padding(6)
            } label: { Label("Files", systemImage: "folder") }
        }
    }
}

struct OverviewPage: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Overview").font(.title2.bold())
            if let s = store.suggestion {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.swap").font(.title3).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading) {
                        Text("\(s.name) has more room").bold()
                        Text("\(store.defaultAccount?.name ?? "The default") is at \(Int(store.defaultAccount?.pressure ?? 0))% of a limit; \(s.name) is at \(Int(s.pressure ?? 0))%.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Switch default") { store.makeDefault(s) }.buttonStyle(.borderedProminent)
                }
                .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                ForEach(store.accounts) { a in
                    AccountCard(account: a).onTapGesture(count: 2) { store.page = .account(a.id) }
                }
            }
            Text("Double-click an account for details.").font(.caption).foregroundStyle(.tertiary)
        }
    }
}

struct MainWindow: View {
    @EnvironmentObject var store: Store
    @State private var newAccount = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $store.page) {
                Label("Overview", systemImage: "square.grid.2x2").tag(Page.overview)
                Section("Accounts") {
                    ForEach(store.accounts) { SidebarRow(account: $0).tag(Page.account($0.id)) }
                }
                Section("Manage") {
                    Label("Project pins", systemImage: "pin").tag(Page.pins)
                    Label("Settings", systemImage: "gearshape").tag(Page.settings)
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Image(systemName: "plus.circle.fill").foregroundStyle(.secondary)
                    TextField("Add account", text: $newAccount, onCommit: add).textFieldStyle(.plain)
                }.padding(10)
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let c = store.choosing, let a = store.account(c.id) {
                        LoginChooser(account: a, email: c.email).id(c.id + c.email)
                    }
                    if let session = store.login { LoginPanel(session: session) }
                    switch store.page ?? .overview {
                    case .overview: OverviewPage()
                    case .account(let id):
                        if let a = store.account(id) { AccountDetail(account: a) } else { OverviewPage() }
                    case .pins: PinsPage()
                    case .settings: SettingsPage()
                    }
                    if let msg = store.message, !msg.isEmpty {
                        Text(msg).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(24)
                .frame(maxWidth: 820, alignment: .leading)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .toolbar {
            ToolbarItem {
                if store.checking || !store.refreshingUsage.isEmpty { ProgressView().controlSize(.small) }
            }
            ToolbarItem {
                Button { store.reload(); store.checkLogins(); store.refreshUsage() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Refresh usage and check every login")
            }
        }
        .onAppear {
            if #unavailable(macOS 15), launchedInBackground, !closedLaunchWindow {
                // Started at login: macOS 13/14 open this window anyway, so close it (menu bar only)
                closedLaunchWindow = true
                DispatchQueue.main.async { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.close() }
                return
            }
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    func add() {
        let n = newAccount.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, store.add(n) else { return }
        newAccount = ""
        if let a = store.accounts.first(where: { $0.name == n }) { store.page = .account(a.id); store.beginSignIn(a) }
    }
}

/// Set once the window opened at a login launch has been closed (macOS 13/14 only).
@MainActor var closedLaunchWindow = false

extension Notification.Name { static let openMainWindow = Notification.Name("openMainWindow") }

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Clicking the app in Finder, Launchpad or the Dock while it's running opens the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NotificationCenter.default.post(name: .openMainWindow, object: nil)
        return true
    }
}

/// Lives in the menu bar label (always alive) so it can open the window on request.
struct WindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .openMainWindow)) { _ in
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

// MARK: - Menu bar icon

let appIcon: NSImage = NSApp?.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()

/// A ring that fills with the default account's 5-hour usage (template image, follows the menu bar's colour).
func gaugeImage(_ percent: Double?, alert: Bool) -> NSImage {
    let size = NSSize(width: 18, height: 18)
    let img = NSImage(size: size, flipped: false) { rect in
        let c = NSPoint(x: rect.midX, y: rect.midY), r: CGFloat = 7
        let track = NSBezierPath(); track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
        track.lineWidth = 2; NSColor.black.withAlphaComponent(0.3).setStroke(); track.stroke()
        if let p = percent, p > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 360 * CGFloat(min(p, 100) / 100), clockwise: true)
            arc.lineWidth = 2.4; arc.lineCapStyle = .round; NSColor.black.setStroke(); arc.stroke()
        }
        let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 2.2, y: c.y - 2.2, width: 4.4, height: 4.4))
        (alert ? NSColor.black : NSColor.black.withAlphaComponent(0.55)).setFill(); dot.fill()
        if alert {
            let bang = NSBezierPath(rect: NSRect(x: c.x - 0.6, y: c.y - 0.6, width: 1.2, height: 1.2))
            NSColor.clear.setFill(); bang.fill()
        }
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: - App

/// Made-up accounts for README screenshots.
@MainActor func loadDemo(into store: Store) {
    let now = Date()
    func w(_ p: Double, _ hours: Double) -> UsageWindow { UsageWindow(percent: p, resetsAt: now.addingTimeInterval(hours * 3600)) }
    func auth(_ email: String, days: Double) -> AuthInfo { AuthInfo(loggedIn: true, email: email, endsAt: now.addingTimeInterval(days * 86400), method: "claude.ai") }
    store.frozen = true
    store.accounts = [
        Account(id: "default", name: "Work", email: "alex@acme.dev", plan: "Acme · Max 20x", fiveHour: w(64, 2.3), sevenDay: w(22, 90),
                fetchedAt: now.addingTimeInterval(-25), isDefault: true, auth: auth("alex@acme.dev", days: 24)),
        Account(id: "personal", name: "Personal", email: "alex@hey.com", plan: "Max 5x", fiveHour: w(12, 4.1), sevenDay: w(35, 60),
                fetchedAt: now.addingTimeInterval(-40), auth: auth("alex@hey.com", days: 3)),
        Account(id: "team", name: "Team shared", email: "dev-team@acme.dev", plan: "Acme · Max 5x", fiveHour: w(88, 1.2), sevenDay: w(91, 30),
                fetchedAt: now.addingTimeInterval(-55), auth: auth("dev-team@acme.dev", days: 19)),
        Account(id: "client", name: "Client X", auth: AuthInfo(loggedIn: false, email: nil, endsAt: nil, method: nil)),
    ]
    store.pins = [Pin(path: home + "/code/acme-api", accountId: "default"),
                  Pin(path: home + "/code/side-project", accountId: "personal"),
                  Pin(path: home + "/clients/x-portal", accountId: "client")]
    store.message = nil
}

/// `ClaudeAccounts --snapshot out.png [--dark] [--choose-demo] [--login-demo]` renders the panel (to check the layout).
@MainActor func snapshot(to path: String) {
    let store = Store(live: false)
    let group = DispatchGroup()
    var results: [String: AuthInfo] = [:]
    for a in store.accounts {
        group.enter()
        DispatchQueue.global().async { if let i = authStatus(a.id) { DispatchQueue.main.async { results[a.id] = i; group.leave() } } else { group.leave() } }
    }
    let deadline = Date().addingTimeInterval(15)
    while group.wait(timeout: .now()) == .timedOut && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    for i in store.accounts.indices { store.accounts[i].auth = results[store.accounts[i].id] }
    let args = CommandLine.arguments
    if args.contains("--demo") { loadDemo(into: store) }
    if args.contains("--choose-demo"), let a = store.accounts.last { store.choosing = (a.id, a.displayEmail ?? "") }
    if args.contains("--login-demo"), let a = store.accounts.last {
        store.login = LoginSession(accountId: a.id)
        store.login?.url = URL(string: "https://claude.ai/oauth/authorize")
    }
    if args.contains("--confirm-demo"), let a = store.accounts.last { store.pending = .signOut(a.id) }
    if let i = args.firstIndex(of: "--page"), i + 1 < args.count {
        let v = args[i + 1]
        store.page = v == "pins" ? .pins : v == "settings" ? .settings : v == "overview" ? .overview : .account(v)
    }
    let root: AnyView = args.contains("--window")
        ? AnyView(MainWindow().environmentObject(store).frame(width: 980, height: 700))
        : AnyView(ContentView().environmentObject(store))
    let view = NSHostingView(rootView: root)
    view.frame = NSRect(origin: .zero, size: view.fittingSize)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    window.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
    window.backgroundColor = args.contains("--dark") ? NSColor(white: 0.16, alpha: 1) : .windowBackgroundColor
    view.wantsLayer = true
    view.layer?.backgroundColor = window.backgroundColor.cgColor
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

let launchedInBackground = CommandLine.arguments.contains("--background")

/// Picks the App variant for this macOS. SceneBuilder can't branch on #available before
/// macOS 15, and the window's launch behaviour (`defaultLaunchBehavior`) is new in 15.
@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            _ = NSApplication.shared
            MainActor.assumeIsolated { snapshot(to: args[i + 1]) }
            exit(0)
        }
        if #available(macOS 15, *) { ClaudeAccountsApp.main() } else { LegacyClaudeAccountsApp.main() }
    }
}

/// The scenes both variants share.
@MainActor
struct AppScenes {
    let store: Store

    var menuBar: some Scene {
        MenuBarExtra {
            ContentView().environmentObject(store)
        } label: {
            let a = store.defaultAccount
            let alert = store.accounts.contains { $0.lostLogin || ($0.daysLeft ?? 99) < 2 }
            HStack {
                // the tighter of the 5-hour and weekly limits
                Image(nsImage: gaugeImage(a?.pressure, alert: alert))
                Text((a?.name ?? "Claude") + (a?.pressure.map { " \(Int($0.rounded()))%" } ?? "") + (alert ? " ⚠︎" : ""))
            }.modifier(WindowOpener())
        }
        .menuBarExtraStyle(.window)
    }

    var window: some Scene {
        Window("Claude Accounts", id: "main") {
            MainWindow().environmentObject(store)
        }
        .defaultSize(width: 980, height: 680)
        .windowToolbarStyle(.unified)
    }
}

@available(macOS 15, *)
struct ClaudeAccountsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        let scenes = AppScenes(store: store)
        scenes.menuBar
        scenes.window.defaultLaunchBehavior(launchedInBackground ? .suppressed : .presented)
    }
}

/// macOS 13 and 14: the window opens at launch, so MainWindow closes it when started at login.
struct LegacyClaudeAccountsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        let scenes = AppScenes(store: store)
        scenes.menuBar
        scenes.window
    }
}
