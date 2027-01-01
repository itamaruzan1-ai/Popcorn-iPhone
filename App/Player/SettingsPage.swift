import SwiftUI

struct SettingsPage: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AddonStore.shared
    @ObservedObject private var link = TVLink.shared
    @State private var address = ""
    @State private var busy = false
    @State private var trouble: String?
    @State private var style = SubtitleStyle.saved
    @AppStorage("subtitleLanguage") private var language = "he"
    @AppStorage("autoSource") private var auto = true
    @AppStorage("mostLines") private var most = 2160
    @AppStorage(HomeLook.key) private var look = HomeLook.full
    @AppStorage("mostLinesMobile") private var mobile = 1080
    @AppStorage("jump") private var jump = 10
    @AppStorage("autoNext") private var next = true
    @AppStorage("skipIntro") private var skips = true
    @AppStorage("originalSound") private var original = true
    @AppStorage("autoSync") private var sync = true
    @AppStorage("autoFloat") private var float = true
    @AppStorage("playBehind") private var behind = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.addons) { a in
                        Toggle(isOn: Binding(get: { a.on }, set: { _ in store.toggle(a) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.name)
                                Text([a.gives, a.version].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { store.remove(at: $0) }
                    .onMove { store.move(from: $0, to: $1) }
                    HStack {
                        SecureField("קישור של תוסף", text: $address)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.done)
                            .onSubmit(add)
                        if busy { ProgressView() } else if address.isEmpty {
                            PasteButton(payloadType: String.self) { text in
                                guard let t = text.first else { return }
                                Task { @MainActor in address = t; add() }
                            }
                            .labelStyle(.titleAndIcon)
                        } else { Button("הוספה", action: add) }
                    }
                    if let trouble { Text(trouble).font(.callout).foregroundStyle(.red) }
                } header: {
                    HStack { Text("תוספים"); Spacer(); if store.addons.count > 1 { EditButton().font(.footnote) } }
                } footer: {
                    Text("התוסף הראשון ברשימה קודם לאחרים. הקישורים נשמרים רק במחזיק המפתחות של האייפון הזה.")
                }
                Section("מסך הבית") {
                    Picker("פתיחה", selection: $look) { ForEach(HomeLook.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                }
                Section("מקורות") {
                    Toggle("לבחור מקור לבד", isOn: $auto)
                    NavigationLink("תעדוף מקורות חכם") { SmartPage() }
                    quality("הכי גבוה ב-Wi‑Fi", $most)
                    quality("הכי גבוה ברשת סלולרית", $mobile)
                }
                Section("נגן") {
                    Toggle("לעבור לבד לפרק הבא", isOn: $next)
                    Toggle("כפתור דילוג על ההקדמה", isOn: $skips)
                    Toggle("חלון צף כשיוצאים מהאפליקציה", isOn: $float)
                    Toggle("להמשיך לשמוע כשהאפליקציה ברקע", isOn: $behind)
                    Toggle("תמיד בשמע המקורי", isOn: $original)
                    Toggle("לסנכרן כתוביות לבד", isOn: $sync)
                    Picker("קפיצה", selection: $jump) { ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) שניות").tag($0) } }
                    Picker("כתוביות", selection: $language) {
                        Text("ללא").tag("")
                        ForEach(["he", "en", "ru", "ar", "fr"], id: \.self) { Text(Language.name($0)).tag($0) }
                    }
                }
                StyleSection(style: $style)
                if Buzz.possible { Section { NavigationLink { BuzzPage() } label: { Label("רטט", systemImage: "iphone.radiowaves.left.and.right") } } }
                Section {
                    NavigationLink { GeminiPage() } label: { Label("תרגום כתוביות", systemImage: "character.bubble") }
                    NavigationLink { AlertsPage() } label: { Label("התראות", systemImage: "bell") }
                    NavigationLink { BackupPage() } label: { Label("גיבוי", systemImage: "externaldrive") }
                }
                Section {
                    NavigationLink { TVPage() } label: {
                        HStack { Label("המכשירים שלי", systemImage: "ipad.and.iphone"); Spacer(); Text(link.others.isEmpty ? "" : "\(link.others.count)").foregroundStyle(.secondary) }
                    }
                } footer: {
                    // The number of the version, at the very end.
                    Text("פופקורן · גרסה \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                }
            }
            .navigationTitle("הגדרות")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("סיום") { dismiss() } } }
            .onChange(of: style) { _, s in SubtitleStyle.saved = s }
            .task { await store.refresh() }
            .onDisappear { Task { _ = await link.tell() } }      // the TV has the same add-ons and choices
        }
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
    }

    private func quality(_ title: String, _ value: Binding<Int>) -> some View {
        Picker(title, selection: value) {
            Text("4K").tag(2160)
            Text("1080p").tag(1080)
            Text("720p").tag(720)
        }
    }

    private func add() {
        guard !busy, !address.isEmpty else { return }
        busy = true
        trouble = nil
        Task {
            do {
                try await store.add(address)
                address = ""
                Buzz.shared.play(.success)
            } catch { trouble = error.localizedDescription }
            busy = false
        }
    }
}

/// Which add-on comes first, for what, and how long to wait for it.
private struct SmartPage: View {
    @ObservedObject private var store = AddonStore.shared
    @AppStorage("smartSources") private var smart = true
    @AppStorage("smartWait") private var wait = 8
    @AppStorage("preferImax") private var imax = true
    @State private var learnt = Liked.any
    @AppStorage("dubOverPicture") private var mix = true
    @AppStorage(Prefs.leadKey(israeli: true, tv: false)) private var israeliFilm = AddonKind.telegram.rawValue
    @AppStorage(Prefs.leadKey(israeli: true, tv: true)) private var israeliShow = AddonKind.telegram.rawValue
    @AppStorage(Prefs.leadKey(israeli: false, tv: false)) private var film = AddonKind.collector.rawValue
    @AppStorage(Prefs.leadKey(israeli: false, tv: true)) private var show = AddonKind.collector.rawValue

    var body: some View {
        Form {
            Section {
                Toggle("תעדוף מקורות חכם", isOn: $smart)
            } footer: {
                Text("קובע רק מה יתנגן לבד. ברשימת המקורות תמיד מופיע הכול. כשהוא כבוי, התוסף הראשון ברשימת התוספים קודם.")
            }
            Section {
                Button("לשכוח מה שנלמד", role: .destructive) { Haptics.tick(); Liked.forget(); learnt = false }.disabled(!learnt)
            } header: { Text("לומד מהבחירות שלך") } footer: {
                Text("כשמחליפים מקור ביד וממשיכים לראות בו 5 דקות, פופקורן זוכר אותו לאותו סרט או סדרה, ונותן יתרון קטן למקורות דומים בסרטים אחרים.")
            }
            Section {
                Toggle("דיבוב על תמונה איכותית", isOn: $mix)
            } footer: {
                Text("כשסרט מדובב מתנגן, פופקורן משווה אותו לגרסה האיכותית. אם זו בדיוק אותה גרסה, התמונה מתחלפת והדיבוב נשאר. הבדיקה מורידה עד כ-300 מגה, ורק ב-Wi‑Fi.")
            }
            if smart {
                Section("מי קודם") {
                    lead("סרט ישראלי", $israeliFilm)
                    lead("סדרה ישראלית", $israeliShow)
                    lead("סרט מחו״ל", $film)
                    lead("סדרה מחו״ל", $show)
                }
                Section {
                    Stepper("המתנה: \(wait) שניות", value: $wait, in: 2...30)
                } footer: {
                    Text("כמה זמן לחכות לתוסף המועדף לפני שעוברים לגיבוי. אם הוא עונה קודם, הסרט מתחיל מיד.")
                }
                Section {
                    ForEach(store.addons.filter { a in a.resources.contains { $0.name == "stream" } }) { a in
                        Picker(a.name, selection: Binding(get: { a.role }, set: { store.call(a, $0) })) {
                            Text("זיהוי אוטומטי").tag(AddonKind?.none)
                            ForEach(AddonKind.allCases, id: \.self) { Text($0.name).tag(AddonKind?.some($0)) }
                        }
                        if a.role == nil { LabeledContent("זוהה בתור", value: a.kind.name).font(.footnote).foregroundStyle(.secondary) }
                    }
                } header: { Text("איזה תוסף הוא מה") }
            }
            Section {
                Toggle("להעדיף IMAX באותה איכות", isOn: $imax)
            }
        }
        .navigationTitle("תעדוף מקורות חכם")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func lead(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            ForEach([AddonKind.collector, .telegram], id: \.self) { Text($0.name).tag($0.rawValue) }
        }
    }
}
