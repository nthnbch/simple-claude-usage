import AppKit

// MARK: - Localization (en, fr, de, it, ru, es)

enum L {
    static let lang: String = {
        let c = Locale.preferredLanguages.first?.prefix(2).lowercased() ?? "en"
        return ["fr", "de", "it", "ru", "es"].contains(c) ? c : "en"
    }()
    // order: en, fr, de, it, ru, es
    static func t(_ en: String, _ fr: String, _ de: String, _ it: String, _ ru: String, _ es: String) -> String {
        switch lang { case "fr": return fr; case "de": return de; case "it": return it; case "ru": return ru; case "es": return es; default: return en }
    }
    static var session: String { t("Session · 5h", "Session · 5h", "Sitzung · 5 Std", "Sessione · 5h", "Сессия · 5 ч", "Sesión · 5h") }
    static var week: String { t("Week · 7d", "Semaine · 7j", "Woche · 7 T", "Settimana · 7g", "Неделя · 7 дн", "Semana · 7d") }
    static var model: String { t("Model: ", "Modèle : ", "Modell: ", "Modello: ", "Модель: ", "Modelo: ") }
    static var defaultModel: String { t("Default", "Par défaut", "Standard", "Predefinito", "По умолчанию", "Predeterminado") }
    static var loading: String { t("Loading…", "Chargement…", "Lädt…", "Caricamento…", "Загрузка…", "Cargando…") }
    static var refresh: String { t("Refresh", "Actualiser", "Aktualisieren", "Aggiorna", "Обновить", "Actualizar") }
    static var quit: String { t("Quit", "Quitter", "Beenden", "Esci", "Выйти", "Salir") }
    static var noCreds: String { t("Not signed in. Log in once with Claude Code.", "Non connecté. Connecte-toi une fois avec Claude Code.", "Nicht angemeldet. Einmal in Claude Code anmelden.", "Non connesso. Accedi una volta con Claude Code.", "Нет входа. Войдите один раз в Claude Code.", "Sin sesión. Inicia sesión una vez con Claude Code.") }
    static var expired: String { t("Session expired. Use Claude Code once to refresh.", "Session expirée. Utilise Claude Code une fois pour la renouveler.", "Sitzung abgelaufen. Claude Code einmal nutzen.", "Sessione scaduta. Usa Claude Code una volta.", "Сессия истекла. Запустите Claude Code один раз.", "Sesión caducada. Usa Claude Code una vez.") }
    static var network: String { t("Can't reach Anthropic.", "Impossible de joindre Anthropic.", "Anthropic nicht erreichbar.", "Anthropic non raggiungibile.", "Нет связи с Anthropic.", "No se puede contactar con Anthropic.") }
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds)), h = s / 3600, m = (s % 3600) / 60
        let u = (d: t("d", "j", "T", "g", "д", "d"), h: t("h", "h", "Std", "h", "ч", "h"), m: t("min", "min", "Min", "min", "мин", "min"))
        return h >= 24 ? "\(h / 24)\(u.d) \(h % 24)\(u.h)" : h > 0 ? "\(h)\(u.h) \(m)\(u.m)" : "\(m)\(u.m)"
    }
    static func resets(_ seconds: TimeInterval) -> String {
        t("resets in ", "remise à zéro dans ", "Reset in ", "reset tra ", "сброс через ", "se reinicia en ") + duration(seconds)
    }
    static func paceEnd(_ p: Int) -> String {
        t("at this pace: ~\(p)% at reset", "à ce rythme : ~\(p) % à la fin", "bei diesem Tempo: ~\(p) % am Ende", "a questo ritmo: ~\(p)% alla fine", "в этом темпе: ~\(p)% к сбросу", "a este ritmo: ~\(p)% al final")
    }
    static func paceOut(_ seconds: TimeInterval) -> String {
        t("at this pace: out in ", "à ce rythme : épuisé dans ", "bei diesem Tempo: leer in ", "a questo ritmo: esaurito tra ", "в этом темпе: кончится через ", "a este ritmo: agotado en ") + duration(seconds)
    }
}

// MARK: - Model

struct Window {
    let percent: Double; let resetsAt: Date?; var length: TimeInterval = 0

    /// Share of the window already elapsed (0…1), nil if unknown.
    var elapsed: Double? {
        guard let resetsAt, length > 0 else { return nil }
        return min(max(1 - resetsAt.timeIntervalSinceNow / length, 0), 1)
    }

    /// Linear projection: either the % reached at reset, or the time until 100 % if that comes first.
    enum Pace { case end(Int), out(TimeInterval) }
    var pace: Pace? {
        guard let e = elapsed, e >= 0.05, let resetsAt else { return nil } // too early to say anything
        let projected = percent / e
        if projected <= 100 { return .end(Int(projected.rounded())) }
        let used = e * length, ratePerSec = percent / used
        return .out(min((100 - percent) / ratePerSec, resetsAt.timeIntervalSinceNow))
    }
}
struct Usage { let plan: String; let fiveHour: Window?; let sevenDay: Window?; var model: String? = nil }

/// Default model chosen in Claude Code (`"model"` in ~/.claude/settings.json), nil if not set.
func readDefaultModel() -> String? {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    guard let data = try? Data(contentsOf: url),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let m = json["model"] as? String, !m.isEmpty else { return nil }
    return m
}

enum UsageError: Error {
    case noCredentials, expired, network, rateLimited(TimeInterval)
    var message: String {
        switch self {
        case .noCredentials: return L.noCreds
        case .expired: return L.expired
        case .network, .rateLimited: return L.network
        }
    }
}

// MARK: - Fetch (token read from Claude Code's keychain item; never stored or logged)

func readCredentials() -> (token: String, plan: String)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let oauth = json["claudeAiOauth"] as? [String: Any],
          let token = oauth["accessToken"] as? String else { return nil }
    return (token, (oauth["subscriptionType"] as? String) ?? "unknown")
}

func parseWindow(_ any: Any?, length: TimeInterval) -> Window? {
    guard let d = any as? [String: Any], let u = d["utilization"] as? Double else { return nil }
    var date: Date?
    if let s = d["resets_at"] as? String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        date = f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
    return Window(percent: u, resetsAt: date, length: length)
}

func fetchUsage() async throws -> Usage {
    guard let c = readCredentials() else { throw UsageError.noCredentials }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
    req.timeoutInterval = 15
    req.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse else { throw UsageError.network }
    if http.statusCode == 401 || http.statusCode == 403 { throw UsageError.expired }
    if http.statusCode == 429 {
        let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
        throw UsageError.rateLimited(min(max(wait, 300), 3600))
    }
    guard http.statusCode == 200,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UsageError.network }
    return Usage(plan: c.plan.capitalized, fiveHour: parseWindow(json["five_hour"], length: 5 * 3600), sevenDay: parseWindow(json["seven_day"], length: 7 * 86400), model: readDefaultModel())
}

// MARK: - UI (pure AppKit)

func resetText(_ d: Date?) -> String {
    guard let d else { return "" }
    return L.resets(d.timeIntervalSinceNow)
}

func label(_ size: CGFloat, _ weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let l = NSTextField(labelWithString: "")
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    return l
}

final class BarView: NSView {
    var percent: Double = 0 { didSet { needsDisplay = true } }
    var marker: Double? { didSet { needsDisplay = true } } // where usage would be at an even pace (0…1)
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 6) }
    override func draw(_ r: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
        NSColor.labelColor.withAlphaComponent(0.12).setFill(); track.fill()
        let w = max(6, bounds.width * CGFloat(min(max(percent, 0), 100)) / 100)
        let color: NSColor = percent >= 90 ? .systemRed : percent >= 70 ? .systemOrange : .systemGreen
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: bounds.height), xRadius: 3, yRadius: 3).fill()
        if let m = marker {
            let x = min(max(bounds.width * CGFloat(m), 1), bounds.width - 1)
            NSColor.labelColor.withAlphaComponent(0.75).setFill()
            NSRect(x: x - 1, y: 0, width: 2, height: bounds.height).fill()
        }
    }
}

final class RowView: NSStackView {
    let name = label(12), pct = label(15, .semibold), bar = BarView(), reset = label(10, color: .secondaryLabelColor)
    let pace = label(10, color: .secondaryLabelColor)
    init(title: String) {
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 5
        name.stringValue = title
        pct.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        let top = NSStackView(views: [name, NSView(), pct])
        top.orientation = .horizontal; top.alignment = .firstBaseline
        addArrangedSubview(top); addArrangedSubview(bar); addArrangedSubview(reset); addArrangedSubview(pace)
        setCustomSpacing(2, after: reset)
        top.widthAnchor.constraint(equalToConstant: 218).isActive = true
        bar.widthAnchor.constraint(equalToConstant: 218).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ w: Window?) {
        pct.stringValue = w == nil ? "–" : "\(Int(w!.percent.rounded()))%"
        bar.percent = w?.percent ?? 0
        bar.marker = w?.elapsed
        reset.stringValue = resetText(w?.resetsAt)
        switch w?.pace {
        case .end(let p)?: pace.stringValue = L.paceEnd(p); pace.textColor = .secondaryLabelColor
        case .out(let s)?: pace.stringValue = L.paceOut(s); pace.textColor = .systemOrange
        case nil: pace.stringValue = ""
        }
        pace.isHidden = pace.stringValue.isEmpty
    }
}

final class PanelView: NSStackView {
    let plan = label(10, .medium), five = RowView(title: L.session), week = RowView(title: L.week)
    let model = label(10, color: .secondaryLabelColor)
    let status = label(11, color: .secondaryLabelColor)
    init() {
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 14
        edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        let title = label(13, .semibold); title.stringValue = "Claude"
        let head = NSStackView(views: [title, NSView(), plan])
        head.orientation = .horizontal
        status.maximumNumberOfLines = 3
        status.preferredMaxLayoutWidth = 218
        status.lineBreakMode = .byWordWrapping
        for v in [head, five, week, model, status] { addArrangedSubview(v) }
        head.widthAnchor.constraint(equalToConstant: 218).isActive = true
        render(nil, nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    func render(_ u: Usage?, _ e: UsageError?) {
        plan.stringValue = u?.plan ?? ""
        plan.isHidden = u == nil
        five.isHidden = u == nil; week.isHidden = u == nil
        five.set(u?.fiveHour); week.set(u?.sevenDay)
        model.stringValue = L.model + (u?.model.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? L.defaultModel)
        model.isHidden = u == nil
        status.stringValue = e?.message ?? (u == nil ? L.loading : "")
        status.textColor = e == nil ? .secondaryLabelColor : .systemRed
        status.isHidden = status.stringValue.isEmpty
    }
}

// MARK: - App

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let panel = PanelView()
    var timer: Timer?
    var menuOpen = false
    var lastFetch = Date.distantPast
    var pausedUntil = Date.distantPast // set when the API rate-limits us
    var usage: Usage?
    var error: UsageError?

    func applicationDidFinishLaunching(_ n: Notification) {
        let content = NSMenuItem()
        panel.setFrameSize(panel.fittingSize)
        content.view = panel
        menu.addItem(content)
        menu.addItem(.separator())
        let refreshItem = NSMenuItem(title: L.refresh, action: #selector(forceRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        menu.addItem(NSMenuItem(title: L.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        item.menu = menu

        if let b = item.button {
            b.title = "…"
            b.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        }
        refresh()
        // every minute, with 10 s tolerance so macOS can coalesce wake-ups
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.autoRefresh() }
        }
        timer?.tolerance = 10
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(autoRefresh), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc func mouseEntered(with e: NSEvent) { if !menuOpen { item.button?.performClick(nil) } }
    @objc func forceRefresh() { refresh() }
    @objc func autoRefresh() { if Date() >= pausedUntil { refresh() } }

    func refresh() {
        lastFetch = Date()
        Task {
            do { usage = try await fetchUsage(); error = nil }
            catch UsageError.rateLimited(let wait) {
                pausedUntil = Date().addingTimeInterval(wait)
                error = usage == nil ? .network : nil // keep showing the last known value
            }
            catch { self.error = (error as? UsageError) ?? .network }
            update()
        }
    }

    func menuWillOpen(_ m: NSMenu) {
        menuOpen = true
        if Date().timeIntervalSince(lastFetch) > 15 { autoRefresh() }
    }
    func menuDidClose(_ m: NSMenu) { menuOpen = false }

    func update() {
        panel.render(usage, error)
        panel.setFrameSize(panel.fittingSize)
        if let p = usage?.fiveHour?.percent { item.button?.title = "\(Int(p.rounded()))%" }
        else { item.button?.title = error == nil ? "…" : "!" }
    }
}

#if SNAPSHOT
// Renders the panel with sample data to a PNG (used for the README screenshot).
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let panel = PanelView()
    let soon = Date().addingTimeInterval(2 * 3600 + 14 * 60), later = Date().addingTimeInterval(3 * 86400 + 5 * 3600)
    panel.render(Usage(plan: "Max", fiveHour: Window(percent: 62, resetsAt: soon, length: 5 * 3600), sevenDay: Window(percent: 18, resetsAt: later, length: 7 * 86400), model: "opus"), nil)
    panel.setFrameSize(panel.fittingSize)
    let pad: CGFloat = 20, size = NSSize(width: panel.frame.width + pad * 2, height: panel.frame.height + pad * 2)
    let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
    bg.material = .menu; bg.state = .active
    panel.setFrameOrigin(NSPoint(x: pad, y: pad))
    bg.addSubview(panel)
    win.contentView = bg
    win.appearance = NSAppearance(named: .darkAqua)
    win.orderFront(nil)
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    let rep = bg.bitmapImageRepForCachingDisplay(in: bg.bounds)!
    bg.cacheDisplay(in: bg.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
#else
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
#endif
