import Foundation
import OhmMemory

/// Where dictated words are about to go, as far as Ohm may know.
struct OhmVoiceContext: Equatable, Sendable {
    // MARK: - Variables

    var app = ActivityApp(bundleID: "", name: "")
    var pid: pid_t?
    var title = ""
    var address: String?
    /// The text selected there, read only for a mode that uses what is on screen.
    var selection: String?
    /// Whether it is a Private Space or a Locked Space, of which nothing is read, kept or handed to a model.
    var isClosed = false

    var host: String? { address.flatMap(ActivityWatcherExclusion.normalizedDomain) }
}

/// How dictated words are written down. The built-in modes shape text by themselves, and every mode but Raw can tell a
/// model what to do with it.
struct OhmVoiceMode: Identifiable, Codable, Sendable {
    // MARK: - Types

    private enum CodingKeys: String, CodingKey { case id, name, instructions, triggers }

    typealias Shape = @Sendable (_ clean: String, _ writer: OhmVoiceFormatter) -> String

    // MARK: - Static Variables

    static let raw = OhmVoiceMode(
        id: "raw", name: String(localized: "Voice to Text"), symbol: "waveform", instructions: "", isVerbatim: true)
    static let clean = OhmVoiceMode(
        id: "clean", name: String(localized: "Clean"), symbol: "sparkle",
        instructions: "Fix punctuation, capitalization and grammar. Remove filler words, repeats and false starts. "
            + "Where the speaker corrects themselves, keep only the correction. Keep their words, tone and language.")
    static let message = OhmVoiceMode(
        id: "message", name: String(localized: "Message"), symbol: "bubble.left",
        instructions: "Write a short, natural chat message. Keep the speaker's tone. No greeting or sign-off unless "
            + "it was spoken.",
        triggers: [
            "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp",
            "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop", "com.microsoft.teams2", "app.slack.com",
            "discord.com", "web.whatsapp.com", "web.telegram.org", "messenger.com", "teams.microsoft.com",
            "chat.google.com",
        ]
    ) { $1.message($0) }
    static let mail = OhmVoiceMode(
        id: "mail", name: String(localized: "Mail"), symbol: "envelope",
        instructions: "Write an email body with a greeting, short paragraphs and a sign-off. Use only names and facts "
            + "that were spoken or that the context gives. No subject line.",
        triggers: [
            "com.apple.mail", "com.microsoft.Outlook", "com.readdle.SparkDesktop", "mail.google.com",
            "outlook.live.com", "outlook.office.com", "mail.proton.me", "app.fastmail.com", "mail.superhuman.com",
        ]
    ) { $1.mail($0) }
    static let note = OhmVoiceMode(
        id: "note", name: String(localized: "Note"), symbol: "list.bullet",
        instructions: "Write concise Markdown bullets. Put anything to be done under a line \"Action items\" as "
            + "\"- [ ]\" tasks. Add nothing that was not said.",
        triggers: ["com.apple.Notes", "md.obsidian", "net.shinyfrog.bear", "notion.id", "notion.so"]
    ) { $1.note($0) }
    static let smart = OhmVoiceMode(
        id: "super", name: String(localized: "Super"), symbol: "sparkles",
        instructions: "Write what the speaker wants to appear at their cursor, in the form the app and window call "
            + "for: a message, an email, a note, a commit message, code comments or plain prose. When they ask for a "
            + "change to the selected text or a reply to it, answer with that. The speaker is the one who writes, and a "
            + "reply is addressed to whoever wrote the selected text. Spell names as the context does.",
        readsScreen: true
    ) { $1.fitted($0) }
    static let builtIn = [raw, clean, message, mail, note, smart]

    // MARK: - Variables

    let id: String
    var name: String
    var symbol = "slider.horizontal.3"
    /// What a model is told to do with the words.
    var instructions: String
    /// The apps, by bundle identifier or name, and websites that choose this mode.
    var triggers: [String] = []
    /// Whether only the person's own replacements change the words.
    var isVerbatim = false
    /// Whether it uses the window's title and the selected text.
    var readsScreen = false
    /// What it makes of cleaned-up words without a model.
    var shape: Shape = { clean, _ in clean }

    // MARK: - Actions - Choosing

    static func custom() -> OhmVoiceMode {
        OhmVoiceMode(
            id: UUID().uuidString, name: String(localized: "New Mode"),
            instructions: String(localized: "Describe how to write what you say."))
    }

    /// Whether `context` is in one of the mode's apps or on one of its websites.
    func isTriggered(by context: OhmVoiceContext) -> Bool {
        let app = [context.app.bundleID, context.app.name].map { $0.lowercased() }.filter { !$0.isEmpty }
        return triggers.contains { trigger in
            let name = trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if app.contains(name) { return true }
            // A name without a dot is an app's, never every website that ends in it.
            guard let host = context.host, name.contains("."),
                let site = ActivityWatcherExclusion.normalizedDomain(name)
            else { return false }
            return host == site || host.hasSuffix("." + site)
        }
    }
}

extension OhmVoiceMode: Hashable {
    static func == (first: Self, second: Self) -> Bool {
        (first.id, first.name, first.instructions, first.triggers)
            == (second.id, second.name, second.instructions, second.triggers)
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
