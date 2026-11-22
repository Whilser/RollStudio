import AppKit
import AVFoundation
import Vision

enum Engine {
    static let fm = FileManager.default
    static func run(_ tool: String, _ args: [String]) throws -> Data {
        let paths = ["/opt/homebrew/bin/", "/usr/local/bin/", "/opt/local/bin/"]
        guard let path = paths.map({ $0 + tool }).first(where: fm.isExecutableFile) else {
            throw Failure("Для работы нужен FFmpeg с ffprobe. Установите пакет командой brew install ffmpeg.")
        }
        let p = Process(), pipe = Pipe()
        let log = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        fm.createFile(atPath: log.path, contents: nil)
        let err = try FileHandle(forWritingTo: log)
        defer { try? err.close(); try? fm.removeItem(at: log) }
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = err
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let message = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw Failure("\(tool) · \(message.suffix(1200))")
        }
        return data
    }
    static func ff(_ args: [String]) throws -> Data {
        try run("ffmpeg", ["-nostdin","-hide_banner","-loglevel","error","-y"] + args)
    }
    static func inspect(_ url: URL, faces: Bool = false) throws -> Media {
        let data = try run("ffprobe", ["-v","error","-show_entries","stream=codec_type,duration,width,height,sample_aspect_ratio:stream_side_data=rotation:format=duration:format_tags=creation_time","-of","json",url.path])
        let info = try JSONSerialization.jsonObject(with: data) as? [String:Any]
        let streams = info?["streams"] as? [[String:Any]] ?? []
        let format = info?["format"] as? [String:Any] ?? [:]
        guard let video = streams.first(where: { $0["codec_type"] as? String == "video" }),
              let s = Double(video["duration"] as? String ?? "") ?? Double(format["duration"] as? String ?? ""), s.isFinite, s >= 1/30.0 else {
            throw Failure("Нет видеодорожки с известной длительностью в \(url.lastPathComponent)")
        }
        let stamp = (format["tags"] as? [String:String])?["creation_time"] ?? ""
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = iso.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp) ?? (try? url.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? .distantPast
        var media = Media(url: url, frames: Int(s * 30), audio: streams.contains { $0["codec_type"] as? String == "audio" }, date: date)
        let side = video["side_data_list"] as? [[String:Any]] ?? []
        let rotation = side.compactMap { $0["rotation"] as? Int }.first ?? 0
        let sar = (video["sample_aspect_ratio"] as? String ?? "").split(separator:":").compactMap { Double($0) }
        let factor = sar.count == 2 && sar[1] > 0 && sar[0] > 0 ? sar[0]/sar[1] : 1
        let w = Int((Double(video["width"] as? Int ?? 0)*factor).rounded()), h = video["height"] as? Int ?? 0
        let rotated = abs(rotation/90) % 2 == 1
        media.displayWidth = rotated ? h:w
        media.displayHeight = rotated ? w:h
        if faces { media.samples = faceSamples(media) }
        return media
    }
    static func faceSamples(_ media: Media) -> [Double] {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: media.url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width:480,height:480)
        return (0..<5).map { i in
            let t = CMTime(value: Int64(media.frames * (2*i+1)/10), timescale:30)
            guard let img = try? gen.copyCGImage(at:t,actualTime:nil) else { return 0 }
            let req = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage:img).perform([req])
            return req.results?.map { $0.boundingBox.height }.max() ?? 0
        }
    }
    static func beats(_ url: URL, start: Double, seconds: Int) throws -> [Int] {
        try Rhythm.grid(url,start:start,seconds:seconds)
    }
    static func resolveDimensions(_ p: inout Project) throws {
        for i in p.videos.indices where p.videos[i].displayWidth == nil {
            let m = try inspect(p.videos[i].url)
            p.videos[i].displayWidth = m.displayWidth
            p.videos[i].displayHeight = m.displayHeight
        }
    }
    static func musicCutPoints(_ p:Project,total:Int) throws -> [Int] {
        guard total > 0 else {return [0]}
        let step = ["Редкая":120,"Средняя":75,"Частая":36][p.density] ?? 75
        let accents = try p.music.map { try beats($0,start:p.musicStart,seconds:(total+29)/30) } ?? []
        let phrase = [1.2,1.0,0.65,0.65,1.4,1.0,0.7,1.35]
        var cuts = [0]
        while let start = cuts.last, start < total {
            try Task.checkCancellation()
            let target = start+Int(Double(step)*phrase[(cuts.count-1) % phrase.count])
            let near = accents.filter { $0 > start+max(12,step/3) && $0 <= total }
            var end = min(total,near.min(by:{abs($0-target)<abs($1-target)}) ?? target)
            if total-end < step/2 || target >= total {end=total}
            cuts.append(end)
        }
        return cuts
    }

    static func generate(_ input: Project, keepTimeline: Bool = false, only: UUID? = nil) throws -> Project {
        guard !input.videos.isEmpty else { throw Failure("Добавьте хотя бы один видеоклип") }
        var p = input
        try resolveDimensions(&p)
        guard !p.eligible.isEmpty else {throw Failure("Для фильма 16:9 добавьте горизонтальное видео или выберите формат 9:16.")}
        if p.faces {
            for i in p.videos.indices where p.videos[i].samples.isEmpty { p.videos[i].samples = faceSamples(p.videos[i]) }
        }
        if keepTimeline {
            guard !p.shots.isEmpty else { throw Failure("Шкала пуста") }
        } else {
            let cuts = try musicCutPoints(p,total:p.seconds*30)
            p.shots = zip(cuts,cuts.dropFirst()).enumerated().map { i,range in
                var shot=Shot(frames:range.1-range.0)
                if input.shots.indices.contains(i) {
                    shot.originalAudio=input.shots[i].originalAudio
                    shot.originalVolume=input.shots[i].originalVolume
                }
                return shot
            }
        }

        let sources = Dictionary(uniqueKeysWithValues:p.eligible.map { ($0.id,$0) })
        func sourceKey(_ media:Media) -> URL {
            media.url.resolvingSymlinksInPath().standardizedFileURL
        }
        var reserved = Set<URL>()
        var pending = [Int]()
        for i in p.shots.indices {
            let shot=p.shots[i]
            if keepTimeline && (shot.locked || (only != nil && shot.id != only)) {
                if shot.kind != .title, let media=sources[shot.source ?? UUID()] {
                    let alreadyUsed = !reserved.insert(sourceKey(media)).inserted
                    if alreadyUsed && only == nil {
                        throw Failure("В закреплённых планах повторяется исходник «\(media.name)». Снимите одну из фиксаций.")
                    }
                }
                continue
            }
            if !keepTimeline, input.shots.indices.contains(i) {
                let old=input.shots[i]
                if old.locked && old.frames == shot.frames,
                   old.kind == .title || sources[old.source ?? UUID()] != nil {
                    if let media=sources[old.source ?? UUID()], old.kind != .title,
                       !reserved.insert(sourceKey(media)).inserted {
                        throw Failure("В закреплённых планах повторяется исходник «\(media.name)». Снимите одну из фиксаций.")
                    }
                    p.shots[i]=old
                    continue
                }
            }
            if shot.kind != .title {pending.append(i)}
        }

        var seen=reserved
        let available=p.eligible.sorted { $0.date < $1.date }.filter { seen.insert(sourceKey($0)).inserted }
        guard available.count >= pending.count else {
            throw Failure("Для монтажа без повторов нужно ещё \(pending.count-available.count) подходящих исходников. Добавьте видео, уменьшите длительность или выберите меньшую плотность склеек.")
        }

        var pool=available
        for (position,i) in pending.enumerated() {
            try Task.checkCancellation()
            var shot=p.shots[i]
            let needs=shot.frames
            var candidates=pool
            if p.chronological {
                if only != nil {
                    let previous=p.shots.prefix(i).filter{$0.kind != .title}.compactMap { $0.source.flatMap { sources[$0]?.date } }.last
                    let next=p.shots.dropFirst(i+1).filter{$0.kind != .title}.compactMap { $0.source.flatMap { sources[$0]?.date } }.first
                    candidates=candidates.filter { media in
                        (previous.map { media.date >= $0 } ?? true) && (next.map { media.date <= $0 } ?? true)
                    }
                } else {
                    // Leave one source for each remaining plan.
                    candidates=Array(candidates.prefix(pool.count-(pending.count-position-1)))
                }
            }
            if only != nil, let current=shot.source.flatMap({sources[$0]}) {
                candidates.removeAll { sourceKey($0)==sourceKey(current) }
            }
            let fitting=candidates.filter { $0.frames >= needs }
            if !fitting.isEmpty {candidates=fitting}
            let framing=shot.scale == "Любой" ? ["Wide","Middle","Closeup"][i % 3] : shot.scale
            let want:Double=framing == "Closeup" ? 0.5 : framing == "Middle" ? 0.2 : 0
            func distance(_ media:Media)->Double {
                media.samples.map { abs($0-want) }.min() ?? 1
            }
            let choice:Media?
            if p.faces {choice=candidates.min { distance($0)<distance($1) }}
            else if p.chronological {choice=candidates.first}
            else {choice=candidates.randomElement()}
            guard let media=choice else {
                throw Failure("Для замены нет другого свободного исходника в выбранном диапазоне. Добавьте видео или отключите хронологию.")
            }

            // Stretch short clips and fit slightly longer clips in full. Trim longer takes.
            let ratio=Double(media.frames)/Double(shot.frames)
            shot.playbackRate = ratio < 1 ? max(0.5,ratio) : ratio <= 1.5 ? ratio : 1
            shot.holdFrames=nil
            shot.effects.removeAll { $0.name.contains("=bw") || $0.name.contains("speed") }
            let maxOffset=max(0,media.frames-consumed(shot))
            var offset=p.chronological ? 0 : Int.random(in:0...maxOffset)
            if p.faces, let sample=media.samples.indices.min(by:{abs(media.samples[$0]-want)<abs(media.samples[$1]-want)}) {
                offset=max(0,min(maxOffset,media.frames*(2*sample+1)/10-consumed(shot)/2))
            }
            if shot.source != media.id { shot.cropX=nil; shot.cropY=nil }
            shot.source=media.id
            shot.offset=offset
            p.shots[i]=shot
            if p.chronological && only == nil, let index=pool.firstIndex(where:{$0.id==media.id}) {
                pool.removeFirst(index+1)
            } else {
                pool.removeAll { $0.id==media.id }
            }
        }
        return p
    }
    static func speed(_ s: Shot) -> Double {
        if let rate = s.playbackRate { return rate }
        let tags = s.effects.map(\.name)
        if tags.contains(where:{$0.contains("speed=0")}) { return 0 }
        if tags.contains(where:{$0.contains("speed=200")}) { return 2 }
        return tags.contains(where:{$0.contains("speed-value=50")}) ? 0.5 : 1
    }
    static func consumed(_ s: Shot) -> Int { max(1,Int(ceil(Double(max(1,s.frames-(s.holdFrames ?? 0)))*speed(s)))) }
}
