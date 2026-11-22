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
    static func themeURL() throws -> URL {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent()
        let suffix = "DropNRoll.app/Contents/Resources/travelcard-Wanderlust-1min.bundle"
        for dir in [parent,parent.deletingLastPathComponent(),URL(fileURLWithPath:fm.currentDirectoryPath)] {
            let url = dir.appendingPathComponent(suffix)
            if fm.fileExists(atPath:url.appendingPathComponent("info.plist").path) { return url }
        }
        throw Failure("Для Wanderlust поместите RollStudio.app рядом с оригинальным DropNRoll.app.")
    }
    static func template(alt: Bool) throws -> ([Shot],URL) {
        let url = try themeURL()
        let root = try PropertyListSerialization.propertyList(from:Data(contentsOf:url.appendingPathComponent("info.plist")),format:nil) as? [String:Any]
        let start = "2fe041d8ef1acd65ea18b009fe5fe63f", length = "e02d2ae03de9d493df2b6b2d2813d302", label = "b78a3223503896721cca1303f776159b"
        guard let variants = root?["5a22bc49e87612584eed75bba239c837"] as? [[String:Any]], variants.count >= 2,
              let music = root?["77a3c2e01c2769fdc7a6fbf9d93d9add"] as? String else { throw Failure("Неизвестный формат темы") }
        let variant = variants[alt ? 1:0]
        guard let rows = variant["e913cbc12d24106eeaac040c19a4f7c1"] as? [[String:Any]] else { throw Failure("В теме нет разметки") }
        let effects = variant["527e4752a2eecd45e2d54bad52433916"] as? [[String:Any]] ?? []
        let groups = variant["a37ede293936e29279ed543129451ec3"] as? [[String:Any]] ?? []
        let shots = try rows.map { row -> Shot in
            guard let t = row[start] as? Int, let n = row[length] as? Int, let name = row[label] as? String, n > 0 else { throw Failure("Повреждён блок темы") }
            let title = (row["8957b8a4d2d2d8f7e4c5f7a4c365255f"] as? [String:String])?["English"]
            var shot = Shot(kind:title != nil ? .title : name.hasPrefix("Uncut") ? .live : .montage,frames:n,title:title ?? "",scale:name.components(separatedBy:".").first ?? "")
            shot.group = groups.firstIndex { g in
                let a = g[start] as? Int ?? -1
                return t >= a && t < a + (g[length] as? Int ?? 0)
            }
            for fx in effects {
                guard let a = fx[start] as? Int, let b = fx[length] as? Int, let tag = fx[label] as? String, a < t+n, a+b > t else { continue }
                let e = Effect(name:tag.lowercased(),start:a-t,frames:b)
                if !shot.effects.contains(e) { shot.effects.append(e) }
            }
            return shot
        }
        return (shots,url.appendingPathComponent(music))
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
        } else if p.mode.hasPrefix("Wanderlust") {
            (p.shots,p.music) = try template(alt:p.mode.contains("альт"))
            p.musicStart = 0
            for i in p.shots.indices { p.shots[i].title = p.shots[i].title.replacingOccurrences(of:"##",with:p.author.isEmpty ? NSFullUserName() : p.author) }
        } else {
            let total = p.seconds * 30, step = ["Редкая":120,"Средняя":75,"Частая":36][p.density] ?? 75
            let accents = try p.music.map { try beats($0,start:p.musicStart,seconds:p.seconds) } ?? []
            var t = 0
            p.shots = []
            while t < total {
                let phrase = [1.2,1.0,0.65,0.65,1.4,1.0,0.7,1.35]
                let target = t+Int(Double(step)*phrase[p.shots.count % phrase.count])
                let near = accents.filter { $0 > t+max(12,step/3) && $0 <= total }
                var end = min(total,near.min(by:{ abs($0-target) < abs($1-target) }) ?? target)
                if total-end < step/2 || target >= total { end = total }
                var slot = Shot(frames:end-t)
                let index = p.shots.count
                if index % 8 == 0 && slot.frames >= 42 { slot.playbackRate = 0.65 }
                if index % 8 == 1 && slot.frames >= 36 { slot.playbackRate = 1.5 }
                if index % 8 == 4 && slot.frames >= 48 {
                    slot.holdFrames = max(22,min(39,slot.frames/2))
                    slot.effects.append(Effect(name:"effect=bw",start:0,frames:slot.frames))
                }
                p.shots.append(slot)
                t = end
            }
        }
        var previous: UUID?, groupSource: [Int:(UUID,Int)] = [:]
        let sorted = p.eligible.sorted { $0.date < $1.date }
        var cursor = 0
        var nextOffset: [UUID:Int] = [:]
        for i in p.shots.indices {
            var shot = p.shots[i]
            try Task.checkCancellation()
            if keepTimeline && (shot.locked || (only != nil && shot.id != only)) {
                if let id=shot.source {
                    previous=id; nextOffset[id]=shot.offset+consumed(shot)
                    if p.chronological { cursor=sorted.firstIndex(where:{$0.id==id}) ?? cursor }
                }
                continue
            }
            let old = input.shots.indices.contains(i) ? input.shots[i] : nil
            if let old, old.locked, old.frames == shot.frames, old.source == nil || p.eligible.contains(where:{$0.id == old.source}) { p.shots[i] = old; continue }
            guard shot.kind != .title else { continue }
            let needs = consumed(shot)
            var candidates = p.chronological ? Array(sorted[cursor...]) : sorted
            if only != nil {
                if p.chronological, let next = p.shots.dropFirst(i+1).compactMap(\.source).first,
                   let limit = sorted.firstIndex(where:{$0.id == next}), limit >= cursor {
                    candidates = Array(sorted[cursor...limit])
                }
                let alternatives = candidates.filter { $0.id != shot.source }
                if !alternatives.isEmpty { candidates = alternatives }
            }
            var pool = candidates.filter { $0.frames >= needs }
            if pool.isEmpty { pool = candidates }
            if pool.count > 1 && !p.chronological { pool.removeAll { $0.id == (only != nil ? shot.source : previous) } }
            let framing = shot.scale == "Любой" ? ["Wide","Middle","Closeup"][i % 3] : shot.scale
            let want: Double = framing == "Closeup" ? 0.5 : framing == "Middle" ? 0.2 : 0
            var media = pool.randomElement()!
            if p.chronological {
                let ideal = min(sorted.count-1, i*sorted.count/p.shots.count)
                media = pool.first(where: { m in (sorted.firstIndex(of:m) ?? 0) >= ideal }) ?? pool.last!
            } else if p.faces {
                media = pool.shuffled().min { a,b in
                    (a.samples.map { abs($0-want) }.min() ?? 1) < (b.samples.map { abs($0-want) }.min() ?? 1)
                } ?? media
            }
            var offset = Int.random(in:0...max(0,media.frames-needs))
            if p.faces, let j = media.samples.indices.min(by:{ abs(media.samples[$0]-want) < abs(media.samples[$1]-want) }) {
                offset = max(0,min(media.frames-needs,media.frames*(2*j+1)/10-needs/2))
            }
            if let g = shot.group, let (id,next) = groupSource[g], let m = sorted.first(where:{$0.id == id}) {
                media = m; offset = min(next,max(0,m.frames-needs))
            }
            if p.chronological {
                cursor = sorted.firstIndex(of:media) ?? cursor
                offset = min(nextOffset[media.id] ?? 0,max(0,media.frames-needs))
                nextOffset[media.id] = offset+needs
            }
            if only != nil && media.id == shot.source && offset == shot.offset {
                let last = max(0,media.frames-needs)
                guard last > 0 else { throw Failure("В этом диапазоне нет другого фрагмента. Добавьте клип или отключите хронологию.") }
                offset = offset < last/2 ? last : 0
            }
            if let g = shot.group { groupSource[g] = (media.id,offset+needs) }
            if shot.source != media.id { shot.cropX=nil; shot.cropY=nil }
            shot.source = media.id; shot.offset = offset
            p.shots[i] = shot; previous = media.id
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
