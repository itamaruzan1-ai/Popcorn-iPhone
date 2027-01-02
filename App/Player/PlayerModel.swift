import AVFoundation
import MediaPlayer
import SwiftUI
import VideoToolbox
import Translation

/// The owner's choices for the player.
enum Prefs {
    private static var d: UserDefaults { .standard }
    static var language: String { d.string(forKey: "subtitleLanguage") ?? "he" }            // "" for none
    static var auto: Bool { d.object(forKey: "autoSource") as? Bool ?? true }
    static var most: Int { d.object(forKey: "mostLines") as? Int ?? 2160 }
    static var mostMobile: Int { d.object(forKey: "mostLinesMobile") as? Int ?? 1080 }
    static var jump: Double { Double(d.object(forKey: "jump") as? Int ?? 10) }
    static var next: Bool { d.object(forKey: "autoNext") as? Bool ?? true }
    static var skips: Bool { d.object(forKey: "skipIntro") as? Bool ?? true }
    static var sync: Bool { d.object(forKey: "autoSync") as? Bool ?? true }
    static var original: Bool { d.object(forKey: "originalSound") as? Bool ?? true }
    static var floats: Bool { d.object(forKey: "autoFloat") as? Bool ?? true }
    static var behind: Bool { d.object(forKey: "playBehind") as? Bool ?? false }
}

struct PlayRequest: Identifiable, Equatable {
    let match: MediaMatch
    var episode: Episode?
    var choose = false                  // show the sources first
    var at: Double? = nil               // from the TV: the moment, and the very source that played there
    var source: Source? = nil
    let id = UUID()
}

/// Only what changes many times a second, so that the rest of the page isn't drawn again with it.
@MainActor
final class PlayerClock: ObservableObject {
    @Published var time = 0.0
    @Published var buffered = 0.0
    @Published var speed = 0.0                  // bytes a second
    @Published var filled = 0                   // percent, while it waits
    @Published var words = ""
    @Published var above = ""                   // what asks to stand at the head of the picture
}

/// One sitting: finds the sources, starts the best one, goes to another when it fails, and remembers where it stopped.
@MainActor
final class PlayerModel: ObservableObject {
    /// Why nothing plays. That there is no source yet (the first two) is not a failure, and trying at once again doesn't help there.
    enum Fault { case missing, torrents, silent, unknown, offline, setup, unplayable }
    @Published private(set) var fault: Fault?
    var known: [String] { ids }                                 // as the add-ons know what was asked for
    enum Stage: Equatable { case looking, choosing, starting, on, trouble(String) }

    @Published private(set) var match: MediaMatch
    @Published private(set) var episode: Episode?
    @Published private(set) var stage: Stage = .looking
    @Published private(set) var sources: [Source] = []
    enum Net { case fine, weak, gone }
    @Published private(set) var net = Net.fine                  // the network itself, whatever the source is
    @Published private(set) var pending = 0                     // add-ons that haven't answered yet
    @Published private(set) var remark: String?                 // a passing word: "עובר למקור הבא"
    @Published private(set) var tried = 0                       // how many sources were started this time
    @Published private(set) var source: Source?
    @Published private(set) var engine: (any PlayerEngine)?
    @Published private(set) var length = 0.0
    @Published private(set) var paused = false
    @Published private(set) var waiting = true
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var outer: [OuterSubtitle] = []
    @Published private(set) var picked: OuterSubtitle?
    @Published private(set) var next: Episode?
    /// The opening that is on now, and can be skipped.
    @Published private(set) var skip: Skips.Span?
    private var spans: [Skips.Span] = [], spansAsked = false, passed: Skips.Span?
    func skipIt() { guard let s = skip else { return }; passed = s; skip = nil; seek(s.to) }
    @Published private(set) var upNext: Int?        // seconds until the next episode begins, near the end of this one
    private var stays = false                       // "not now": it ends here
    @Published var closing = false
    /// 0 the whole picture, 1 fills the screen, 2 also over the black that is part of the film.
    @Published var size = 0 { didSet { engine?.fill(size > 0, whole: size > 1) } }
    @Published var rate = 1.0 { didSet { engine?.speed(rate); tellPhone() } }
    @Published private(set) var floating = false
    @Published private(set) var standing = false        // the app is being left: the words are already in the small frames
    @Published private(set) var wordsHere = 0           // counts the files of words that were loaded
    @Published private(set) var synced = false          // by itself, from the track inside the video
    @Published var delay = 0.0 { didSet { engine?.subtitles(style, delay: delay) } }
    @Published var style = SubtitleStyle.saved {
        didSet {
            SubtitleStyle.saved = style
            engine?.subtitles(style, delay: delay)
            (engine as? MPVEngine)?.words(clock.words)
        }
    }
    let clock = PlayerClock()
    let glimpse = Glimpse()
    enum Fitting: Equatable { case idle, working, done(Double), none(String) }
    @Published private(set) var fitting = Fitting.idle
    @Published private(set) var seasons: [Int] = []

    private var ids: [String] = []
    private var cues: [Cue] = []
    @Published private var files: [String: [Cue]] = [:]     // those that were read already, and are good
    private var tongues: [String: String] = [:]             // what they are really written in
    private var prints: [String: Int] = [:]
    private var vetting: Task<Void, Never>?
    @Published private(set) var vetted = false              // all that matters was read
    @Published private(set) var advised: String?            // what was chosen as the best for this file
    @Published var styling = false                          // the page of how the words look is open
    private var searching: Task<Void, Never>?   // for the words that fit best
    private var compared = 0                      // how often others were compared with what is heard
    private var plainCues: [Cue] = []           // as they are in the file
    private var placed: [Int]?                  // which line of the file each of `cues` is, once they were put in time
    private var timeline: (id: String, lines: [Timeline.Reference])?
    private var fitter: Task<Void, Never>?
    private var stalls: [Date] = []
    private var shifted = Date.distantPast      // the picture went to the floating window, or came back from it
    /// The source whose words are translated, or were. Whoever translates has no better one to go to, so from then on nothing but the owner's own hand changes it.
    private var rooted: String?
    private var anchored: Bool { rooted != nil && rooted == source?.id }
    private var returns = 0                     // how many times in a row it was opened again
    private var second: [String: Date] = [:]    // sources that got another chance after they had played well
    private var measured = 0
    private var told = Date.distantPast
    private var heavy: (rate: Double, kind: AddonKind, at: Date)?         // bytes a second that the network couldn't carry
    private var lowered = false                 // it really stopped here, and went down. Only this sitting knows it: the next film begins at the best again
    private var failed = Set<String>()
    private var apart = Set<String>()           // sources that Apple's player refused
    private var group: String?                  // the release that played last
    private var original = ""                   // the language the film was made in
    private var minutes: Int?                   // how long it should be
    private var names: [String] = []            // how the film is called, in every language that is known
    private var israeli = false                 // made in Israel, also together with others
    private var root: [String] = []             // the ids without the episode
    private var unanswered = Set<String>()      // add-ons
    private var answers: [String: [Source]] = [:]   // by add-on, as they came
    private var order: [String] = []
    private var checked = Set<String>()         // add-ons whose files were compared with the film and put in order
    private var late = false                    // the preferred add-on had its time
    private var patience: Task<Void, Never>?
    private var hand: (from: String, dub: Bool)?    // what was chosen by hand, for the episodes that follow
    private var held: Double?                   // where to go on once a source is found
    private var warmed = false
    private static var facts: [String: [String: Any]] = [:]     // what TMDB said, so that the next episode doesn't ask again
    private var notices = 0                     // sources that gave a short clip with a message
    private var foreign: Source?                // plays, but only dubbed; for when there is nothing better
    private var ownChoice = false               // this source was chosen by hand
    private var soundSet = false
    private var asked = false                   // the add-ons said which words they have
    private var begunAt = 0.0
    private var begun = Date()
    private var work: Task<Void, Never>?
    private var guardian: Task<Void, Never>?
    private var doubting: Task<Void, Never>?    // the network is being asked, before a source is blamed
    private var calm = Date.distantPast         // until then nothing is changed again only because it is slow
    private var waits = 0                       // how many times a slow start got more time
    private var words: Task<Void, Never>?
    private var rematch: OuterSubtitle?         // what was shown over the source before this one
    private var chosenWords = false             // by hand: nothing is chosen instead
    @Published private(set) var broken: [String: String] = [:]      // files of words that didn't open, and why
    private var lastNotice = -1.0
    private var goal: Double?                   // where a seek is on its way to
    private var goalSet = Date()
    private var lines: [Double] = []            // when lines inside the video began
    private var byHand = false                  // the owner set the time himself
    private var floatSoon = false
    private var last = Date()
    private var unsaved = 0.0
    private var listeners: [NSObjectProtocol] = []

    init(_ r: PlayRequest) {
        match = r.match
        episode = r.episode
        open(choose: r.source == nil && (r.choose || !Prefs.auto), from: r.at, given: r.source)
        phone()
        PlayerCenter.shared.model = self
    }

    var type: String { match.type }
    var title: String { match.title }
    var subtitle: String? { episode.map { e in [e.label, e.name].compactMap { $0 }.joined(separator: " · ") } }
    var isTV: Bool { type == "series" }

    // MARK: finding

    private func open(choose: Bool, from: Double? = nil, given sent: Source? = nil) {
        // What is on the phone is played from there, unless another source was asked for.
        let given = sent ?? (choose || (isTV && episode == nil) ? nil : Downloads.shared.source(match, episode))
        work?.cancel()
        patience?.cancel()
        doubting?.cancel()
        doubting = nil
        if hand == nil, RuleBook.shared[match] == .auto, let m = Liked.mark(match), let a = AddonStore.shared.addons.first(where: { $0.on && $0.name == m.addon }) { hand = (a.id, m.dub) }
        stage = .looking
        fault = nil
        spans = []; spansAsked = false; passed = nil; skip = nil
        unanswered = []
        answers = [:]
        checked = []
        late = false
        held = from
        warmed = false
        sources = []
        failed = []
        tried = 0
        notices = 0
        foreign = nil
        outer = []
        picked = nil
        cues = []
        files = [:]
        tongues = [:]
        prints = [:]
        advised = nil
        vetted = false
        vetting?.cancel()
        searching?.cancel()
        compared = 0
        next = nil
        chosenWords = false
        broken = [:]
        rematch = nil
        weighing?.cancel()
        poor = nil
        suggests = false
        asksDone = false
        clearMaking()
        lines = []
        byHand = false
        synced = false
        delay = 0
        clock.words = ""
        clock.above = ""
        if let given { play(given, from: from, chosen: true) }          // it plays at once, and the rest is looked for meanwhile
        if NetState.shared.mobile { Task { _ = await NetState.shared.measure(match.poster) } }      // so that the first choice already fits
        work = Task {
            guard AddonStore.shared.addons.contains(where: \.on) else {
                if given?.isLocal == true { return seekWords() }
                fault = .setup
                stage = .trouble("עוד אין תוספים. מוסיפים אותם בהגדרות של פופקורן.")
                return
            }
            if isTV && episode == nil {
                episode = await start()
                if !choose, given == nil, source == nil, let s = Downloads.shared.source(match, episode) { play(s, from: from, chosen: true) }
            }
            if source?.isLocal == true { seekWords() }
            async let facts: Void = about()
            let known = await number()
            await facts
            guard let imdb = known else {
                if source?.isLocal == true { if let e = episode { next = Downloads.shared.after(match, e) }; return }       // no network, and none is needed
                return await giveUp("לא הצלחתי לזהות את הכותר. כדאי לבדוק את החיבור.", .unknown, choose: choose)
            }
            root = [imdb.hasPrefix("tt") ? imdb : nil, match.tmdb.map { "tmdb:\($0)" }].compactMap { $0 }
            ids = numbers(episode)
            if let e = episode { Task { next = await after(e) } }
            if given != nil, source == given, given?.isLocal != true { seekWords() }
            unanswered = Set(AddonStore.shared.addons.filter { $0.on && $0.pick("stream", type: type, from: ids) != nil }.map(\.id))
            pending = unanswered.count
            if !choose { bePatient() }
            var torrents = 0, silent: [String] = []
            order = AddonStore.shared.addons.map(\.id)
            await AddonStore.shared.sources(type: type, ids: ids) { [weak self] a in
                guard let self, !Task.isCancelled else { return }
                pending -= 1
                unanswered.remove(a.addon.id)
                torrents += a.torrents
                if a.failed { silent.append(a.addon.name) }
                answers[a.addon.id] = a.sources
                sources = order.flatMap { self.answers[$0] ?? [] }
                if choose { if !sources.isEmpty && stage == .looking { stage = .choosing } }
                // What comes after a source began to play only joins the list.
                else if stage == .looking, let s = best() { play(s, from: held) }
                if stage != .looking { steps.forEach(check) }       // the film is on its way: now there is time to put the list in order
            }
            guard !Task.isCancelled else { return }
            Offers.shared.note(match, episode, sources, names: names)
            guard stage == .looking else { return pending = 0 }
            pending = 0
            unanswered = []
            if let s = best() { play(s, from: held) } else {
                await giveUp(!silent.isEmpty ? "אין תשובה מ-\(silent.joined(separator: ", "))"
                             : torrents > 0 ? "יש רק מקורות טורנט, והם לא נתמכים" : "לא נמצאו מקורות",
                             // One that only says something in the form of a source is no source.
                             !silent.isEmpty ? .silent : sources.contains { !$0.facts.fake } ? .unplayable : torrents > 0 ? .torrents : .missing, choose: choose)
            }
        }
    }

    /// Without a network nothing is found, and that says nothing about the film. It is looked for again by itself when the network is back.
    private func giveUp(_ why: String, _ what: Fault, choose: Bool) async {
        guard !Task.isCancelled else { return }
        if await NetState.shared.measure(match.poster) != nil {
            if !Task.isCancelled { fault = what; stage = .trouble(why) }
            return
        }
        guard !Task.isCancelled else { return }
        net = .gone
        fault = .offline
        stage = .trouble("אין אינטרנט")
        await NetState.shared.back(match.poster)
        guard !Task.isCancelled else { return }
        net = .fine
        open(choose: choose, from: held)
    }

    private func numbers(_ e: Episode?) -> [String] { root.map { r in r + (e.map { ":\($0.season):\($0.number)" } ?? "") } }

    /// The preferred add-on has so long to answer. After that whatever there is may play.
    private func bePatient() {
        guard Prefs.smart else { return }
        patience = Task {
            try? await Task.sleep(nanoseconds: UInt64(Prefs.patience * 1_000_000_000))
            guard !Task.isCancelled else { return }
            late = true
            if stage == .looking, let s = best() { play(s, from: held) }
        }
    }

    /// Telegram is searched by name, so another film or episode may come up. The right one first, and of it the best picture.
    /// Only when a source of it is about to be chosen: where AIOStreams comes first this never happens before the film starts.
    private func check(_ step: Step) {
        let new = step.from.subtracting(checked).filter { answers[$0]?.first?.kind == .telegram }
        guard !new.isEmpty else { return }
        for a in new { answers[a] = judged(answers[a] ?? []) }
        checked.formUnion(new)
        sources = order.flatMap { answers[$0] ?? [] }
    }
    private func judged(_ list: [Source]) -> [Source] {
        Naming.ordered(list.map { s in
            var s = s
            s.verdict = Naming.check(s.file, names: names, year: match.year.flatMap { Int($0.prefix(4)) }, season: episode?.season, episode: episode?.number)
            return s
        })
    }

    /// By hand. The same add-on, and the same kind of sound, goes on in the next episodes.
    /// From the list, by hand. If it is still on after a few minutes, it is liked.
    func chose(_ s: Source) {
        let other = source != s
        take(s)
        guard other else { return }
        liking?.cancel()
        liking = Task {
            var minutes = 0.0
            while minutes < 5 {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, source == s else { return }
                if stage == .on, !paused, !waiting { minutes += 0.25 }
            }
            Liked.learn(match, s)
        }
    }
    private var liking: Task<Void, Never>?

    func take(_ s: Source) {
        moment = s.facts.dub && source?.facts.dub != true ? .hebrew : nil
        hand = (s.from, s.facts.dub)
        patience?.cancel()
        // A dubbed file from the list gets the better picture too. Only who goes back from that picture to the file itself wants it as it is.
        if mixed, mix?.voice == s { unmixed.insert(s.id) } else { unmixed.remove(s.id) }
        mix = nil
        play(s, chosen: true)
    }

    // MARK: the languages of the sound

    private static let unsaid: Set<String> = ["", "und", "mul", "mis", "zxx", "qaa"]
    private var voice: String?                  // chosen by hand among the sounds of a file, for the episodes that follow
    private func best(_ l: String) -> Track? {
        let all = tracks.filter { $0.kind == .audio && !$0.extra && Language.plain($0.language) == l }
        guard let top = all.max(by: { $0.worth < $1.worth }) else { return nil }
        return all.first { $0.on && $0.worth == top.worth } ?? all.first { $0.worth == top.worth }
    }

    struct Voice: Identifiable {
        let id: String, name: String, more: String, on: Bool
        let pick: () -> Void
    }
    /// The language the film was made in, the Hebrew dub and the English one: three at the most, wherever each of them is.
    var voices: [Voice] {
        let all = tracks.filter { $0.kind == .audio && !$0.extra }, dub = isDubbed
        let first = original.isEmpty ? (dub ? "" : all.first(where: { !Self.unsaid.contains($0.language) })?.language ?? "") : original
        var out: [Voice] = []
        func said(_ s: Source?) -> [String] { [s?.facts.quality, s?.kind == .telegram ? "מטלגרם" : s?.addon].compactMap { $0 } }
        // As it was made.
        let own = first == "he" ? "עברית (מקורית)" : first.isEmpty ? "שמע מקורי" : Language.name(first) + (original.isEmpty ? "" : " (מקורית)")
        if dub, first != "he" {
            out.append(Voice(id: "original", name: own, more: mixed ? (first.isEmpty ? "" : best(first)?.format ?? "") : (undubbed?.facts.quality).map { "וידאו \($0)" } ?? "", on: false) { [weak self] in self?.voice = nil; self?.playUndubbed() })
        } else if let t = best(first) ?? all.first(where: { Self.unsaid.contains($0.language) }) {
            // The file itself doesn't say what it speaks. Then it is not promised.
            let said = !Self.unsaid.contains(t.language) || first.isEmpty
            out.append(Voice(id: "original", name: said ? own : Language.name(first) + " (כנראה)", more: said ? t.format : [t.format, "השפה לא רשומה בקובץ"].filter { !$0.isEmpty }.joined(separator: " · "), on: t.on) { [weak self] in self?.speak(t, nil) })
        }
        // Dubbed to Hebrew: inside this very file, or in one of its own.
        if first != "he" {
            if dub {
                let t = all.first(where: \.on)
                out.append(Voice(id: "he", name: "עברית (דיבוב)", more: ((mixed ? [] : [t?.format ?? ""]) + (mixed ? ["על תמונת \(source?.facts.quality ?? "המקור")"] : said(source))).filter { !$0.isEmpty }.joined(separator: " · "), on: true) {})
            } else if let t = best("he") {
                out.append(Voice(id: "he", name: "עברית (דיבוב)", more: t.format, on: t.on) { [weak self] in self?.speak(t, "he") })
            } else if let d = dubbed {
                var same = false
                if Prefs.mix, let s = source, case .fits? = Mix.known(s, d) { same = true }
                out.append(Voice(id: "he", name: "עברית (דיבוב)", more: same ? "אותה תמונה · \(source?.facts.quality ?? "")" : (["וידאו \(d.facts.quality ?? "אחר")"] + said(d).suffix(1)).joined(separator: " · "), on: false) { [weak self] in self?.playDubbed() })
            }
        }
        if first != "en", !mixed, let t = best("en") {
            out.append(Voice(id: "en", name: "אנגלית (דיבוב)", more: t.format, on: t.on && !dub) { [weak self] in self?.speak(t, "en") })
        }
        return out
    }
    /// Files that say nothing of their language, or say it wrong, and were heard to speak another one.
    private static var wrongSound = Set(UserDefaults.standard.stringArray(forKey: "wrongSound") ?? [])
    private static func mark(of s: Source) -> String { s.hash ?? s.file + "|\(s.bytes ?? 0)" }
    var mayBeForeign: Bool { source != nil && !isDubbed && !original.isEmpty }
    /// "This isn't the language it says": never again by itself, and now the next one, from the same minute.
    func heardForeign() {
        guard mayBeForeign, let s = source else { return }
        Self.wrongSound.insert(Self.mark(of: s))
        UserDefaults.standard.set(Array(Self.wrongSound.suffix(400)), forKey: "wrongSound")
        failed.insert(s.id)
        let plan = Step.plan(AddonStore.shared.addons.filter(\.on).map { ($0.id, $0.kind) }, rule: .auto, israeli: israeli, tv: isTV, hand: nil)
        plan.forEach(check)
        guard let n = plan.lazy.compactMap({ self.pick($0, dubs: false) }).first else { return say("לא נמצא מקור אחר ב\(Language.name(original)). אפשר לבחור ב\"מקורות\"") }
        take(n)
        way = "עובר למקור אחר ב\(Language.name(original))…"
    }

    private func speak(_ t: Track, _ l: String?) {
        voice = l
        pick(t)
        Buzz.shared.play(l == "he" ? .hebrew : .original)
    }

    // MARK: the Hebrew dub

    private var undubbed: Source?               // what played before the dub, to go back to
    /// What the owner asked for, said while it loads. It isn't "another try".
    @Published private(set) var way: String?
    /// What the hand feels when it begins, instead of the usual landing.
    private(set) var moment: Buzz.Pattern?
    var isDubbed: Bool { mixed || source?.facts.dub == true }
    /// The picture of one file with the Hebrew of another.
    @Published private(set) var mix: Mix?
    var mixed: Bool { mix != nil && mix?.film == source }
    private var mixing: Task<Void, Never>?
    private var unmixed = Set<String>()         // dubbed files for which it was tried this time
    /// The best dubbed file of exactly this film or episode, by the same rules as the automatic choice. Only when its own name says so,
    /// and never for what was made in Hebrew.
    var dubbed: Source? {
        guard original != "he" else { return nil }
        let telegram = Set(AddonStore.shared.addons.filter { $0.on && $0.kind == .telegram && checked.contains($0.id) }.map(\.id))
        return telegram.isEmpty ? nil : pick(Step(from: telegram, dub: true), sure: true)
    }
    /// From the same minute. The next episodes go on in Hebrew too.
    func playDubbed() {
        guard !isDubbed, let s = dubbed else { return }
        undubbed = source
        let there = source, at = clock.time
        take(s)
        unmixed.remove(s.id)
        way = "עובר לדיבוב עברי…"
        moment = .hebrew
        // It was already found where these two meet: the picture stays, and only the voices change.
        if let there, Prefs.mix, case .fits(let later)? = Mix.known(there, s) { put(Mix(film: there, voice: s, later: later), at: at) }
    }
    func playUndubbed() {
        guard isDubbed else { return }
        if mixed, let film = source {
            mix = nil
            take(film)
            way = "חוזר לשמע המקורי…"
            moment = .original
            return
        }
        let there = undubbed.flatMap { u in sources.first { $0.id == u.id && !failed.contains($0.id) } }
        let plan = Step.plan(AddonStore.shared.addons.filter(\.on).map { ($0.id, $0.kind) }, rule: .auto, israeli: israeli, tv: isTV, hand: nil)
        guard let s = there ?? plan.lazy.compactMap({ self.pick($0, dubs: false) }).first else { return say("לא נמצא מקור עם השמע המקורי") }
        take(s)
        way = "חוזר לשמע המקורי…"
        moment = .original
    }

    // MARK: the dub over a better picture

    /// The dubbed file plays, and meanwhile it is laid over the best other file of the same film. When they are the very same cut, the picture of that one takes over.
    private func seekPicture() {
        guard Prefs.mix, mixing == nil, stage == .on, !paused, let d = source, d.facts.dub, !d.isLocal, !mixed, !unmixed.contains(d.id), length > 600, unanswered.isEmpty,
              Date().timeIntervalSince(begun) > 8, clock.buffered - clock.time > 20, !NetState.shared.mobile, net == .fine, !floating else { return }
        unmixed.insert(d.id)
        let plan = Step.plan(AddonStore.shared.addons.filter(\.on).map { ($0.id, $0.kind) }, rule: .auto, israeli: israeli, tv: isTV, hand: nil)
        guard let f = plan.lazy.compactMap({ self.pick($0, dubs: false) }).first, !f.facts.dub, !f.facts.slow, f.verdict != .wrong, f.facts.lines > max(d.facts.lines, 720) || (f.facts.lines == 2160 && d.facts.lines < 2160),
              Mix.headers(f, d) != nil else { return }
        switch Mix.known(f, d) {
        case .never?: return
        case .fits(let later)?: return put(Mix(film: f, voice: d, later: later), at: clock.time - later)
        case nil: break
        }
        // Up to some 300 MB go into it. A very heavy file is asked at fewer places.
        let heavy = rate(f) ?? 0, points = heavy > 7_000_000 ? 4 : 5, long = heavy > 9_000_000 ? 9.0 : 12.0, all = length
        mixing = Task {
            var dead = false
            let later = await Match.offset(film: { a, l in
                let x = await Listener.hear(f, from: a, long: l)
                if x.isEmpty { dead = true }
                return x
            }, dub: { a, l in
                let x = await Listener.hear(d, from: a, long: l)
                if x.isEmpty { dead = true }
                return x
            }, length: all, points: points, long: long)
            mixing = nil
            guard !Task.isCancelled else { return }
            if later != nil || !dead { Mix.remember(f, d, later) }          // a file that didn't answer says nothing
            guard let later, source == d, stage == .on, !floating, !closing else { return }
            put(Mix(film: f, voice: d, later: later), at: clock.time - later)
        }
    }
    private func put(_ m: Mix, at: Double) {
        guard !failed.contains(m.film.id) else { return }
        mix = m
        hand = (m.voice.from, true)         // the next episodes go on in Hebrew
        play(m.film, from: max(0, at), chosen: true)
        way = m.film.facts.lines == 2160 ? "אותו דיבוב, עכשיו על תמונת 4K…" : "אותו דיבוב, על תמונה טובה יותר…"
    }

    func again() { open(choose: false) }

    /// The episode to go on with: the one that was stopped, or the one opened last, or the first.
    private func start() async -> Episode? {
        guard let id = match.tmdb else { return nil }
        if let e = await GoOn.episode(match) { return e }
        let at = Episode(season: 1, number: 1)
        return await Episodes.load(show: id, season: at.season)?.first { $0.number == at.number } ?? at
    }

    private func known(_ path: String) async -> [String: Any]? {
        if let d = Self.facts[path] { return d }
        let d = await TMDB.get(path)
        if Self.facts.count > 60 { Self.facts = [:] }
        Self.facts[path] = d
        return d
    }

    private func number() async -> String? {
        if let i = match.imdb { return i }
        guard let id = match.tmdb else { return nil }
        for _ in 0..<2 {
            if let d = await known("/\(isTV ? "tv" : "movie")/\(id)/external_ids") { return d["imdb_id"] as? String ?? "tmdb" }
        }
        return nil
    }

    /// The language it was made in and its length: by these a dubbed source, or one that isn't the film at all, gives itself away.
    private func about() async {
        minutes = episode?.minutes
        original = ""
        israeli = false
        names = [match.title]
        guard let id = match.tmdb, let d = await known("/\(isTV ? "tv" : "movie")/\(id)") else { return }
        if minutes == nil { minutes = d["runtime"] as? Int ?? (d["episode_run_time"] as? [Int])?.first }
        if minutes ?? 0 < 1 { minutes = nil }
        original = Language.plain(d["original_language"] as? String ?? "")
        names += ["title", "name", "original_title", "original_name"].compactMap { d[$0] as? String }
        let countries = (d["origin_country"] as? [String] ?? []) + (d["production_countries"] as? [[String: Any]] ?? []).compactMap { $0["iso_3166_1"] as? String }
        israeli = countries.contains("IL")
        if isTV { seasons = Episodes.seasons(in: d) }
    }

    /// A few seconds that say "the file is still being downloaded" come in place of the film. No film is that short.
    private func isNotice(_ l: Double) -> Bool {
        l > 0 && l < (minutes.map { min(600, Double($0) * 60 * 0.35) } ?? (isTV ? 120 : 600))
    }

    private func after(_ e: Episode) async -> Episode? {
        guard let id = match.tmdb else { return nil }
        if let n = await Episodes.load(show: id, season: e.season)?.first(where: { $0.number == e.number + 1 }) { return n.aired ? n : nil }
        guard let n = await Episodes.load(show: id, season: e.season + 1)?.first else { return nil }
        return n.aired ? n : nil
    }

    private var steps: [Step] {
        Step.plan(AddonStore.shared.addons.filter(\.on).map { ($0.id, $0.kind) }, rule: RuleBook.shared[match], israeli: israeli, tv: isTV, hand: hand)
    }
    /// The owner asked for the Hebrew dub of this one.
    private func wanted(_ s: Source) -> Bool { s.facts.dub && (hand?.dub == true || (Prefs.smart && RuleBook.shared[match] == .dub)) }
    /// Its own text says that it has only another language.
    private func otherSound(_ s: Source) -> Bool {
        if !original.isEmpty, Self.wrongSound.contains(Self.mark(of: s)) { return true }       // the owner heard it
        return Prefs.original && !wanted(s) && !original.isEmpty && !s.facts.tongues.isEmpty && !s.facts.tongues.contains(original) && !s.facts.tongues.contains("*")
    }

    /// The next source to play, or none as long as it is worth waiting for a better add-on.
    private func best() -> Source? {
        let steps = steps, tired = tired
        let waits = stage == .looking && !late
        for s in steps {
            check(s)
            if let found = pick(s, without: tired) { return found }
            if waits && !s.from.isDisjoint(with: unanswered) { return nil }
        }
        guard unanswered.isEmpty else { return nil }
        for s in steps { if let found = pick(s) { return found } }
        // What is still on its way to the server, or speaks another language, waits for last.
        for s in steps { if let found = pick(s, last: true) { return found } }
        return nil
    }
    /// Add-ons of which three sources failed. The others get their turn.
    private var tired: Set<String> {
        Set(Dictionary(grouping: sources.filter { failed.contains($0.id) }, by: \.from).filter { $0.value.count >= 3 }.keys)
    }

    /// Inside one step the order is the add-on's own (Telegram's was made here): the same release as the last episode, else the first that this network can carry.
    private func pick(_ step: Step, without: Set<String> = [], last: Bool = false, sure: Bool = false, dubs: Bool = true) -> Source? {
        let most = NetState.shared.mobile ? min(Prefs.most, Prefs.mostMobile) : Prefs.most
        let all = sources.filter { s in
            step.from.contains(s.from) && !without.contains(s.from) && !failed.contains(s.id) && !s.facts.fake && s.verdict != .wrong
                && (!step.dub || s.facts.dub) && (dubs || !s.facts.dub) && (!sure || s.verdict == .right) && (last || (!s.facts.slow && (step.dub || !otherSound(s))))
        }
        let allowed = all.filter { $0.facts.lines <= most }, list = allowed.isEmpty ? all : allowed
        // The very one that was chosen for this title before, and watched; in a series the same release.
        if let m = Liked.mark(match), m.dub == step.dub || !step.dub {
            let mine = list.filter { $0.addon == m.addon && $0.facts.dub == m.dub }
            if let s = mine.first(where: { $0.file == m.file }) ?? mine.first(where: { $0.group != nil && $0.group == m.group && $0.facts.lines == m.lines }),
               !(lowered || NetState.shared.mobile) || fits(s) { return s }
        }
        if !NetState.shared.mobile, !lowered, let sure = list.map(\.verdict.rawValue).max() {
            // On Wi-Fi always the sharpest, and IMAX if there is one. What was measured before only says how large a file of that quality to take.
            let good = list.filter { $0.verdict.rawValue == sure }
            if let group, let s = good.first(where: { $0.group == group }) { return s }
            let top = good.map(\.facts.lines).max() ?? 0, sharp = good.filter { $0.facts.lines == top }
            let wide = Prefs.imax ? sharp.filter(\.facts.imax) : [], these = wide.isEmpty ? sharp : wide
            let able = these.filter(Self.runs), ours = able.isEmpty ? these : able, light = ours.filter(fits)
            guard !light.isEmpty else { return ours.min { (rate($0) ?? .infinity) < (rate($1) ?? .infinity) } }
            // Of the same picture the first in the add-on's order wins.
            return light.enumerated().max { (worth($0.element), -$0.offset) < (worth($1.element), -$1.offset) }?.element
        }
        let light = list.filter(fits)
        // Nothing is light enough: the lightest stops the least.
        guard !light.isEmpty else { return list.min { (rate($0) ?? .infinity) < (rate($1) ?? .infinity) } }
        if let group, let s = light.first(where: { $0.group == group && $0.verdict == light[0].verdict }) { return s }
        let first = light[0]
        if Prefs.imax, !first.facts.imax, let i = light.first(where: { $0.facts.imax && $0.facts.lines == first.facts.lines && $0.verdict == first.verdict }) { return i }
        return first
    }

    /// AV1 without a chip for it is worked out by the processor: in 4K it stutters, and heats the phone.
    private static let chip = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    private static func runs(_ s: Source) -> Bool { chip || s.facts.codec != "AV1" || s.facts.lines <= 1080 }
    /// How good it will look here, in megabits a second. More is better only up to what this screen can show; above that a file only heats the device and stops more.
    private func worth(_ s: Source) -> Double {
        guard let r = rate(s).map({ $0 * 8 / 1_000_000 }) else { return 0 }
        let most = (Pad.on ? 40.0 : 28) * (s.facts.lines >= 2160 ? 1 : 0.45)
        // H.265 and AV1 say in half the size what H.264 does.
        let real = s.facts.codec == "H.264" ? r * 0.6 : r
        return (r <= most ? real : most - (r - most)) + (s.facts.hdr != nil ? 4 : 0) + Liked.bonus(s)
    }

    private static func finest(_ list: [Source]) -> Source? {
        list.enumerated().max { a, b in
            (a.element.facts.lines, a.element.facts.imax ? 1 : 0, -a.offset) < (b.element.facts.lines, b.element.facts.imax ? 1 : 0, -b.offset)
        }?.element
    }

    /// What was seen to come through, on Wi-Fi and outside it apart, and from each kind of add-on: Telegram may be the slow one, not the network. Kept for a few hours.
    private static func carries(_ k: AddonKind) -> Double? {
        let d = UserDefaults.standard, k = (NetState.shared.mobile ? "carries2.mobile." : "carries2.wifi.") + k.rawValue
        guard let at = d.object(forKey: k + ".at") as? Date, Date().timeIntervalSince(at) < 4 * 3600 else { return nil }
        return d.object(forKey: k) as? Double
    }
    private static func carried(_ v: Double, _ k: AddonKind) {
        let d = UserDefaults.standard, k = (NetState.shared.mobile ? "carries2.mobile." : "carries2.wifi.") + k.rawValue
        d.set(v, forKey: k)
        d.set(Date(), forKey: k + ".at")
    }
    /// It will play without stopping, as far as is known. A film isn't even: its busy parts take more than its average.
    private func fits(_ s: Source) -> Bool {
        guard !tooHeavy(s) else { return false }
        if let w = NetState.shared.weak, let r = rate(s), r * 1.25 > w { return false }
        guard let r = rate(s), let c = Self.carries(s.kind) else { return true }
        return r * 1.35 < c
    }
    private func came(_ v: Double) {
        clock.speed = clock.speed == 0 ? v : clock.speed * 0.7 + v * 0.3
        measured += 1
        guard let k = source?.kind, measured >= 8, Date().timeIntervalSince(told) > 10 else { return }
        told = Date()
        if net == .weak, clock.buffered - clock.time > 45 { net = .fine; engine?.patient(4) }
        // With much ahead the film takes only what it needs, and that says nothing about what could come: a film in 1080p would then forbid every 4K.
        let known = Self.carries(k)
        if clock.buffered - clock.time > 15, clock.speed < known ?? .infinity { return }
        Self.carried(known.map { $0 * 0.6 + clock.speed * 0.4 } ?? clock.speed, k)
    }
    /// 0: it will stop, 1: just enough, 2: more than enough.
    var health: Int {
        guard let s = source, let r = rate(s), clock.speed > 0 else { return 2 }
        let ahead = clock.buffered - clock.time
        if ahead > 25 || clock.buffered > length - 5 || clock.speed > r * 1.35 { return 2 }
        return clock.speed > r ? 1 : 0
    }
    /// For whoever wants to know, in the list of sources.
    var loadedText: String {
        guard stage == .on else { return "" }
        let ahead = max(0, clock.buffered - clock.time)
        return [ahead >= 60 ? "נטענו \(Int(ahead / 60)) דק׳ קדימה" : "נטענו \(Int(ahead)) שנ׳ קדימה", clock.speed > 0 ? "\(Int(clock.speed * 8 / 1_000_000)) מגה לשנייה" : nil,
                source?.facts.seeds.map { "\($0) משתפים" }].compactMap { $0 }.joined(separator: " · ")
    }

    private func rate(_ s: Source) -> Double? {
        let seconds = length > 0 && s == source ? length : Double(minutes ?? (isTV ? 45 : 110)) * 60
        return s.bytes.flatMap { seconds > 0 ? Double($0) / seconds : nil }
    }
    /// For a while after a source kept stopping, others as large are not the first choice.
    private func tooHeavy(_ s: Source) -> Bool {
        guard let h = heavy, h.kind == s.kind, Date().timeIntervalSince(h.at) < 1200, let r = rate(s) else { return false }
        return r > h.rate * 0.7
    }

    /// The film stopped to load. Twice in two minutes means that this source is more than the network can carry.
    private func ranOut(_ speed: Double) {
        guard stage == .on, Date().timeIntervalSince(begun) > 8, Date().timeIntervalSince(goalSet) > 6, let s = source else { return }
        // It also stops for a moment when the picture moves between the page and the window. And with much ahead it isn't the network.
        guard Date().timeIntervalSince(shifted) > 15, clock.buffered - clock.time < 10 else { return }
        stalls = (stalls + [Date()]).filter { Date().timeIntervalSince($0) < 120 }
        guard stalls.count >= 2 else { return }
        stalls = []
        doubt(stalled: true)
    }

    /// Before a source is blamed, the network itself is asked. When it is the network, going from source to source helps nobody: once to a
    /// lighter one, if there is, and from then on the film stays, and collects more ahead before it goes on.
    /// `dead`: the engine gave up, so staying means starting again. `stalled`: it plays, and stops now and then.
    private func doubt(dead: Bool = false, stalled: Bool = false) {
        guard let s = source, doubting == nil || dead else { return }
        guardian?.cancel()
        doubting?.cancel()
        doubting = Task {
            let v = await NetState.shared.measure(match.poster)
            guard !Task.isCancelled, source == s else { return }
            doubting = nil
            let stuck = dead || waiting || stage == .starting
            guard let v else {
                guard stuck else { return }
                return await lost(s)
            }
            guard stuck || stalled else { return }
            let all = v + clock.speed, need = rate(s) ?? 0
            if v < NetState.plenty, need > 0 ? all < need * 1.2 : v < 500_000 { return thin(s, all, dead) }
            if stage == .starting, !dead, v < 700_000, waits < 3 {          // only slow to begin
                waits += 1
                net = .weak
                return watchOver(30)
            }
            // On a weak line a cut says little about the source: it is tried again a few times, each time a little later.
            if dead, v < NetState.plenty, waits < 3 {
                waits += 1
                net = .weak
                let at = clock.time
                try? await Task.sleep(nanoseconds: UInt64(waits) * 1_000_000_000)
                guard !Task.isCancelled, source == s else { return }
                return play(s, from: at, chosen: ownChoice)
            }
            net = .fine
            if stalled { slowSource(s) } else { fail() }
        }
    }

    /// No network at all. The same source goes on from the same place when it is back.
    private func lost(_ s: Source) async {
        let at = clock.time
        net = .gone
        doubting = Task {
            await NetState.shared.back(match.poster)
            guard !Task.isCancelled, source == s else { return }
            doubting = nil
            net = .fine
            say("האינטרנט חזר")
            play(s, from: at, chosen: ownChoice)
        }
    }

    /// A network that is too weak for this source.
    private func thin(_ s: Source, _ speed: Double, _ dead: Bool) {
        net = .weak
        let at = clock.time
        if anchored {
            if dead { return rejoin(s, at) }
            engine?.patient(30)
            return watchOver(120)
        }
        if Date() > calm {
            calm = Date().addingTimeInterval(900)
            if let n = lighter(s, than: speed * 0.75) {
                lowered = true
                say(Self.down("האינטרנט לא מספיק", s, n))
                return play(n, from: at, chosen: ownChoice)
            }
        }
        waits += 1
        if waits > 5 { return fail() }
        if dead { play(s, from: at, chosen: ownChoice) } else { engine?.patient(25); watchOver(90) }
    }

    /// The best that fits, else the lightest there is, as long as it is much lighter. A dub stays a dub, and what was chosen by hand stays with its add-on.
    private func lighter(_ s: Source, than most: Double) -> Source? {
        let now = rate(s) ?? .infinity
        let all = sources.filter { o in
            !failed.contains(o.id) && !o.facts.slow && !o.facts.fake && o.verdict != .wrong && !otherSound(o) && o != s && (rate(o) ?? .infinity) < now * 0.75
                && (!wanted(s) || o.facts.dub) && (!ownChoice || (o.from == s.from && o.facts.dub == s.facts.dub))
        }
        let light = all.filter { (rate($0) ?? .infinity) <= most }
        return steps.lazy.compactMap({ step in Self.finest(light.filter { step.from.contains($0.from) && (!step.dub || $0.facts.dub) }) }).first
            ?? all.filter { (rate($0) ?? .infinity) < now * 0.6 }.min { (rate($0) ?? 0) < (rate($1) ?? 0) }
    }

    /// Why it went down, and to what.
    private static func down(_ why: String, _ a: Source, _ b: Source) -> String {
        guard let x = a.facts.quality, let y = b.facts.quality, x != y else { return why + ", עובר לגרסה קלה יותר" }
        return "\(why), ירדנו מ-\(x) ל-\(y)"
    }

    /// The network is fine, and still this source stops: its own server is slow.
    private func slowSource(_ s: Source) {
        if anchored { engine?.patient(30); return say("המקור איטי. אוסף קדימה, ונשאר איתו בגלל התרגום") }
        guard Date() > calm else { engine?.patient(20); return }
        calm = Date().addingTimeInterval(600)
        let speed = clock.speed
        let now = rate(s) ?? 0, most = speed > 50_000 ? min(now * 0.7, speed * 0.85) : now * 0.6
        guard now > 0 else { engine?.patient(20); return }
        heavy = (now, s.kind, Date())
        guard let n = lighter(s, than: most) else { engine?.patient(20); return say("המקור הזה איטי, ואין קל יותר") }
        lowered = true
        say(Self.down("המקור הזה איטי", s, n))
        play(n, from: clock.time)
    }

    // MARK: playing

    func play(_ s: Source, from: Double? = nil, chosen: Bool = false) {
        if source != s {
            // The same film in another file has other times. The words are chosen again by the name of this one, unless there were none on purpose.
            if source != nil, let p = picked { rematch = p } else if chosenWords, tracks.contains(where: { $0.kind == .subtitle && $0.on }) { chosenWords = false }
            tried += 1
            waits = 0
        }
        doubting?.cancel()
        doubting = nil
        way = nil
        ownChoice = chosen || (ownChoice && source == s)
        soundSet = false
        let at = from ?? (stage == .on || stage == .starting ? clock.time : Watched.shared.spot(match, episode))
        // Apple's window has no place for the add-ons' words. Where the film should go on in a window with them, mpv plays from the start.
        let apple = mix?.film != s && s.isApple && !apart.contains(s.id) && !(Prefs.floats && !Prefs.language.isEmpty && s.url.pathExtension.lowercased() != "m3u8")
        begunAt = at
        begun = Date()
        asked = false
        measured = 0
        clock.speed = 0
        clock.filled = 0
        stalls = []
        fitter?.cancel()
        fitting = .idle
        length = 0
        held = nil
        source = s
        stage = .starting
        waiting = true
        tracks = []
        inside = ""
        goal = nil
        clock.time = at
        clock.buffered = 0
        if engine == nil || (engine is AppleEngine) != apple {
            engine?.stop()
            if apple { engine = AppleEngine() } else { engine = MPVEngine() }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        engine?.tell = { [weak self] e in self?.heard(e) }
        (engine as? MPVEngine)?.prefer(wanted(s) ? "he" : voice != nil ? voice! : Prefs.original ? original : "")
        if mix?.film != s { mix = nil }
        if let m = mix, let e = engine as? MPVEngine {
            soundSet = true
            e.load(s.url, headers: Mix.headers(m.film, m.voice) ?? s.headers, at: at, voice: (m.voice.url, m.later))
        } else { engine?.load(s.url, headers: s.headers, at: at) }
        engine?.speed(rate)
        engine?.patient(net == .weak ? 25 : 4)
        engine?.fill(size > 0, whole: size > 1)
        engine?.subtitles(style, delay: delay)
        watchOver(30)
        seekWords()
        RecentTitles.shared.add(match)
        if let e = episode, let id = match.tmdb { Episodes.remember(show: id, season: e.season, number: e.number) }
    }

    private func seekWords() {
        words?.cancel()
        guard let s = source, !ids.isEmpty || s.isLocal else { return }
        words = Task {
            let list = s.isLocal && !s.subtitles.isEmpty ? s.subtitles : await AddonStore.shared.subtitles(type: type, ids: ids, for: s)
            guard !Task.isCancelled else { return }
            outer = outer.filter { $0.url.scheme == Self.made } + list
            asked = true
            if let old = rematch {
                rematch = nil
                chosenWords = false
                byHand = false
                synced = false
                delay = 0
                compared = 0
                timeline = nil
                let l = tongue(old).isEmpty ? mine : tongue(old)
                searching?.cancel()
                own(nil)
                if old.url.scheme == Self.made { chosenWords = true; own(old) } else if ranked(l).isEmpty { own(old) } else { find(l) { [weak self] in self?.own(old) } }
            } else { choose() }
            vet()
        }
    }

    /// A source that gives nothing for so long is left for the next one.
    private func watchOver(_ seconds: Double) {
        guardian?.cancel()
        guardian = Task {
            // In small steps: while the app is asleep the time doesn't count.
            for _ in 0..<Int(seconds) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            doubt()
        }
    }

    private func fail() {
        guard let s = source else { return }
        guardian?.cancel()
        let at = clock.time
        if anchored, !s.isApple || apart.contains(s.id) { return rejoin(s, at) }
        if s.isApple && !apart.contains(s.id) {         // mpv may know what Apple's doesn't
            apart.insert(s.id)
            return play(s, from: at)
        }
        // It already played well, so this is only a hiccup: the same source once more, from the same place.
        if at - begunAt > 30 || Date().timeIntervalSince(shifted) < 60, length > 0, second[s.id].map({ Date().timeIntervalSince($0) > 180 }) ?? true {
            second[s.id] = Date()
            return play(s, from: at, chosen: ownChoice)
        }
        leave(s, at: at, saying: "המקור לא מגיב, עובר לבא")
    }

    /// The translated one doesn't answer: the same one again from the same place, each time a little later, and never another.
    private func rejoin(_ s: Source, _ at: Double) {
        if at - begunAt > 30 { returns = 0 }
        returns += 1
        guard returns <= 6 else {
            returns = 0
            engine?.stop()
            engine = nil
            fault = .unplayable
            stage = .trouble("המקור שתרגמת לא עונה כרגע. לא החלפתי אותו, והתרגום שמור. אפשר לנסות שוב בעוד כמה דקות, או לבחור אחר מהרשימה.")
            return
        }
        say("המקור נתקע. מחבר אותו מחדש, בלי להחליף")
        doubting?.cancel()
        doubting = Task {
            try? await Task.sleep(nanoseconds: UInt64(min(8, returns * 2 - 1)) * 1_000_000_000)
            guard !Task.isCancelled, source == s else { return }
            doubting = nil
            play(s, from: at, chosen: ownChoice)
        }
    }

    /// On to the next source. Messages come at once, so more of those may be passed over.
    private func leave(_ s: Source, at: Double, saying: String) {
        guardian?.cancel()
        failed.insert(s.id)
        // The better picture didn't come. The dubbed file itself played well before.
        if let m = mix, m.film == s {
            mix = nil
            say("התמונה הטובה לא מגיעה, חוזר לדיבוב הרגיל")
            return play(m.voice, from: at + m.later)
        }
        if failed.count - notices < 6, notices < 12, let n = best() {
            say(saying)
            play(n, from: at)
        } else if !unanswered.isEmpty, failed.count - notices < 6 {
            // An add-on is still looking: its answer goes on from here.
            engine?.stop()
            engine = nil
            stage = .looking
            late = true
            held = at
        } else if let f = foreign {
            foreign = nil
            say("לא נמצא מקור עם השמע המקורי")
            play(f, from: at, chosen: true)
        } else {
            engine?.stop()
            engine = nil
            fault = .unplayable
            stage = .trouble(notices > 0 && notices == failed.count ? "המקורות עוד יורדים לשרת. כדאי לנסות שוב בעוד כמה דקות, או לבחור אחר מהרשימה."
                             : "אף מקור לא עבד. אפשר לבחור אחר מהרשימה.")
        }
    }

    /// Only a message came. Apple's player and mpv would both show it, so there is no second try.
    private func passNotice() {
        guard let s = source, !failed.contains(s.id) else { return }
        notices += 1
        leave(s, at: begunAt, saying: "המקור לא מוכן, עובר לבא")
    }

    // MARK: the sound

    /// The film speaks its own language. A source that has only another one is left, unless the owner chose it.
    private func hearOriginal() {
        // What was chosen in the episode before goes on in this one.
        if !soundSet, let voice, let t = best(voice) {
            soundSet = true
            if !t.on { engine?.pick(t, kind: .audio); mark(t.id, .audio) }
            return
        }
        if !soundSet, let s = source, wanted(s), tracks.contains(where: { $0.kind == .audio }) {
            soundSet = true
            if let t = tracks.first(where: { $0.kind == .audio && $0.language == "he" }), !t.on { engine?.pick(t, kind: .audio); mark(t.id, .audio) }
            return
        }
        guard Prefs.original, !original.isEmpty, !soundSet else { return }
        let all = tracks.filter { $0.kind == .audio }
        guard !all.isEmpty else { return }
        soundSet = true
        let mine = all.filter { Language.plain($0.language) == original }, unknown = all.filter { Self.unsaid.contains($0.language) }
        if let t = best(original) ?? mine.first ?? unknown.first(where: \.on) ?? unknown.first {
            if !t.on { engine?.pick(t, kind: .audio); mark(t.id, .audio) }
        } else if !ownChoice, let s = source {
            if foreign == nil { foreign = s }
            leave(s, at: max(begunAt, clock.time), saying: "אין במקור הזה שמע מקורי, עובר לבא")
        }
    }

    func say(_ s: String) {
        withAnimation { remark = s }
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if remark == s { withAnimation { remark = nil } }
        }
    }

    private func heard(_ e: EngineEvent) {
        switch e {
        case .ready(let l):
            // What is left of the source before, on its way when this one began.
            if Date().timeIntervalSince(begun) < 0.15, l == lastNotice { return }
            if isNotice(l) { lastNotice = l; return passNotice() }
            if l > 0 { length = l }
            if stage == .starting && l > 0 {
                stage = .on
                if let m = moment {
                    // Together with the poster, which lands on the film.
                    Task {
                        try? await Task.sleep(nanoseconds: 850_000_000)
                        if case .hebrew = m, !isDubbed {} else { Buzz.shared.play(m) }     // the dubbed file didn't open and another one did
                        moment = nil
                    }
                }
            }
            guardian?.cancel()
            own()
            tellPhone()
            if floatSoon { floatSoon = false; engine?.float() }
        case .time(let t): if stage != .starting || Date().timeIntervalSince(begun) > 0.4 { moved(t) }
        case .buffered(let t): clock.buffered = t
        case .speed(let v): came(v)
        case .filling(let p): clock.filled = p
        case .slow(let v): ranOut(v)
        case .waiting(let on):
            guard waiting != on else { return }
            waiting = on
            if stage == .on { if on { watchOver(net == .weak ? 90 : 40) } else { guardian?.cancel(); waits = 0 } }
        case .paused(let on):
            paused = on
            UIApplication.shared.isIdleTimerDisabled = !on && engine != nil          // while it is paused the screen may go dark
            last = Date()
            if on { guardian?.cancel(); Watched.shared.save() } else { own() }
            tellPhone()
        case .tracks(let l):
            let new = tracks.isEmpty && !l.isEmpty
            tracks = l
            if new { choose(); listen() }
            hearOriginal()
        case .said(let s):
            insideTop = s.hasPrefix(SubtitleFile.up)
            inside = SubtitleFile.spoken(insideTop ? String(s.dropFirst()) : s)
            if picked == nil { tellInside() }
        case .line(let t): heardLine(t)
        case .floating(let on): floating = on; settle()
        case .note(let s): say(s)
        case .ended: finished()
        case .failed: doubt(dead: true)
        }
    }

    private var inside = "", insideTop = false
    private func tellInside() {
        let low = insideTop ? "" : inside, high = insideTop ? inside : ""
        guard clock.words != low || clock.above != high else { return }
        clock.words = low
        clock.above = high
        (engine as? MPVEngine)?.words(inside)
    }

    private func moved(_ t: Double) {
        if let g = goal { if abs(t - g) > 3 && Date().timeIntervalSince(goalSet) < 4 { return }; goal = nil }        // still telling about the old place
        if stage == .starting {
            guard length > 0 || t > begunAt + 1 else { return }       // until its length is known it may be only a message
            stage = .on
            guardian?.cancel()
        }
        clock.time = t
        if !spansAsked, Prefs.skips, isTV, let e = episode, length > 300, !root.isEmpty {
            spansAsked = true
            let imdb = root.first { $0.hasPrefix("tt") }, tmdb = match.tmdb, long = length
            Task { let l = await Skips.of(tmdb: tmdb, imdb: imdb, season: e.season, episode: e.number, length: long); if episode?.id == e.id { spans = l } }
        }
        let gone = passed
        let open: Skips.Span? = spans.first { (s: Skips.Span) -> Bool in
            if s == gone { return false }
            return s.from <= t && t < s.to - 2
        }
        if open != skip { skip = open }
        if !warmed, Prefs.next, let n = next, length > 300, length - t < 150 {
            warmed = true
            AddonStore.shared.warm(type: type, ids: numbers(n))
        }
        let left = Prefs.next && next != nil && length > 300 ? (length - t) / max(rate, 0.25) : 99
        if left > 30 { stays = false }
        let soon = left <= 10.5 && !stays ? max(1, Int(left.rounded())) : nil
        if soon != upNext { upNext = soon }
        if picked != nil {
            let now = SubtitleFile.at(t - delay, in: cues), high = SubtitleFile.at(t - delay, in: cues, top: true)
            if high != clock.above { clock.above = high }
            if now != clock.words {
                clock.words = now
                (engine as? MPVEngine)?.words(now)
            }
        }
        let passed = Date().timeIntervalSince(last)
        guard passed >= 5 else { return }
        last = Date()
        seekPicture()
        Watched.shared.put(match, episode, at: t, length: length, minutes: passed < 20 ? passed / 60 : 0)
        unsaved += passed
        if unsaved > 30 { unsaved = 0; Watched.shared.save() }
    }

    private func finished() {
        guard length > 0 else {
            if stage == .starting { passNotice() }
            return
        }
        if clock.time < length * 0.8 { return doubt(dead: true) }          // the source was cut off in the middle
        Watched.shared.put(match, episode, at: length, length: length, minutes: 0)
        Watched.shared.save()
        if let n = next {
            if let id = match.tmdb { Episodes.remember(show: id, season: n.season, number: n.number) }
            if Prefs.next && !stays { return go(n) }
        }
        closing = true
    }

    /// The keys of the small card at the end of an episode.
    func goNow() {
        guard let n = next else { return }
        Watched.shared.put(match, episode, at: length, length: length, minutes: 0)
        Watched.shared.save()
        if let id = match.tmdb { Episodes.remember(show: id, season: n.season, number: n.number) }
        go(n)
    }
    func stay() { stays = true; upNext = nil }

    /// Another episode, from the same release where there is one.
    func go(_ e: Episode) {
        if clock.time < length * Watched.Entry.enough { keep() } else { Watched.shared.save() }     // what was finished stays finished
        upNext = nil
        stays = false
        group = source?.group
        engine?.pause()
        guardian?.cancel()
        words?.cancel()
        episode = e
        ownChoice = false
        length = 0
        clock.time = 0
        mixing?.cancel()
        mixing = nil
        mix = nil
        open(choose: false)
    }

    // MARK: control

    func toggle() { paused ? engine?.play() : engine?.pause() }
    func seek(_ t: Double) {
        let to = max(0, length > 0 ? min(t, length - 1) : t)
        goal = to
        goalSet = Date()
        clock.time = to
        clock.words = ""
        clock.above = ""
        engine?.seek(to)
        tellPhone()
    }
    func jump(_ s: Double) { seek((goal ?? clock.time) + s) }
    func pick(_ t: Track) { if t.kind == .subtitle { searching?.cancel(); wants = nil }; if t.kind == .audio { soundSet = true }; engine?.pick(t, kind: t.kind); mark(t.id, t.kind); if t.kind == .subtitle { chosenWords = true; own(nil) } }
    func pick(_ s: OuterSubtitle?) {
        // By hand something else: the translation goes on quietly, and waits in the list.
        wants = s.flatMap { n in makes.first { $0.value == n }?.key }
        if let s, wants != nil, let c = files[s.id] { return wear(s, c) }
        searching?.cancel()
        chosenWords = true
        engine?.pick(nil, kind: .subtitle)
        mark(nil, .subtitle)
        own(s)
    }
    private func mark(_ id: String?, _ kind: Track.Kind) { for i in tracks.indices where tracks[i].kind == kind { tracks[i].on = tracks[i].id == id } }

    // MARK: in time

    /// By the owner. From then on nothing changes it by itself.
    func shift(_ to: Double) {
        byHand = true
        synced = false
        delay = min(300, max(-300, (to * 100).rounded() / 100))
    }
    /// "This is what they are saying now."
    func now(_ c: Cue) { shift(clock.time - c.from) }
    /// The lines around this moment, to choose from.
    var around: [Cue] {
        let t = clock.time - delay
        return cues.filter { $0.from > t - 120 && $0.from < t + 180 }
    }
    var canChoose: Bool { !cues.isEmpty }

    /// A track inside the video, of any language, keeps the time for the add-ons' words.
    private func listen() {
        guard let m = engine as? MPVEngine else { return }
        m.listen(Prefs.sync && picked != nil ? tracks.first { $0.kind == .subtitle && !$0.on } : nil)
    }
    private func heardLine(_ t: Double) {
        if case .done = fitting { return }         // the whole file is in place already
        guard Prefs.sync, !byHand, picked != nil, !cues.isEmpty, !lines.contains(where: { abs($0 - t) < 0.05 }) else { return }
        lines = (lines + [t]).suffix(16)
        guard let d = Sync.delay(lines, cues) else {
            // Sixteen lines, and nothing is at its place: these belong to another version.
            if lines.count >= 16, !synced, !chosenWords, compared < 3, let p = picked {
                compared += 1
                let now = lines
                lines = []
                better(than: p) { Sync.delay(now, $0) != nil }
            }
            return
        }
        if abs(d - delay) > 0.15 {
            delay = (d * 100).rounded() / 100
            say("הכתוביות סונכרנו")
        }
        synced = true
    }

    /// The times of the whole file, by the subtitles inside the video. `asked`: by the owner, who also wants to know how it ended.
    func fit(asked: Bool = false) {
        guard let s = source, picked != nil, !plainCues.isEmpty else { return }
        fitter?.cancel()
        fitting = .working
        fitter = Task {
            if timeline?.id != s.id { timeline = (s.id, await Timeline.load(s.url, headers: s.headers)) }
            guard !Task.isCancelled, source == s, let lines = timeline?.lines else { return }
            guard !lines.isEmpty else {
                timeline = nil
                fitting = .none("בסרטון הזה אין רשימת זמנים. הסנכרון ימשיך לפי מה שנשמע, תוך כדי צפייה.")
                return
            }
            var file: [Cue], f: Sync.Fit?
            repeat {
                // More of the translation may come meanwhile. The times are found again, with the new words.
                file = plainCues
                let now = file
                f = await Task.detached { Sync.fit(now, to: lines) }.value
                guard !Task.isCancelled, source == s else { return }
            } while plainCues != file
            if f == nil, !asked, !chosenWords, let p = picked {
                fitting = .idle
                return better(than: p) { Sync.fit($0, to: lines) != nil }
            }
            guard let f else {
                fitting = .none("הכתוביות האלה לא מתאימות לגרסה הזאת של הסרט. כדאי לנסות אחרות מהרשימה.")
                return
            }
            guard asked || !byHand else { return fitting = .idle }
            byHand = false
            delay = 0
            cues = f.cues
            placed = f.order
            synced = true
            fitting = .done(f.shift)
            (engine as? MPVEngine)?.listen(nil)
            if asked || abs(f.shift) > 0.25 { say("הכתוביות סונכרנו") }
        }
    }

    /// The small pictures over the bar. Not while the film itself hardly comes through.
    func peekReady() { if stage == .on, stalls.isEmpty, !NetState.shared.mobile, Date().timeIntervalSince(begun) > 10, let s = source { glimpse.open(s) } }
    func peek(_ at: Double) { if let s = source { glimpse.open(s); glimpse.look(at) } }

    func float() {
        // Apple's window has no place for the add-ons' words, mpv's has.
        if engine is AppleEngine, picked != nil, let s = source {
            apart.insert(s.id)
            floatSoon = true
            return play(s, from: clock.time)
        }
        engine?.float()
    }

    private var fullLength: Double { length > 0 ? length : Double(minutes ?? 0) * 60 }
    /// Those of one language that weren't found to be broken, the ones made for this very file first.
    private func ranked(_ language: String) -> [OuterSubtitle] {
        let video = source.map { $0.filename ?? $0.title }
        var all: [(s: OuterSubtitle, worth: Double)] = []
        for (i, s) in outer.enumerated() where broken[s.id] == nil && s.url.scheme != Self.made {          // the made ones have a row of their own
            let t = tongue(s)
            // Those that don't say may be Hebrew. They come last, and what is written in them decides.
            guard t == language || (t.isEmpty && language == mine) else { continue }
            all.append((s, WordsFit.alike(s.release, video) - Double(i) * 0.15 - (t.isEmpty ? 6 : 0)))
        }
        return all.sorted { $0.worth > $1.worth }.map(\.s)
    }
    private var mine: String { Prefs.language.isEmpty ? "he" : Prefs.language }
    private func tongue(_ s: OuterSubtitle) -> String {
        if let t = tongues[s.id] { return t }
        if !s.language.isEmpty, s.language != "und" { return s.language }
        let said = [s.name, s.release, s.url.lastPathComponent.removingPercentEncoding].compactMap { $0 }.joined(separator: " ")
        return Self.told(said)
    }
    private static func told(_ s: String) -> String {
        func has(_ p: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        return has("עברית|(?<![a-z])(heb|hebrew)(?![a-z])") ? "he" : has("(?<![a-z])(eng|english)(?![a-z])") ? "en" : ""
    }
    private func tongue(_ t: Track) -> String { t.language.isEmpty || t.language == "und" ? Self.told(t.name) : t.language }

    /// What there is to choose from: in Hebrew, and only where there is none, in English. Only files that were read and are good, each once.
    var offered: (inside: [Track], outer: [OuterSubtitle], language: String) {
        for l in mine == "en" ? ["en"] : [mine, "en"] {
            let i = tracks.filter { $0.kind == .subtitle && tongue($0) == l }
            var once = Set<Int>()
            var o = ranked(l).filter { files[$0.id] != nil && tongue($0) == l }
            if let a = o.firstIndex(where: { $0.id == (picked?.id ?? advised) }) { o.insert(o.remove(at: a), at: 0) }       // of two alike the one in use stays
            o = o.filter { prints[$0.id].map { once.insert($0).inserted } ?? true }
            if let a = o.firstIndex(where: { $0.id == advised }) { o.insert(o.remove(at: a), at: 0) }
            if !i.isEmpty || !o.isEmpty { return (i, Array(o.prefix(12)), l) }
            if !vetted && l == mine { break }           // it isn't known yet that there are none
        }
        return ([], [], mine)
    }

    /// The rest are read quietly while the film runs, so that the list holds only what works.
    private func vet() {
        vetting?.cancel()
        vetted = false
        vetting = Task {
            for _ in 0..<120 where stage != .on || waiting || Date().timeIntervalSince(begun) < 5 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            for l in mine == "en" ? ["en"] : [mine, "en"] {
                var good = 0
                var rest = ranked(l).prefix(40).map { $0 }
                while !rest.isEmpty, good < 12 {
                    let now = Array(rest.prefix(2))
                    rest.removeFirst(now.count)
                    async let a = read(now[0])
                    if now.count > 1 { _ = await read(now[1]) }
                    _ = await a
                    if Task.isCancelled { return }
                    good += now.filter { files[$0.id] != nil && tongue($0) == l }.count
                }
                if good > 0 || tracks.contains(where: { $0.kind == .subtitle && tongue($0) == l }) { break }
            }
            vetted = true
            if picked == nil { choose() }
            if Prefs.translates, canTranslate, noHebrew, !chosenWords || picked.map({ tongue($0) == "en" }) == true { translate() } else { weigh() }
        }
    }

    /// Reads it, once, and looks whether it is really what it says. A message in place of the words is never shown.
    private func read(_ s: OuterSubtitle) async -> [Cue]? {
        if let f = files[s.id] { return f }
        let r = await SubtitleFile.load(s.url)
        guard !Task.isCancelled else { return nil }
        if r.trouble == nil {
            let cues = r.cues, said = tongue(s)
            let (real, print) = await Task.detached { (WordsFit.tongue(cues), WordsFit.print(cues)) }.value
            guard !Task.isCancelled else { return nil }
            // What is written in it counts more than what was said about it.
            let l = real.isEmpty ? said : real
            if l == mine || l == "en", WordsFit.judge(cues, language: l, length: fullLength) != nil {
                tongues[s.id] = l
                prints[s.id] = print
                files[s.id] = cues
                return cues
            }
        }
        broken[s.id] = r.trouble ?? "הקובץ פגום"
        return nil
    }

    /// A few are read together, and the one that fits this video best is shown. The slow ones aren't waited for.
    private func find(_ language: String, _ nothing: @escaping () -> Void) {
        searching?.cancel()
        searching = Task {
            for _ in 0..<4 {
                let some = Array(ranked(language).prefix(4)), video = source.map { $0.filename ?? $0.title }
                if some.isEmpty { break }
                var best: (s: OuterSubtitle, worth: Double)?
                await withTaskGroup(of: (Int, [Cue]?).self) { group in
                    for (i, s) in some.enumerated() { group.addTask { (i, await self.read(s)) } }
                    var waits = false
                    for await (i, c) in group {
                        if i < 0 { break }              // long enough
                        guard let c, tongue(some[i]) == language else { continue }
                        let s = some[i], worth = WordsFit.alike(s.release, video) - Double(i) * 0.15 + (WordsFit.judge(c, language: language, length: fullLength) ?? -20)
                        if worth > best?.worth ?? -.infinity { best = (s, worth) }
                        if !waits {
                            waits = true
                            group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000); return (-1, nil) }
                        }
                    }
                    group.cancelAll()
                }
                guard !Task.isCancelled else { return }
                if let best {
                    guard picked == nil else { return }
                    engine?.pick(nil, kind: .subtitle)
                    mark(nil, .subtitle)
                    return own(best.s)
                }
            }
            if !Task.isCancelled { nothing() }
        }
    }

    /// These are not in time with the video. Others of the same language are tried against it, and if one is, it takes their place.
    private func better(than p: OuterSubtitle, _ fits: @escaping @Sendable ([Cue]) -> Bool) {
        searching?.cancel()
        hunting = true
        searching = Task {
            defer { hunting = false }
            for s in ranked(tongue(p)).prefix(12) where s != p {
                guard let c = await read(s), !Task.isCancelled else { if Task.isCancelled { return }; continue }
                let good = await Task.detached { fits(c) }.value
                guard !Task.isCancelled, picked == p, !chosenWords, !byHand else { return }
                if good {
                    say("נמצאו כתוביות שמתאימות יותר")
                    return own(s)
                }
            }
        }
    }

    // MARK: Hebrew where there is none, or where it is poor

    /// Why it is worth translating although something in Hebrew may be there. nil: what there is, is good.
    @Published private(set) var poor: String?
    @Published private(set) var suggests = false            // the small card that asks
    private var weighing: Task<Void, Never>?
    private var hunting = false                             // others of the same language are being tried
    private var asksDone = false                            // once for each film
    private var noHebrew: Bool {
        !ranked("he").contains { files[$0.id] != nil && $0.url.scheme != Self.made } && !tracks.contains { $0.kind == .subtitle && tongue($0) == "he" && !$0.partial }
    }

    /// Looks at the Hebrew that is shown, once it had its chance to be put in time, and at the English beside it.
    private func weigh() {
        weighing?.cancel()
        guard Prefs.language == "he", original != "he" else { return }
        weighing = Task {
            for _ in 0..<90 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                if vetted, stage == .on, !waiting, !hunting, fitting != .working { break }
            }
            guard vetted, canTranslate, !busy, let s = source, !wanted(s), voice != "he" else { return }
            // A whole track inside the film is the best there is.
            guard !tracks.contains(where: { $0.kind == .subtitle && tongue($0) == "he" && !$0.partial }) else { return }
            if !Gemini.shared.on {
                guard await ApplesOwn.status() != .unsupported else { return }
                appleWorks = true
            }
            let none = noHebrew, p = picked, he = p.flatMap { files[$0.id] } ?? []
            if none { if chosenWords { return } } else { guard let p, tongue(p) == "he", !he.isEmpty else { return } }
            let lines = timeline?.id == s.id ? timeline?.lines ?? [] : []
            // From English that isn't in time nothing better comes out.
            var en: [Cue]?
            for e in ranked("en").prefix(4) {
                guard let c = await read(e), tongue(e) == "en" else { if Task.isCancelled { return }; continue }
                if lines.isEmpty { en = c; break }
                if await Task.detached(operation: { Sync.fit(c, to: lines) != nil }).value { en = c; break }
            }
            guard let en, !Task.isCancelled, source == s, picked == p else { return }
            var why: String? = "אין כתוביות בעברית"
            if !none {
                var share: Double?
                if byHand || (lines.isEmpty && synced) { share = 1 } else if !lines.isEmpty { share = await Task.detached { Sync.fit(he, to: lines)?.share ?? 0 }.value }
                why = WordsFit.poor(he, beside: en, length: fullLength, share: share, leaked: WordsFit.leaked(s.filename ?? s.title))
            }
            guard let why, !Task.isCancelled, picked == p else { return }
            poor = why
            guard !asksDone, !chosenWords else { return }
            asksDone = true
            suggests = true
            try? await Task.sleep(nanoseconds: 14_000_000_000)
            if !Task.isCancelled { suggests = false }
        }
    }
    func accept() { suggests = false; translate() }
    func decline() { suggests = false }


    // MARK: the smart translation

    enum Making: Equatable { case idle, preparing, working(Double), ready, failed(String) }
    @Published private(set) var makings: [Maker: Making] = [:]
    /// The one that is asked now. Another can be chosen in the middle of the film.
    @Published private(set) var maker = Prefs.maker
    @Published private(set) var appleWorks: Bool?            // nil: not known yet
    /// Set: the page asks the phone's own translator, which works on the phone itself.
    @Published private(set) var translation: TranslationSession.Configuration?
    static let made = "popcorn-words"

    private struct Part { var done: [Cue]; var ready: Set<Int>; var mixed = false }         // mixed: another one translated a part of it
    private var base: (s: OuterSubtitle, cues: [Cue])?      // the English. One for both, so that they have the same times
    private var makes: [Maker: OuterSubtitle] = [:]
    private var parts: [Maker: Part] = [:]
    private var wants: Maker?                               // is shown as soon as its first lines are here, unless something else was picked since
    private var translator: Task<Void, Never>?
    private var run = 0                                     // what belongs to an earlier one has nothing to say

    func making(_ m: Maker) -> Making { makings[m] ?? .idle }
    private var busy: Bool { makings.values.contains { if case .working = $0 { return true }; return $0 == .preparing } }
    /// Its words are on the screen, and all of them are here.
    /// Its colors are on: it was asked for, and is being made or is on the screen.
    func lit(_ m: Maker) -> Bool {
        if case .working = making(m) { return true }
        return making(m) == .preparing || (makes[m] != nil && picked == makes[m])
    }
    func wears(_ m: Maker) -> Bool { making(m) == .ready && makes[m] != nil && picked == makes[m] }
    var canTranslate: Bool { mine == "he" && makes.isEmpty && !ranked("en").isEmpty }
    var showsSmart: Bool { mine == "he" && (!makes.isEmpty || !ranked("en").isEmpty) }

    func askApple() {
        guard appleWorks == nil else { return }
        Task { appleWorks = await ApplesOwn.status() != .unsupported }
    }
    private func clearMaking() {
        run += 1
        translator?.cancel()
        makings = [:]; makes = [:]; parts = [:]
        base = nil; wants = nil; toTranslate = nil
        maker = Prefs.maker
    }

    /// A tap on the row.
    func smart() {
        switch making(maker) {
        case .idle, .failed: translate()
        case .preparing: wants = maker
        case .working, .ready: if let n = makes[maker] { if picked != n { pick(n) } } else { wants = maker }
        }
    }
    func use(_ m: Maker) {
        maker = m
        if making(m) == .ready, let n = makes[m] { stopMaking(); pick(n) } else { translate() }
    }
    /// What was done so far stays, and goes on from there when it is asked again.
    private func stopMaking() {
        run += 1
        translator?.cancel()
        toTranslate = nil
        for (k, v) in makings { if v == .ready { continue }; if case .failed = v { continue }; makings[k] = .idle }
    }

    func translate() {
        let m = maker
        switch making(m) { case .preparing, .working: return smart(); default: break }
        if m == .gemini, !Gemini.shared.on, appleWorks != true {
            guard appleWorks == nil else { return say("מוסיפים מפתח של Gemini בהגדרות ← תרגום כתוביות") }
        }
        stopMaking()
        weighing?.cancel()
        suggests = false
        wants = m
        rooted = source?.id
        makings[m] = .preparing
        let mine = run
        translator = Task {
            if appleWorks == nil { appleWorks = await ApplesOwn.status() != .unsupported }
            if base == nil { base = await english() }
            guard mine == run, !Task.isCancelled else { return }
            guard let base, !base.cues.isEmpty else { return makings[m] = .failed("לא נמצאו כתוביות באנגלית") }
            if m == .gemini, !Gemini.shared.on {
                guard appleWorks == true else { makings[m] = .failed("חסר מפתח של Gemini"); return say("מוסיפים מפתח של Gemini בהגדרות ← תרגום כתוביות") }
                return change(to: .apple, mine)
            }
            // What this one did before, in this film or another day.
            if parts[m] == nil, let t = Gemini.kept(base.cues, m.rawValue) {
                var part = Part(done: base.cues, ready: [])
                for (i, w) in t.enumerated() { if let w { part.done[i] = Cue(from: base.cues[i].from, to: base.cues[i].to, text: w, top: base.cues[i].top); part.ready.insert(i) } }
                parts[m] = part
            }
            if let part = parts[m], part.ready.count == base.cues.count { makings[m] = .ready; return show(m) }
            if m == .apple { return startApple() }
            var again = 0
            while true {
                do { return try await gemini(mine) } catch {
                    guard mine == run, !Task.isCancelled else { return }
                    let why = error.localizedDescription
                    // None of Google's models answers: the phone's own goes on from the same line.
                    // Only when its language is here already: nothing of the system's may jump over the film by itself.
                    if await ApplesOwn.status() == .installed {
                        guard mine == run, !Task.isCancelled else { return }
                        appleWorks = true
                        say(why + " ממשיך עם התרגום של אפל")
                        makings[.gemini] = .failed(why)
                        if let g = parts[.gemini], (parts[.apple]?.ready.count ?? 0) < g.ready.count { parts[.apple] = Part(done: g.done, ready: g.ready, mixed: true) }
                        return change(to: .apple, mine)
                    }
                    // There is no other here, so it tries again by itself.
                    let passing = [Gemini.Trouble.net, .crowded].contains { $0 == error as? Gemini.Trouble }
                    guard passing, again < 12 else { makings[m] = .failed(why); return say(why) }
                    if again == 0 { say(why + " ממשיך לנסות לבד") }
                    again += 1
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    guard mine == run, !Task.isCancelled else { return }
                }
            }
        }
    }
    private func change(to m: Maker, _ mine: Int) {
        guard mine == run else { return }
        for (k, v) in makings where v == .preparing { makings[k] = .idle }
        maker = m
        translate()
    }

    /// The one that is on the screen, or the one that fits this file best; and of the good ones the one that was made for this very version of
    /// the film: a translation keeps the times of what it was made from.
    private func english() async -> (s: OuterSubtitle, cues: [Cue])? {
        var all = ranked("en"), found: (s: OuterSubtitle, cues: [Cue])?
        if let p = picked, let i = all.firstIndex(of: p) { all.insert(all.remove(at: i), at: 0) }
        var times: [Timeline.Reference] = []
        if Prefs.sync, let film = source {
            if timeline?.id != film.id { let t = await Timeline.load(film.url, headers: film.headers); if source == film { timeline = (film.id, t) } }
            if Task.isCancelled { return nil }
            times = timeline?.lines ?? []
        }
        for s in all.prefix(6) {
            if let c = await read(s), tongue(s) == "en" {
                if found == nil { found = (s, c) }
                if times.isEmpty { break }
                let now = times
                if await Task.detached(operation: { Sync.fit(c, to: now) != nil }).value { found = (s, c); break }
            }
            if Task.isCancelled { return nil }
        }
        return found
    }

    /// The words are shown from the first lines on, and the rest takes its place as it comes. Until then what was there before stays.
    private func show(_ m: Maker) {
        guard let base, let part = parts[m] else { return }
        let new = makes[m] ?? OuterSubtitle(url: URL(string: "\(Self.made)://\(m.rawValue)")!, language: "he", name: "תרגום חכם", addon: m.name, release: base.s.release)
        makes[m] = new
        files[new.id] = part.done
        tongues[new.id] = "he"
        if !outer.contains(new) { outer.insert(new, at: 0) }
        if picked == new { words(part.done) } else if wants == m { wear(new, part.done) }
    }
    /// From one translation to the other nothing moves: the same lines at the same times, in other words.
    private func wear(_ s: OuterSubtitle, _ done: [Cue]) {
        if let p = picked, p.url.scheme == Self.made, cues.count == done.count, plainCues.count == done.count {
            picked = s
            words(done)
            return tellInside()
        }
        searching?.cancel()
        chosenWords = true
        engine?.pick(nil, kind: .subtitle)
        mark(nil, .subtitle)
        own(s)
    }
    private func words(_ done: [Cue]) {
        plainCues = done
        if cues.count == done.count { cues = cues.enumerated().map { i, c in Cue(from: c.from, to: c.to, text: done[placed?[i] ?? i].text, top: c.top) } } else { cues = done; if Prefs.sync { fit() } }
    }
    /// From what is said now to the end, and the beginning last.
    private func order(_ all: [Cue], without ready: Set<Int>) -> [Int] {
        let here = all.firstIndex { $0.to > clock.time - delay - 5 } ?? 0
        return (Array(here..<all.count) + Array(0..<here)).filter { !ready.contains($0) }
    }
    private func save(_ m: Maker) {
        guard let base, let part = parts[m], !part.mixed else { return }
        Gemini.keep(base.cues, part.done.indices.map { part.ready.contains($0) ? part.done[$0].text : nil }, m.rawValue)
    }

    private func gemini(_ mine: Int) async throws {
        guard let (s, all) = base else { return }
        _ = s
        var part = parts[.gemini] ?? Part(done: all, ready: [])
        let about = await Gemini.about(match, episode), order = order(all, without: part.ready)
        let said = all.map { $0.text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }
        var at = 0, missing: [Int] = []
        func put(_ i: Int, _ t: String) { part.done[i] = Cue(from: all[i].from, to: all[i].to, text: t.contains("\n") ? t : Self.lines(t), top: all[i].top); part.ready.insert(i) }
        func ask(_ ids: [Int], quick: Bool) async throws -> [Int: String] {
            let from = ids.first ?? 0, before = (max(0, from - 8)..<from).filter { part.ready.contains($0) }.map { (said[$0], part.done[$0].text.replacingOccurrences(of: "\n", with: " ")) }
            return try await Gemini.shared.translate(ids.map { ($0, said[$0]) }, about: about, before: before, quick: quick) { [weak self] in self?.say("Gemini עמוס, ממשיך עם מודל אחר") }
        }
        while at < order.count {
            // A small part first, so that Hebrew is on the screen in seconds.
            let ids = Array(order[at..<min(at + (at == 0 ? 40 : 150), order.count)])
            var got: [Int: String] = [:]
            do { got = try await ask(ids, quick: at == 0) } catch Gemini.Trouble.strange {
                // Too much at once, or something in it was refused: in halves, and what fails again stays in English.
                for half in [Array(ids.prefix(ids.count / 2)), Array(ids.suffix(ids.count - ids.count / 2))] where !half.isEmpty {
                    do { got.merge(try await ask(half, quick: false)) { a, _ in a } } catch Gemini.Trouble.strange {}
                }
            }
            guard mine == run, !Task.isCancelled else { return }
            for i in ids { if let t = got[i] { put(i, t) } else { missing.append(i) } }
            parts[.gemini] = part
            at += ids.count
            makings[.gemini] = .working(Double(all.count - order.count + at) / Double(all.count))
            show(.gemini)
            save(.gemini)
        }
        if !missing.isEmpty, missing.count < 200, let got = try? await ask(missing.sorted(), quick: true) {
            for (i, t) in got where all.indices.contains(i) { put(i, t); missing.removeAll { $0 == i } }
        }
        guard mine == run, !Task.isCancelled else { return }
        if missing.count * 50 < all.count { part.ready.formUnion(missing) }          // a line or two that it wouldn't translate
        parts[.gemini] = part
        makings[.gemini] = .ready
        show(.gemini)
        save(.gemini)
    }

    private var toTranslate: Int?
    private func startApple() {
        toTranslate = run
        if translation == nil { translation = ApplesOwn.asked } else { translation?.invalidate() }
    }
    func translate(with session: TranslationSession) async {
        guard let mine = toTranslate, mine == run, let all = base?.cues else { return }
        toTranslate = nil
        var part = parts[.apple] ?? Part(done: all, ready: [])
        let order = order(all, without: part.ready)
        var count = part.ready.count
        if count > 0 { makings[.apple] = .working(Double(count) / Double(all.count)); parts[.apple] = part; show(.apple) }
        for start in stride(from: 0, to: order.count, by: 40) {
            let ids = order[start..<min(start + 40, order.count)]
            let asked = ids.map { i in
                TranslationSession.Request(sourceText: all[i].text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).replacingOccurrences(of: "\n", with: " "), clientIdentifier: "\(i)")
            }
            var answers: [TranslationSession.Response]?
            do { answers = try await session.translations(from: asked) } catch {}
            guard mine == run else { return }
            guard let answers, !Task.isCancelled else {
                makings[.apple] = .failed(start > 0 ? "נעצר באמצע" : "צריך לאשר הורדה של השפות")
                return
            }
            for a in answers {
                guard let i = a.clientIdentifier.flatMap({ Int($0) }), all.indices.contains(i) else { continue }
                part.done[i] = Cue(from: all[i].from, to: all[i].to, text: Self.lines(a.targetText), top: all[i].top)
                part.ready.insert(i)
            }
            count += ids.count
            parts[.apple] = part
            makings[.apple] = .working(Double(count) / Double(all.count))
            show(.apple)
            if start % 400 == 0 { save(.apple) }
        }
        part.ready = Set(all.indices)
        parts[.apple] = part
        makings[.apple] = .ready
        show(.apple)
        save(.apple)
    }
    /// Two even lines, as in every film.
    private static func lines(_ s: String) -> String {
        guard s.count > 40 else { return s }
        let words = s.split(separator: " ").map(String.init)
        var first = "", i = 0
        while i < words.count - 1, first.count + words[i].count / 2 < s.count / 2 { first += (first.isEmpty ? "" : " ") + words[i]; i += 1 }
        return first.isEmpty ? s : first + "\n" + words[i...].joined(separator: " ")
    }

    private func own(_ s: OuterSubtitle?) {
        picked = s
        weighing?.cancel()
        poor = nil
        suggests = false
        if let s, !chosenWords { advised = s.id }
        cues = []
        plainCues = []
        placed = nil
        fitter?.cancel()
        fitting = .idle
        clock.words = ""
        clock.above = ""
        lines = []
        (engine as? MPVEngine)?.words("")
        (engine as? AppleEngine)?.alone(s == nil)
        listen()
        guard let s else { return tellInside() }
        Task {
            let c = await read(s)
            guard picked == s else { return }
            if let c {
                cues = c
                plainCues = c
                wordsHere += 1
                if Prefs.sync { fit() }
                if s.url.scheme != Self.made { weigh() }
                return
            }
            picked = nil
            // Another one in the same language, also when this one was chosen by hand: nobody chose a message about an error.
            let l = tongue(s).isEmpty ? mine : tongue(s)
            if !ranked(l).isEmpty {
                return find(l) { [weak self] in self?.say("לא נמצאו כתוביות זמינות") }
            }
            // mpv knows more kinds of files.
            if let m = engine as? MPVEngine {
                let had = tracks.filter { $0.kind == .subtitle }.count
                m.add(s.url)
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if tracks.filter({ $0.kind == .subtitle }).count > had || picked != nil { return }
            }
            say("לא נמצאו כתוביות זמינות")
        }
    }

    /// Inside the video they are always in time, so those come first; then the add-ons'.
    private func choose() {
        let want = Prefs.language
        guard !chosenWords, !want.isEmpty else { return }
        // A Hebrew dub needs no Hebrew words under it.
        if want == "he", let s = source, wanted(s) || (voice == "he" && tracks.contains { $0.kind == .audio && $0.language == "he" }) {
            engine?.pick(nil, kind: .subtitle)
            mark(nil, .subtitle)
            return own(nil)
        }
        if let t = tracks.first(where: { $0.kind == .subtitle && tongue($0) == want && !$0.partial }) {
            if !t.on { engine?.pick(t, kind: .subtitle); mark(t.id, .subtitle) }
            own(nil)
        } else if picked == nil, !ranked(want).isEmpty {
            find(want) { [weak self] in self?.choose() }        // none was good: whatever comes after it
        } else if picked == nil, asked, want == "he" {
            // No Hebrew anywhere: English is better than nothing.
            if let t = tracks.first(where: { $0.kind == .subtitle && tongue($0) == "en" && !$0.partial }) {
                if !t.on { engine?.pick(t, kind: .subtitle); mark(t.id, .subtitle) }
            } else if !ranked("en").isEmpty { find("en") {} }
        }
    }

    // MARK: the phone

    /// The lock screen, the earphones, calls, and leaving the app.
    private func phone() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.engine?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.engine?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        for (command, sign) in [(c.skipForwardCommand, 1.0), (c.skipBackwardCommand, -1.0)] {
            command.preferredIntervals = [NSNumber(value: Prefs.jump)]
            command.addTarget { [weak self] _ in Task { @MainActor in self?.jump(sign * Prefs.jump) }; return .success }
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(t) }
            return .success
        }
        let n = NotificationCenter.default
        listeners = [
            n.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.leaving(true) } },
            n.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.leaving(false) } },
            n.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.behind(true) } },
            n.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.behind(false) } },
            n.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
                let mayGoOn = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0).contains(.shouldResume)
                Task { @MainActor in
                    guard let self else { return }
                    if began {
                        self.cutOff = self.cutOff || !self.paused
                        self.engine?.pause()
                    } else if self.cutOff {
                        // After a call the film goes on, unless the phone says not to.
                        self.cutOff = false
                        guard mayGoOn, self.stage == .on else { return }
                        try? AVAudioSession.sharedInstance().setActive(true)
                        self.engine?.play()
                    }
                }
            },
            n.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let gone = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                if gone { Task { @MainActor in self?.engine?.pause() } }       // the earphones were pulled out
            },
        ]
    }

    private var cutOff = false                  // a call came in the middle
    private var wasAway = false
    /// Whoever comes back to the app comes back to the film. The phone doesn't always listen the first time, right when the app wakes up.
    private func land() {
        Task {
            for wait in [0.25, 0.9, 1.2, 1.5] {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
                guard UIApplication.shared.applicationState != .background, let e = engine, e.land() else { return }
            }
        }
    }

    /// A swipe up: the film goes on in the floating window.
    private func leaving(_ on: Bool) {
        if !on, wasAway { wasAway = false; land() }
        settle()
        guard let m = engine as? MPVEngine else { return }
        if on { if Prefs.floats && stage == .on && !paused { m.leaving(true) } } else { m.leaving(false) }
        standing = m.standing
    }

    private func settle() {
        shifted = Date()
        stalls = []
        if stage == .on { guardian?.cancel(); if waiting { watchOver(40) } }
    }

    private func behind(_ on: Bool) {
        if on { wasAway = true }
        keep()
        settle()
        guard let m = engine as? MPVEngine else { return }
        if on && m.standing {
            // The phone opens the window by itself in a moment. If it didn't (the screen was locked, or it isn't allowed), the film waits.
            let time = UIApplication.shared.beginBackgroundTask()
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if m.standing && UIApplication.shared.applicationState == .background && !Prefs.behind { m.pause() }
                UIApplication.shared.endBackgroundTask(time)
            }
            return
        }
        guard !m.behind(on) else {
            // It goes on only where it is seen: sound without a window is not what was asked for.
            if on, !Prefs.behind {
                let time = UIApplication.shared.beginBackgroundTask()
                Task {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if !m.seen && UIApplication.shared.applicationState == .background { m.pause() }
                    UIApplication.shared.endBackgroundTask(time)
                }
            }
            return
        }
        if on && !Prefs.behind { m.pause() }
        m.picture(!on)
    }

    /// The card in Control Center belongs only to a sound that doesn't mix with others, and mpv makes its own mix unless it is told not to.
    private func own() {
        let s = AVAudioSession.sharedInstance()
        guard s.category != .playback || s.categoryOptions.contains(.mixWithOthers) else { return }
        try? s.setCategory(.playback, mode: .moviePlayback)
        try? s.setActive(true)
    }

    private var art: MPMediaItemArtwork?
    /// The phone asks for the picture away from the main thread.
    nonisolated private static func artwork(_ p: UIImage) -> MPMediaItemArtwork { MPMediaItemArtwork(boundsSize: p.size) { _ in p } }
    private func tellPhone() {
        var i: [String: Any] = [MPMediaItemPropertyTitle: title, MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time, MPMediaItemPropertyPlaybackDuration: length,
                                MPNowPlayingInfoPropertyPlaybackRate: paused ? 0 : rate]
        if let s = subtitle { i[MPMediaItemPropertyArtist] = s }
        // The poster of the page is mostly here already, in one size or another. Then it is there from the first moment.
        if art == nil, let p = [500, 780, 342].lazy.compactMap({ Pictures.shared.ready(Poster.sized(self.match.poster, $0)) }).first { art = Self.artwork(p) }
        if let art { i[MPMediaItemPropertyArtwork] = art } else if let u = match.poster {
            Task {
                guard art == nil, let p = await Pictures.shared.load(u) else { return }
                art = Self.artwork(p)
                tellPhone()
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = i
    }

    private func keep() {
        if stage == .on, clock.time > 5 { Watched.shared.put(match, episode, at: clock.time, length: length, minutes: 0) }
        Watched.shared.save()
    }

    func close() {
        keep()
        liking?.cancel()
        Task { await TVLink.shared.sync() }
        work?.cancel()
        patience?.cancel()
        guardian?.cancel()
        doubting?.cancel()
        mixing?.cancel()
        words?.cancel()
        vetting?.cancel()
        translator?.cancel()
        fitter?.cancel()
        glimpse.close()
        engine?.stop()
        engine = nil
        listeners.forEach(NotificationCenter.default.removeObserver)
        listeners = []
        let c = MPRemoteCommandCenter.shared()
        for x in [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand] { x.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
