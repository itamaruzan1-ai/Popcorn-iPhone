import SwiftUI

struct SettingsPage: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AddonStore.shared
    @State private var address = ""
    @State private var busy = false
    @State private var trouble: String?
    @State private var style = SubtitleStyle.saved
    @AppStorage("subtitleLanguage") private var language = "he"
    @AppStorage("autoSource") private var auto = true
    @AppStorage("mostLines") private var most = 2160
    @AppStorage("mostLinesMobile") private var mobile = 1080
    @AppStorage("jump") private var jump = 10
    @AppStorage("autoNext") private var next = true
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
                Section("מקורות") {
                    Toggle("לבחור מקור לבד", isOn: $auto)
                    quality("הכי גבוה ב-Wi‑Fi", $most)
                    quality("הכי גבוה ברשת סלולרית", $mobile)
                }
                Section("נגן") {
                    Toggle("לעבור לבד לפרק הבא", isOn: $next)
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
            }
            .navigationTitle("הגדרות")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("סיום") { dismiss() } } }
            .onChange(of: style) { _, s in SubtitleStyle.saved = s }
            .task { await store.refresh() }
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
                Haptics.strong()
            } catch { trouble = error.localizedDescription }
            busy = false
        }
    }
}
