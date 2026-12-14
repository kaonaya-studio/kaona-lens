import Foundation

/// A log that survives the app.
///
/// Everything here used to go through `print`, which reaches a console only while
/// one is attached over the debugging tunnel. In practice that console detaches
/// constantly - the phone locks, the app is reopened from the home screen and a
/// fresh untethered instance starts, iOS kills the process - and each time it does,
/// the one measurement that would have settled a question is lost and the user has
/// to be asked to repeat themselves.
///
/// Writing to a file in the app's own container removes that entire class of
/// friction: the log can be pulled off the device afterwards, from any run,
/// whether or not anything was watching at the time.
enum Diagnostics {

    private static let queue = DispatchQueue(label: "com.lucasmoreau.kaona.diagnostics")
    private static let maximumBytes = 256 * 1024

    static var url: URL {
        let documents = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask)[0]
        return documents.appendingPathComponent("diagnostics.log")
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// Prints as well as writes. The console is still the faster read when one
    /// happens to be attached; the file is what makes the answer recoverable when
    /// one is not.
    static func log(_ message: String) {
        print("[Kaona] \(message)")

        let line = "\(stamp.string(from: Date())) \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url, options: .atomic)
            }
            trim()
        }
    }

    /// Marks a launch, and replays what the last run left behind.
    ///
    /// The replay exists because the file is often unreachable. `devicectl copy
    /// from` is the intended way to retrieve it and it fails intermittently on this
    /// device over Wi-Fi - the tunnel lists the file happily, reports its size, and
    /// then times out transferring twenty kilobytes. Printing the tail at launch
    /// means an attached console recovers the whole history, including the runs
    /// that had no console attached at the time, which is what the file was for in
    /// the first place.
    static func startRun() {
        if let existing = try? String(contentsOf: url, encoding: .utf8) {
            let tail = existing.split(separator: "\n").suffix(250)
            if !tail.isEmpty {
                print("[Kaona] --- replaying \(tail.count) lines from earlier runs ---")
                for line in tail { print("[Kaona] \(line)") }
                print("[Kaona] --- end of replay ---")
            }
        }
        log("=== launch ===")
    }

    /// Keeps the tail rather than the head. A quarter of a megabyte is thousands
    /// of lines, and the interesting ones are always the most recent.
    private static func trim() {
        guard let size = try? FileManager.default
                .attributesOfItem(atPath: url.path)[.size] as? Int,
              size > maximumBytes,
              let data = try? Data(contentsOf: url)
        else { return }

        let keep = data.suffix(maximumBytes / 2)
        try? keep.write(to: url, options: .atomic)
    }

    /// The last `count` characters of the log, for a bug report the person
    /// chose to send it with. Read on the log's own queue, after the lines
    /// still waiting to be written.
    static func tail(_ count: Int) -> String {
        queue.sync {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
            defer { try? handle.close() }
            // Four bytes a character at worst, and a little more so a character
            // cut at the start of the read is dropped rather than garbled.
            let size = (try? handle.seekToEnd()) ?? 0
            let start = size > UInt64(count * 4 + 4) ? size - UInt64(count * 4 + 4) : 0
            try? handle.seek(toOffset: start)
            guard let data = try? handle.readToEnd() else { return "" }
            return String(String(decoding: data, as: UTF8.self).suffix(count))
        }
    }
}
