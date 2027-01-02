import SwiftUI

// MARK: how all of it looks

/// Deep black, groups like thin glass, and hardly any color but that of the small icons.
enum SettingsLook {
    static let ground = Color(red: 0.02, green: 0.02, blue: 0.024)
    static let glass = Color(white: 0.095)
    static let edge = Color.white.opacity(0.08)
    static let quiet = Color(white: 0.63)
}

/// A page inside the settings.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        Form { Group(content: content).listRowBackground(SettingsLook.glass).listRowSeparatorTint(.white.opacity(0.1)) }
            .scrollContentBackground(.hidden)
            .background(SettingsLook.ground.ignoresSafeArea())
            .listSectionSpacing(16)
            .environment(\.defaultMinListRowHeight, 52)
            .tint(Color(white: 0.8))
            .toggleStyle(SwitchToggleStyle(tint: .green))
    }
}

private struct Glass: ViewModifier {
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(SettingsLook.glass))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(SettingsLook.edge, lineWidth: 0.7))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: the first page

struct SettingsPage: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AddonStore.shared
    @ObservedObject private var link = TVLink.shared
    @ObservedObject private var gemini = Gemini.shared
    @ObservedObject private var downloads = Downloads.shared
    @State private var style = SubtitleStyle.saved
    @AppStorage("subtitleLanguage") private var language = "he"
    @AppStorage("mostLines") private var most = 2160
    @AppStorage("mostLinesMobile") private var mobile = 1080
    @AppStorage(HomeLook.key) private var look = HomeLook.full
    @AppStorage("originalSound") private var original = true
    @AppStorage(Prefs.makerKey) private var maker = Maker.gemini
    @AppStorage("buzz") private var buzz = true
    @AppStorage(WaitLook.key) private var wait = WaitLook.bag

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    group {
                        row("תצוגה ומסך הבית", look.title, "house.fill", (0.23, 0.44, 0.83), last: true) { HomeSettings() }
                    }
                    group {
                        row("הגדרות נגן", wait.name, "play.fill", (0.78, 0.26, 0.3)) { PlayerSettings() }
                        row("שמע ושפה", original ? "שפת המקור" : "", "speaker.wave.2.fill", (0.71, 0.34, 0.56)) { SoundSettings() }
                        row("כתוביות", words, "captions.bubble.fill", (0.37, 0.39, 0.81)) { SubtitleSettings() }
                        row("תרגום חכם", gemini.on || maker != .gemini ? maker.name : "לא מחובר", "sparkle", (0.31, 0.5, 0.72), last: true) { GeminiPage() }
                    }
                    group {
                        row("איכות ומקורות", "\(Self.lines(most)) · \(Self.lines(mobile))", "film.fill", (0.18, 0.56, 0.53)) { QualitySettings() }
                        row("תוספים", addons, "puzzlepiece.extension.fill", (0.75, 0.48, 0.21)) { AddonSettings() }
                        row("הורדות ואחסון", downloads.used > 0 ? DownloadSheet.size(downloads.used) : "", "arrow.down.to.line", (0.24, 0.55, 0.36), last: true) { DownloadsPage() }
                    }
                    group {
                        if Buzz.possible { row("משוב ורטט", buzz ? "פעיל" : "כבוי", "iphone.radiowaves.left.and.right", (0.54, 0.36, 0.77)) { BuzzPage() } }
                        row("התראות", "", "bell.fill", (0.8, 0.35, 0.24)) { AlertsPage() }
                        row("גיבוי ושחזור", "", "icloud.and.arrow.up.fill", (0.3, 0.53, 0.78), last: true) { BackupPage() }
                    }
                    group {
                        row("המכשירים שלי", devices, "ipad.and.iphone", (0.42, 0.45, 0.5), last: true) { TVPage() }
                    }
                    HStack(spacing: 9) {
                        Image("Mark").resizable().frame(width: 26, height: 26).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        Text("פופקורן · גרסה \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").font(.footnote).foregroundStyle(SettingsLook.quiet)
                    }
                    .padding(.top, 18)
                    .padding(.bottom, 20)
                    .accessibilityElement(children: .combine)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(SettingsLook.ground.ignoresSafeArea())
            .navigationTitle("הגדרות")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("סיום") { dismiss() }.fontWeight(.semibold) } }
            .onAppear { style = SubtitleStyle.saved }
            .task { await store.refresh() }
        }
        .tint(.white)
        .presentationBackground(SettingsLook.ground)
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
        .onDisappear { Task { _ = await link.tell() } }      // the TV has the same add-ons and choices
    }

    static func lines(_ n: Int) -> String { n == 2160 ? "4K" : "\(n)p" }
    private var words: String {
        guard !language.isEmpty else { return "ללא" }
        return Language.name(language) + " · " + (SubtitleStyle.faces.first { $0.id == style.letters }?.name ?? "")
    }
    private var addons: String {
        let n = store.addons.filter(\.on).count
        return n == 0 ? "אין" : n == 1 ? "אחד פעיל" : "\(n) פעילים"
    }
    private var devices: String {
        let n = link.others.count
        return n == 0 ? "" : n == 1 ? "מכשיר אחד" : "\(n) מכשירים"
    }

    private func group<V: View>(@ViewBuilder _ rows: () -> V) -> some View { VStack(spacing: 0) { rows() }.modifier(Glass()) }

    private func row<Page: View>(_ title: String, _ value: String, _ symbol: String, _ c: (Double, Double, Double), last: Bool = false, @ViewBuilder page: @escaping () -> Page) -> some View {
        NavigationLink(destination: page) {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(red: c.0, green: c.1, blue: c.2)))
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 16.5, weight: .medium)).foregroundStyle(.white)
                    Spacer(minLength: 4)
                    Text(value).font(.system(size: 15)).foregroundStyle(SettingsLook.quiet).lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.forward").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.28))
                }
                .padding(.trailing, 14)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) { if !last { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.7) } }
            }
            .padding(.leading, 14)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
    }

    private struct Pressed: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.background(.white.opacity(configuration.isPressed ? 0.08 : 0)) }
    }
}

// MARK: the pages behind it

private struct HomeSettings: View {
    @AppStorage(HomeLook.key) private var look = HomeLook.full
    @AppStorage(TeaserStage.key) private var trailers = true
    @AppStorage(MoodLight.key) private var mood = true
    @AppStorage(PosterSize.names) private var names = false
    @AppStorage("noFarEast") private var far = true
    @AppStorage(SeriesLook.key) private var series = SeriesLook.classic
    var body: some View {
        SettingsForm {
            Section {
                Picker("תצוגת הפתיחה", selection: $look) { ForEach(HomeLook.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            } header: { Text("תצוגת הפתיחה") } footer: { Text(look == .full ? (Pad.on ? "סרט אחד בתמונה רחבה, ומתחתיו המדפים." : "סרט אחד על כל המסך, ומתחתיו המדפים.") : "כרטיסים גדולים שמחליקים ביניהם.") }
            Section { GoOnLooks() } header: { Text("המשך צפייה") } footer: { Text("בפוסטרים, לחיצה ממשיכה את הצפייה מיד, ומתחת יש מידע ועוד אפשרויות.") }
            Section {
                Picker("עמוד סדרה", selection: $series) { ForEach(SeriesLook.allCases) { Text($0.name).tag($0) } }.pickerStyle(.segmented)
            } header: { Text("עמוד סדרה") } footer: { Text(series == .open ? "הטריילר למעלה, והפרקים עם התקציר שלהם מיד מתחת לפרטים." : "הפרקים נפתחים בלחיצה על הכפתור \"פרקים\".") }
            Section { Toggle("בלי אנימה וסדרות מהמזרח הרחוק", isOn: $far) } footer: { Text("להיטים עולמיים נשארים. אנימה מופיעה רק בעמוד הז׳אנר שלה, ובחיפוש הכול נמצא. הדפים מתעדכנים בפעם הבאה שהרשימות נטענות.") }
            Section { Toggle("שמות מתחת לפוסטרים", isOn: $names) } footer: { Text("כבוי: המדפים נקיים, רק הפוסטרים.") }
            Section { Toggle("אווירה בעמודי הז׳אנרים", isOn: $mood) } footer: { Text("גוון עדין אחר לכל ז׳אנר. כבוי: הרקע הרגיל.") }
            Section { Toggle("טריילרים שמתנגנים לבד", isOn: $trailers) } footer: { Text("במדף החדשים ובעמוד סדרה. הם מתחילים בלי קול, ומשתמשים באינטרנט.") }
        }
        .navigationTitle("תצוגה ומסך הבית")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PlayerSettings: View {
    @AppStorage("autoNext") private var next = true
    @AppStorage("skipIntro") private var skips = true
    @AppStorage("autoFloat") private var float = true
    @AppStorage("playBehind") private var behind = false
    @AppStorage("jump") private var jump = 10
    @AppStorage(WaitLook.key) private var wait = WaitLook.bag
    @AppStorage(PopSound.key) private var sound = true

    var body: some View {
        SettingsForm {
            Section("הפעלה") {
                Toggle("הפעלה אוטומטית של הפרק הבא", isOn: $next)
                Toggle("הצגת כפתור דילוג על פתיח", isOn: $skips)
                Picker("משך דילוג", selection: $jump) { ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) שניות").tag($0) } }
            }
            Section("מחוץ לאפליקציה") {
                Toggle("תמונה בתוך תמונה", isOn: $float)
                Toggle("הפעלת שמע ברקע", isOn: $behind)
            }
            Section {
                HStack(spacing: 12) { ForEach(WaitLook.allCases) { l in card(l) } }.padding(.vertical, 6)
                if wait == .bag { Toggle("צלילי פצפוץ", isOn: $sound) }
            } header: { Text("אנימציית הפופקורן") } footer: { Text("מופיעה בזמן שמחפשים מקור לסרט.") }
        }
        .navigationTitle("הגדרות נגן")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func card(_ l: WaitLook) -> some View {
        Button { Haptics.tick(); withAnimation(.easeOut(duration: 0.2)) { wait = l } } label: {
            VStack(spacing: 8) {
                ZStack {
                    RadialGradient(colors: [Color(red: 0.42, green: 0.06, blue: 0.08), Color(red: 0.06, green: 0.01, blue: 0.015)], center: .center, startRadius: 4, endRadius: 110)
                    if l == .pot {
                        ZStack { Image("Pot").resizable(); Image("PotFront").resizable() }.aspectRatio(1100.0 / 443, contentMode: .fit).padding(.horizontal, 14)
                    } else if let i = BagFrames.face { Image(uiImage: i).resizable().aspectRatio(contentMode: .fit).padding(.horizontal, 6) }
                }
                .frame(height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(wait == l ? 1 : 0.12), lineWidth: wait == l ? 2 : 0.7))
                Text(l.name).font(.system(size: 14, weight: wait == l ? .semibold : .regular)).foregroundStyle(.white.opacity(wait == l ? 1 : 0.6))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(wait == l ? .isSelected : [])
    }
}

private struct SoundSettings: View {
    @AppStorage("originalSound") private var original = true
    var body: some View {
        SettingsForm {
            Section { Toggle("העדפת שפת המקור", isOn: $original) } footer: { Text("הסרט מתנגן בשפה שבה צולם. דיבוב לעברית נשאר בבחירה שלך, מתפריט השמע.") }
        }
        .navigationTitle("שמע ושפה")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct QualitySettings: View {
    @AppStorage("autoSource") private var auto = true
    @AppStorage("mostLines") private var most = 2160
    @AppStorage("mostLinesMobile") private var mobile = 1080
    @AppStorage("smartSources") private var smart = true
    var body: some View {
        SettingsForm {
            Section("איכות") {
                quality("איכות מרבית ב-Wi‑Fi", $most)
                quality("איכות מרבית בסלולר", $mobile)
            }
            Section {
                Toggle("בחירת מקור אוטומטית", isOn: $auto)
                NavigationLink { SmartPage() } label: { LabeledContent("תעדוף מקורות", value: smart ? "חכם" : "לפי סדר התוספים") }
            } header: { Text("מקורות") } footer: { Text(auto ? "הסרט מתחיל לבד מהמקור המתאים ביותר." : "לפני כל סרט תופיע רשימת המקורות.") }
        }
        .navigationTitle("איכות ומקורות")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func quality(_ title: String, _ value: Binding<Int>) -> some View {
        Picker(title, selection: value) { ForEach([2160, 1080, 720], id: \.self) { Text(SettingsPage.lines($0)).tag($0) } }
    }
}

// MARK: the add-ons

private struct AddonSettings: View {
    @ObservedObject private var store = AddonStore.shared
    @State private var adding = false
    var body: some View {
        SettingsForm {
            if !store.addons.isEmpty {
                Section {
                    ForEach(store.addons) { a in
                        Toggle(isOn: Binding(get: { a.on }, set: { _ in store.toggle(a) })) {
                            HStack(spacing: 13) {
                                logo(a)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.name).font(.system(size: 16.5, weight: .semibold)).lineLimit(1)
                                    Text(a.gives).font(.system(size: 13.5)).foregroundStyle(SettingsLook.quiet)
                                    state(a)
                                }
                            }
                            .padding(.vertical, 5)
                        }
                    }
                    .onDelete { store.remove(at: $0) }
                    .onMove { store.move(from: $0, to: $1) }
                }
            }
            Section {
                Button { adding = true } label: {
                    HStack(spacing: 13) {
                        Image(systemName: "plus").font(.system(size: 14, weight: .bold)).frame(width: 30, height: 30).background(Circle().fill(.white.opacity(0.14)))
                        Text("הוספת תוסף").font(.system(size: 16.5, weight: .medium))
                    }
                    .foregroundStyle(.white)
                }
            } footer: { Text("התוסף הראשון קודם לאחרים. ב\"עריכה\" משנים סדר ומוחקים. הקישורים נשמרים רק במחזיק המפתחות של המכשיר הזה.") }
        }
        .navigationTitle("תוספים")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !store.addons.isEmpty { ToolbarItem(placement: .primaryAction) { EditButton() } } }
        .sheet(isPresented: $adding) { NewAddon().presentationDetents([.medium]) }
        .task { await store.refresh() }
    }

    private func logo(_ a: Addon) -> some View {
        AsyncImage(url: a.logo.flatMap(URL.init)) { i in i.resizable().aspectRatio(contentMode: .fit) } placeholder: {
            Text(String(a.name.prefix(1))).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.85))
        }
        .frame(width: 46, height: 46)
        .background(.white.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .accessibilityHidden(true)
    }
    private func state(_ a: Addon) -> some View {
        let (word, color): (String, Color) = !a.on ? ("כבוי", SettingsLook.quiet) : store.answers[a.id] == nil ? ("בודק…", SettingsLook.quiet) : store.answers[a.id] == true ? ("מחובר", Color(red: 0.37, green: 0.83, blue: 0.54)) : ("לא עונה", Color(red: 1, green: 0.55, blue: 0.5))
        return HStack(spacing: 6) { Circle().fill(color).frame(width: 7, height: 7); Text(word).font(.system(size: 13)).foregroundStyle(color) }
    }

    private struct NewAddon: View {
        @Environment(\.dismiss) private var dismiss
        @State private var address = ""
        @State private var busy = false
        @State private var trouble: String?
        var body: some View {
            NavigationStack {
                SettingsForm {
                    Section {
                        SecureField("קישור של תוסף", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.done).onSubmit(add)
                        if address.isEmpty {
                            PasteButton(payloadType: String.self) { text in
                                guard let t = text.first else { return }
                                Task { @MainActor in address = t; add() }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                        if let trouble { Text(trouble).font(.callout).foregroundStyle(Color(red: 1, green: 0.55, blue: 0.5)) }
                    } footer: { Text("מדביקים את הקישור שקיבלת מהתוסף. הוא נשמר רק במחזיק המפתחות של המכשיר הזה.") }
                }
                .navigationTitle("הוספת תוסף")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("ביטול") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button("הוספה", action: add).disabled(address.isEmpty) } }
                }
            }
            .tint(.white)
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
        }
        private func add() {
            guard !busy, !address.isEmpty else { return }
            busy = true
            trouble = nil
            Task {
                do {
                    try await AddonStore.shared.add(address)
                    Buzz.shared.play(.success)
                    dismiss()
                } catch { trouble = error.localizedDescription }
                busy = false
            }
        }
    }
}

// MARK: the subtitles

private struct SubtitleSettings: View {
    @State private var style = SubtitleStyle.saved
    @State private var scene: UIImage?
    @State private var picking = false
    @State private var wrong: String?
    @State private var turn = 0
    @AppStorage("subtitleLanguage") private var language = "he"
    @AppStorage("autoSync") private var sync = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                part("סגנון") { HStack(spacing: 9) { ForEach(SubtitleStyle.Look.allCases) { l in look(l) } } }
                part("גופן וטקסט") {
                    VStack(spacing: 0) {
                        fonts
                        line; bar("גודל", $style.size, 0.6...2, 0.05)
                        if style.weights > 1 { line; weights }
                        line; colors
                    }
                    .modifier(Glass())
                }
                part("נראות") {
                    VStack(spacing: 0) {
                        bar("צל", Binding(get: { style.shadow }, set: { style.shade = $0 }), 0...1, 0.05, none: "ללא")
                        line; bar("קו מתאר", Binding(get: { style.outline ?? 1 }, set: { style.outline = $0 }), 0...2, 0.1, none: "ללא")
                        line; bar("בהירות", Binding(get: { style.light ?? 1 }, set: { style.light = $0 }), 0.3...1, 0.05)
                        line; bar("רקע", $style.back, 0...0.9, 0.05, none: "ללא")
                        line; bar("מיקום", $style.height, 0...0.45, 0.01, none: "למטה")
                    }
                    .modifier(Glass())
                }
                part("תמונה בתוך תמונה") { bar("גודל", Binding(get: { style.pip ?? SubtitleStyle.usualPip }, set: { style.pip = $0 }), 0.7...2.2, 0.05).modifier(Glass()) }
                part("התנהגות") {
                    VStack(spacing: 0) {
                        HStack {
                            Text("שפת כתוביות").font(.system(size: 16))
                            Spacer()
                            Picker("שפת כתוביות", selection: $language) {
                                Text("ללא").tag("")
                                ForEach(["he", "en", "ru", "ar", "fr"], id: \.self) { Text(Language.name($0)).tag($0) }
                            }
                            .labelsHidden().tint(SettingsLook.quiet)
                        }
                        .padding(.leading, 14).padding(.trailing, 4).frame(height: 54)
                        line
                        Toggle("סנכרון כתוביות אוטומטי", isOn: $sync).font(.system(size: 16)).toggleStyle(SwitchToggleStyle(tint: .green)).padding(.horizontal, 14).frame(height: 54)
                    }
                    .modifier(Glass())
                }
                Button { Haptics.tick(); withAnimation(.easeOut(duration: 0.2)) { style = SubtitleStyle() } } label: {
                    Text("שחזור ברירות המחדל").font(.system(size: 16, weight: .medium)).foregroundStyle(Color(red: 1, green: 0.54, blue: 0.5)).frame(maxWidth: .infinity).frame(height: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(Glass())
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 30)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        // It stays there while everything else goes under it.
        .safeAreaInset(edge: .top, spacing: 0) { preview.padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: 640).frame(maxWidth: .infinity).background(SettingsLook.ground) }
        .background(SettingsLook.ground.ignoresSafeArea())
        .navigationTitle("כתוביות")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: style) { _, s in SubtitleStyle.saved = s; s.keepOwn() }
        .task { await find() }
        .pickFile($picking) { u in
            do { try OwnFont.take(u); style.face = "mine"; style.weight = nil; turn += 1; Haptics.saved() } catch { wrong = (error as? OwnFont.Trouble)?.errorDescription ?? "הקובץ לא נפתח." }
        }
        .alert(wrong ?? "", isPresented: Binding(get: { wrong != nil }, set: { if !$0 { wrong = nil } })) { Button("הבנתי") {} }
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.7).padding(.leading, 14) }
    private func part<V: View>(_ name: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(SettingsLook.quiet).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
            content()
        }
    }
    private func bar(_ name: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double, none: String? = nil) -> some View {
        FillBar(name, v, range, step, flat: true) { x in if let none, x < step * 0.5 { return none }; return "\(Int((x * 100).rounded()))%" }.padding(.horizontal, 14).frame(height: 54)
    }

    /// A scene of something that was really watched here.
    private var preview: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(red: 0.05, green: 0.11, blue: 0.22), Color(red: 0.2, green: 0.25, blue: 0.4), Color(red: 0.66, green: 0.4, blue: 0.27)], startPoint: .top, endPoint: .bottom)
                if let scene { Image(uiImage: scene).resizable().aspectRatio(contentMode: .fill).frame(width: g.size.width, height: g.size.height).clipped().transition(.opacity) }
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
                SubtitleText(text: "לא חשבתי שנגיע עד לכאן.", style: style, screen: CGSize(width: 300, height: 300)).padding(.bottom, 6 + g.size.height * style.height * 0.95)
            }
        }
        .frame(height: Pad.on ? 300 : 196)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 0.7))
        .accessibilityHidden(true)
    }
    private func find() async {
        guard scene == nil else { return }
        for e in Watched.shared.entries.values.sorted(by: { $0.last > $1.last }).prefix(6) {
            var url = Backdrops.shared.url(e.match.id, 1280)
            if url == nil, let id = e.match.tmdb, let d = await TMDB.get("/\(e.match.type == "series" ? "tv" : "movie")/\(id)"), let p = d["backdrop_path"] as? String { url = URL(string: "https://image.tmdb.org/t/p/w1280\(p)") }
            if let url, let i = await Pictures.shared.load(url) { return withAnimation(.easeOut(duration: 0.3)) { scene = i } }
        }
    }

    private func shown(_ l: SubtitleStyle.Look, _ on: Bool) -> SubtitleStyle {
        var s = l == .own && on ? style : style.with(l)
        s.size = 1
        return s
    }
    private func look(_ l: SubtitleStyle.Look) -> some View {
        let on = style.ready == l
        return Button { Haptics.tick(); withAnimation(.easeOut(duration: 0.2)) { style = style.with(l) } } label: {
            VStack(spacing: 7) {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.2, green: 0.28, blue: 0.43), Color(red: 0.66, green: 0.41, blue: 0.25)], startPoint: .top, endPoint: .bottom)
                    SubtitleText(text: "אבג", style: shown(l, on), screen: CGSize(width: 330, height: 330), tight: true)
                }
                .frame(height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(on ? 1 : 0.12), lineWidth: on ? 2 : 0.7))
                Text(l.name).font(.system(size: 12.5, weight: on ? .semibold : .regular)).foregroundStyle(.white.opacity(on ? 1 : 0.6)).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func sample(_ id: String) -> Font {
        var s = SubtitleStyle()
        s.face = id
        s.weight = 1
        return Font(s.font(21) as CTFont)
    }
    private func removeFont() {
        OwnFont.drop()
        if style.face == "mine" { style.face = nil }
        turn += 1
    }
    private func face(_ id: String, _ name: String) -> some View {
        let on = style.letters == id, shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button { Haptics.tick(); style.face = id } label: {
            VStack(spacing: 3) {
                Text("אבג").font(sample(id)).foregroundStyle(.white)
                Text(name).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            .frame(width: 66, height: 72)
            .background(shape.fill(.white.opacity(0.06)))
            .overlay(shape.strokeBorder(.white.opacity(on ? 1 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { if id == "mine" { Button("הסרת הגופן", systemImage: "trash", role: .destructive, action: removeFont) } }
    }
    private var fonts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SubtitleStyle.faces, id: \.id) { f in face(f.id, f.name) }
                Button { picking = true } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        Text(OwnFont.there ? "החלפה" : "ייבוא גופן").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                    .frame(width: 66, height: 72)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        }
        .id(turn)
    }
    private var weights: some View {
        HStack(spacing: 12) {
            Text("משקל").font(.system(size: 16)).frame(width: 76, alignment: .leading)
            Picker("משקל", selection: Binding(get: { style.strength }, set: { style.weight = $0 })) { ForEach(0..<style.weights, id: \.self) { Text(SubtitleStyle.weights[$0]).tag($0) } }.pickerStyle(.segmented)
        }
        .padding(.horizontal, 14).frame(height: 56)
    }
    private var colors: some View {
        HStack(spacing: 0) {
            Text("צבע").font(.system(size: 16))
            Spacer()
            ForEach(SubtitleStyle.colors.indices, id: \.self) { i in
                Button { Haptics.tick(); style.color = i } label: {
                    Circle().fill(SubtitleStyle.colors[i].color).frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2).padding(-5).opacity(style.color == i ? 1 : 0))
                        .frame(width: 46, height: 46).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(SubtitleStyle.colors[i].name)
                .accessibilityAddTraits(style.color == i ? .isSelected : [])
            }
        }
        .padding(.leading, 14).padding(.trailing, 6).frame(height: 56)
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
        SettingsForm {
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
        .navigationTitle("תעדוף מקורות")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func lead(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            ForEach([AddonKind.collector, .telegram], id: \.self) { Text($0.name).tag($0.rawValue) }
        }
    }
}
