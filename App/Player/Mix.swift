import Foundation
import Libmpv

/// The Hebrew dub of one file over the picture of another.
struct Mix: Equatable {
    let film: Source            // what is seen
    let voice: Source           // what is heard
    let later: Double           // how much later the dubbed file says everything

    /// One set of headers goes with both files, so they must not contradict each other.
    static func headers(_ a: Source, _ b: Source) -> [String: String]? {
        var all = a.headers
        for (k, v) in b.headers {
            if let there = all.first(where: { $0.key.lowercased() == k.lowercased() }) { if there.value != v { return nil } } else { all[k] = v }
        }
        return all
    }

    // What was found once isn't looked for again: 0.5 means "half a second later", nothing kept means it wasn't tried.
    private static func name(_ film: Source, _ voice: Source) -> String { film.file + "|" + voice.file }
    enum Known { case fits(Double), never }
    static func known(_ film: Source, _ voice: Source) -> Known? {
        guard let v = (UserDefaults.standard.dictionary(forKey: "mixes") ?? [:])[name(film, voice)] as? Double else { return nil }
        return v.isFinite && abs(v) < 9000 ? .fits(v) : .never
    }
    static func remember(_ film: Source, _ voice: Source, _ later: Double?) {
        var all = UserDefaults.standard.dictionary(forKey: "mixes") ?? [:]
        if all.count > 400 { all = [:] }
        all[name(film, voice)] = later ?? 9999
        UserDefaults.standard.set(all, forKey: "mixes")
    }
}

/// Hears a stretch of a file without playing it: a second, silent mpv writes its sound, small, into a file.
enum Listener {
    private static let queue = DispatchQueue(label: "popcorn.listener", qos: .utility, attributes: .concurrent)

    static func hear(_ s: Source, from: Double, long: Double) async -> [Int16] {
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in queue.async { c.resume(returning: run(s, from, long, stop)) } }
        } onCancel: { stop.now() }
    }
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func now() { lock.withLock { on = true } }
        var asked: Bool { lock.withLock { on } }
    }

    private static func run(_ s: Source, _ from: Double, _ long: Double, _ stop: Stop) -> [Int16] {
        guard !stop.asked, let m = mpv_create() else { return [] }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ear-\(UUID().uuidString).raw")
        defer { try? FileManager.default.removeItem(at: file) }
        for (k, v) in [("config", "no"), ("load-scripts", "no"), ("vid", "no"), ("sid", "no"), ("sub-auto", "no"), ("audio-file-auto", "no"), ("idle", "yes"), ("ao", "pcm"), ("ao-pcm-file", file.path), ("ao-pcm-waveheader", "no"),
                       ("audio-format", "s16"), ("audio-samplerate", "8000"), ("audio-channels", "stereo"), ("untimed", "yes"), ("hr-seek", "yes"), ("cache", "yes"),
                       ("demuxer-readahead-secs", "1"), ("cache-secs", "3"), ("demuxer-max-bytes", "48MiB"), ("demuxer-max-back-bytes", "1MiB"), ("network-timeout", "20"),
                       ("start", String(format: "%.3f", from)), ("length", String(format: "%.3f", long))] {
            mpv_set_option_string(m, k, v)
        }
        guard mpv_initialize(m) >= 0 else {
            mpv_terminate_destroy(m)
            return []
        }
        func command(_ args: [String]) {
            var c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
            c.append(nil)
            mpv_command(m, &c)
            for p in c { free(UnsafeMutablePointer(mutating: p)) }
        }
        for (k, v) in s.headers {
            let clean = "\(k): \(v)".replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            if k.lowercased() == "user-agent" { mpv_set_property_string(m, "user-agent", v) } else { command(["change-list", "http-header-fields", "append", clean]) }
        }
        command(["loadfile", s.url.absoluteString, "replace"])
        let end = Date().addingTimeInterval(70)
        var good = false
        loop: while Date() < end, !stop.asked {
            guard let e = mpv_wait_event(m, 0.5)?.pointee else { break }
            switch e.event_id {
            case MPV_EVENT_END_FILE:
                good = e.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee.reason == MPV_END_FILE_REASON_EOF
                break loop
            case MPV_EVENT_SHUTDOWN: break loop
            default: break
            }
        }
        // Only now everything is written.
        mpv_terminate_destroy(m)
        guard good, let d = try? Data(contentsOf: file) else { return [] }
        return d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }
}
