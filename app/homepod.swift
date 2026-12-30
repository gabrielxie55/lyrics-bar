import Foundation

typealias Playback = (song: Song, position: Double, playing: Bool)

struct PodEvent: Decodable {
    let state: String
    let time: Double
    let token, name, title, artist, album: String?
    let duration, position: Double?
    let choices: [String:String]?

    // Do not start a lyrics lookup for a paused queue. Preserve the paused
    // position only when this track was already on the screen.
    func playback(at now: Double, current: Song) -> Playback? {
        let age = now - time
        guard (-0.5...3).contains(age), state == "playing" || state == "paused",
              let token, let title, !title.isEmpty, let artist, !artist.isEmpty,
              let duration, (0...604800).contains(duration),
              let position, position >= 0 else { return nil }
        let s = Song(id: "homepod:" + token, name: title, artist: artist,
                     album: album ?? "", length: duration)
        let on = state == "playing"
        guard on || s == current else { return nil }
        let p = position + (on ? max(0, age) : 0)
        return (s, duration > 0 ? min(p, duration) : p, on)
    }

    func preferred(over local: Playback?, current: Song, now: Double) -> Playback? {
        guard local?.playing != true else { return nil }
        return playback(at: now, current: current)
    }
}

@MainActor final class HomePod {
    private let reader = Bundle.main.resourceURL?.appendingPathComponent("HomePodReader/HomePodReader")
    private var process: Process?
    private var runner: Task<Void, Never>?
    private(set) var latest: PodEvent?
    private(set) var choices = [String:String]()
    private(set) var status = "正在查找"
    var available: Bool { reader.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false }
    var enabled: Bool { !D.bool(forKey: "disableHomePod") }
    var target: String { D.string(forKey: "homePodID") ?? "" }

    func start() {
        guard available, enabled, runner == nil, let reader else { return }
        status = "正在查找"
        runner = Task { [weak self] in
            while !Task.isCancelled, let self {
                let p = Process(), pipe = Pipe()
                p.executableURL = reader
                p.arguments = [self.target]
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                self.process = p
                do {
                    try p.run()
                    for try await line in pipe.fileHandleForReading.bytes.lines {
                        guard !Task.isCancelled, self.process === p else { break }
                        guard let event = try? JSONDecoder().decode(PodEvent.self, from: Data(line.utf8)) else { continue }
                        self.receive(event)
                    }
                } catch { /* Restart the reader independently of local playback. */ }
                guard !Task.isCancelled, self.process === p else { return }
                if p.isRunning { p.terminate() }
                self.process = nil
                self.latest = nil
                self.status = "读取中断，正在重试"
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    private func receive(_ event: PodEvent) {
        if let options = event.choices { choices = options }
        if let token = event.token {
            guard target.isEmpty || target == token else { return }
            if target.isEmpty { D.set(token, forKey: "homePodID") }
            choices = [:]
        }
        latest = event
        let room = event.name ?? "HomePod"
        switch event.state {
        case "playing": status = room + " · 播放中"
        case "paused":  status = room + " · 已暂停"
        case "idle":    status = room + " · 待机"
        case "connecting": status = "正在连接" + room
        case "searching": status = "正在查找"
        case "error": status = "连接失败，正在重试"
        default: status = choices.isEmpty ? "未发现设备，稍后重试" : "请选择设备"
        }
    }

    func stop() {
        runner?.cancel()
        runner = nil
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        latest = nil
        choices = [:]
    }
}
