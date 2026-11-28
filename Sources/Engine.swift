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
    static func musicDuration(_ url:URL) throws -> Double? {
        let data=try run("ffprobe",["-v","error","-select_streams","a:0","-show_entries",
                                  "stream=duration:format=duration","-of","json",url.path])
        let result=try JSONSerialization.jsonObject(with:data) as? [String:Any]
        guard let stream=(result?["streams"] as? [[String:Any]])?.first else{return nil}
        let format=result?["format"] as? [String:Any]
        return Double(stream["duration"] as? String ?? "") ?? Double(format?["duration"] as? String ?? "")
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

    static func generate(_ input: Project, keepTimeline: Bool = false, only: UUID? = nil, range: ClosedRange<Int>? = nil, excludedSources: Set<URL> = []) throws -> Project {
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

        let allSources = Dictionary(uniqueKeysWithValues:p.eligible.map { ($0.id,$0) })
        let eligible = p.eligible.filter {
            !excludedSources.contains($0.url.resolvingSymlinksInPath().standardizedFileURL) && !usableRegions($0).isEmpty
        }
        let sources = Dictionary(uniqueKeysWithValues:eligible.map { ($0.id,$0) })
        func sourceKey(_ media:Media) -> URL {
            media.url.resolvingSymlinksInPath().standardizedFileURL
        }
        var reserved = Set<URL>()
        var pending = [Int]()
        for i in p.shots.indices {
            let shot=p.shots[i]
            if keepTimeline && (shot.locked || (only != nil && shot.id != only) || range?.contains(i) == false) {
                if shot.kind != .title, let media=allSources[shot.source ?? UUID()] {
                    let alreadyUsed = !reserved.insert(sourceKey(media)).inserted
                    if alreadyUsed && only == nil && range == nil {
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
        let available=eligible.sorted { $0.date < $1.date }.filter { seen.insert(sourceKey($0)).inserted }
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
                if only != nil || range != nil {
                    let previous=p.shots.prefix(i).filter{$0.kind != .title}.compactMap { $0.source.flatMap { allSources[$0]?.date } }.last
                    let next=p.shots.dropFirst(i+1).enumerated().filter { entry in
                        entry.element.kind != .title && (range == nil || entry.element.locked || range?.contains(i+1+entry.offset) == false)
                    }.map(\.element).compactMap { $0.source.flatMap { allSources[$0]?.date } }.first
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
            if range != nil {
                if p.chronological {
                    let remaining=pending.dropFirst(position+1).prefix { nextIndex in
                        !p.shots[(i+1)..<nextIndex].contains { $0.locked && $0.kind != .title && $0.source != nil }
                    }.count
                    candidates=Array(candidates.prefix(max(0,candidates.count-remaining)))
                }
                if let current=shot.source.flatMap({allSources[$0]}) {
                    let different=candidates.filter { sourceKey($0) != sourceKey(current) }
                    if !different.isEmpty {candidates=different}
                }
            }
            let fitting=candidates.filter { usableRegions($0).contains { $0.count >= needs } }
            if !fitting.isEmpty && !(range != nil && p.chronological) {candidates=fitting}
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

            let regions=usableRegions(media)
            let fittingRegions=regions.filter { $0.count >= needs }
            let usable=fittingRegions.isEmpty ? regions : fittingRegions
            let favorites=(media.regions ?? []).filter(\.favorite)
            let preferred=regions.flatMap { region in
                favorites.compactMap { mark -> Range<Int>? in
                    let start=max(region.lowerBound,mark.start), end=min(region.upperBound,mark.end)
                    return end>start ? start..<end : nil
                }
            }
            let region=(preferred.isEmpty ? usable : preferred).max(by:{$0.count<$1.count})!
            let ratio=Double(region.count)/Double(shot.frames)
            shot.playbackRate = ratio < 1 ? max(0.5,ratio) : ratio <= 1.5 ? ratio : 1
            let moving=max(1,Int((Double(region.count)/speed(shot)).rounded(.down)))
            shot.holdFrames=max(0,shot.frames-moving)
            shot.sourceEnd=media.regions?.isEmpty == false ? region.upperBound : nil
            shot.effects.removeAll { (range == nil && $0.name.contains("=bw")) || $0.name.contains("speed") }
            let maxOffset=max(region.lowerBound,region.upperBound-consumed(shot))
            var offset=p.chronological ? region.lowerBound : Int.random(in:region.lowerBound...maxOffset)
            if p.faces, let sample=media.samples.indices.min(by:{abs(media.samples[$0]-want)<abs(media.samples[$1]-want)}) {
                offset=max(region.lowerBound,min(maxOffset,media.frames*(2*sample+1)/10-consumed(shot)/2))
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
    static func usableRegions(_ media:Media) -> [Range<Int>] {
        let skipped=(media.regions ?? []).filter { !$0.favorite }.sorted { $0.start < $1.start }
        var result:[Range<Int>]=[]
        var cursor=0
        for region in skipped {
            let start=min(media.frames,max(cursor,region.start))
            let end=min(media.frames,max(start,region.end))
            guard end > start else {continue}
            if start > cursor {result.append(cursor..<start)}
            cursor=end
        }
        if cursor < media.frames {result.append(cursor..<media.frames)}
        return result
    }

    static func replaceShot(_ id:UUID, with media:Media, in project:inout Project) -> Bool {
        guard let index=project.shots.firstIndex(where:{$0.id==id}),
              !project.shots[index].locked, project.shots[index].kind != .title,
              media.frames > 0 else{return false}
        var shot=project.shots[index]
        shot.source=media.id
        shot.offset=0
        shot.cropX=nil
        shot.cropY=nil
        shot.sourceEnd=nil
        shot.playbackRate=min(1,Double(media.frames)/Double(shot.frames))
        shot.holdFrames=nil
        shot.effects.removeAll { $0.name.contains("speed") }
        project.shots[index]=shot
        return true
    }

    /// Preserve film time when deleting a plan. The first plan lends its time to the next.
    @discardableResult
    static func deleteShot(_ index:Int, from project:inout Project) -> URL? {
        guard project.shots.indices.contains(index) else {return nil}
        let removed=project.shots.remove(at:index)
        let excluded=removed.kind == .title ? nil : project.videos.first(where:{$0.id==removed.source})?.url
        if !project.shots.isEmpty {
            let previous=max(0,index-1)
            var shot=project.shots[previous]
            shot.frames += removed.frames
            for i in shot.effects.indices where shot.effects[i].name.contains("-out") && shot.effects[i].start >= 0 {
                shot.effects[i].start += removed.frames
            }
            if shot.kind != .title, let media=project.videos.first(where:{$0.id==shot.source}), speed(shot)>0 {
                let available=Double(max(1,min(media.frames,shot.sourceEnd ?? media.frames)-shot.offset))
                shot.playbackRate=min(speed(shot),available/Double(shot.frames))
                shot.holdFrames=nil
            }
            project.shots[previous]=shot
        }
        return excluded?.resolvingSymlinksInPath().standardizedFileURL
    }

    static func playback(_ shot:Shot, available:Int) -> (rate:Double,hold:Int) {
        var rate=speed(shot)
        var hold=min(shot.frames-1,max(0,shot.holdFrames ?? 0))
        guard rate > 0 else{return (rate,hold)}
        let required=Double(shot.frames-hold)*rate
        if Double(available)+0.000001 < required {
            if shot.kind == .montage {
                rate=max(min(0.5,rate),Double(available)/Double(shot.frames-hold))
            }
            let moving=max(1,Int((Double(available)/rate+0.000001).rounded(.down)))
            hold=max(hold,shot.frames-moving)
        }
        return (rate,hold)
    }

    // The transition occupies the beginning of the incoming slot. Extend the
    // outgoing picture with unused source frames, or keep its last picture.
    static func transitionTail(_ previous:Shot, frames:Int, in project:Project) -> Shot {
        var tail=previous
        tail.frames=frames
        tail.incomingTransition=nil
        tail.effects=previous.effects.map { effect in
            if effect.name.contains("dynamic") && effect.name.contains("scale") {
                return Effect(name:"scale115",start:effect.start,frames:effect.frames)
            }
            return Effect(name:effect.name,start:effect.start-previous.frames,frames:effect.frames)
        }
        guard previous.kind != .title,
              let media=project.videos.first(where:{$0.id==previous.source}) else{return tail}
        let motion=playback(previous,available:max(1,sourceFramesLeft(previous,media:media)))
        let end=previous.offset+sourceSpan(previous,media:media)
        let left=min(media.frames,previous.sourceEnd ?? media.frames)-end
        let moving=motion.rate>0 && motion.hold==0 ? Int(min(Double(frames),Double(max(0,left))/motion.rate)) : 0
        tail.offset=moving>0 ? end : max(previous.offset,end-1)
        tail.playbackRate=moving>0 ? motion.rate : 0
        tail.holdFrames=moving>0 ? frames-moving : nil
        return tail
    }

    static func sourceSpan(_ shot:Shot, media:Media) -> Int {
        let available=max(1,sourceFramesLeft(shot,media:media))
        let motion=playback(shot,available:available)
        let frames=Double(shot.frames-motion.hold)*motion.rate
        return max(1,min(available,Int((frames-0.000001).rounded(.up))))
    }

    static func slideShot(_ id:UUID, to offset:Int, in project:inout Project) -> Bool {
        guard let index=project.shots.firstIndex(where:{$0.id==id}) else{return false}
        var shot=project.shots[index]
        guard !shot.locked, shot.kind != .title, shot.offset != offset,
              let media=project.videos.first(where:{$0.id==shot.source}),
              sourceFramesLeft(shot,media:media)>0,
              (0...(media.frames-sourceSpan(shot,media:media))).contains(offset) else{return false}
        let motion=playback(shot,available:sourceFramesLeft(shot,media:media))
        shot.offset=offset
        shot.sourceEnd=nil
        shot.playbackRate=motion.rate
        shot.holdFrames=motion.hold == 0 ? nil : motion.hold
        project.shots[index]=shot
        return true
    }

    static func sourceFramesLeft(_ shot:Shot, media:Media) -> Int {
        max(0,min(media.frames,shot.sourceEnd ?? media.frames)-shot.offset)
    }

    static let selectableSpeeds=0.01...4.0

    static func speedChangeLength(_ shot:Shot,media:Media,rate:Double) -> Int? {
        guard !shot.locked,shot.kind != .title,selectableSpeeds.contains(rate) else{return nil}
        let available=sourceFramesLeft(shot,media:media)
        guard available>0 else{return nil}
        let length=Int(min(Double(shot.frames),(Double(available)/rate+0.000001).rounded(.down)))
        return length>=1 ? length : nil
    }

    static func changeSpeed(_ id:UUID,to rate:Double,in project:inout Project) -> Bool {
        guard let index=project.shots.firstIndex(where:{$0.id==id}) else{return false}
        var shot=project.shots[index]
        guard let media=project.videos.first(where:{$0.id==shot.source}),
              let length=speedChangeLength(shot,media:media,rate:rate) else{return false}
        let motion=playback(shot,available:sourceFramesLeft(shot,media:media))
        guard abs(motion.rate-rate)>0.000001 || motion.hold>0 else{return false}
        shot.playbackRate=rate
        shot.holdFrames=nil
        shot.effects.removeAll {$0.name.contains("speed")}
        resizeShot(&shot,to:length)
        project.shots[index]=shot
        return true
    }

    static func resizeShot(_ shot:inout Shot,to length:Int) {
        let change=length-shot.frames
        guard change != 0 else{return}
        shot.frames=length
        if let hold=shot.holdFrames {shot.holdFrames=min(hold,length-1)}
        shot.effects=shot.effects.compactMap { original in
            var effect=original
            if effect.name.contains("-out"),effect.start>=0 {effect.start=max(0,effect.start+change)}
            effect.frames=min(effect.frames,length-effect.start)
            return effect.frames>0 ? effect:nil
        }
    }

    static func lastShotLimits(in project:Project,musicEnd:Int?) -> ClosedRange<Int> {
        guard let shot=project.shots.last,!shot.locked,(1...108000).contains(shot.frames) else{return 0...0}
        var naturalLength=shot.frames
        if shot.kind == .title {
            naturalLength=project.seconds*30-project.frames+shot.frames
        } else {
            guard let media=project.videos.first(where:{$0.id==shot.source}) else{return 0...0}
            let available=sourceFramesLeft(shot,media:media)
            guard available>0 else{return 0...0}
            let motion=playback(shot,available:available)
            if motion.rate>0 {
                naturalLength=Int(min(108000,(Double(available)/motion.rate+0.000001).rounded(.down)))+motion.hold
            }
        }
        let desired=musicEnd.map {$0-project.frames} ?? (naturalLength-shot.frames)
        return (1-shot.frames)...min(108000-shot.frames,max(0,desired))
    }

    static func trimLastShot(by requested:Int,in project:inout Project,musicEnd:Int?) -> Bool {
        let limits=lastShotLimits(in:project,musicEnd:musicEnd)
        let change=min(limits.upperBound,max(limits.lowerBound,requested))
        guard change != 0,var last=project.shots.last else{return false}
        let length=last.frames+change
        if last.kind != .title,let media=project.videos.first(where:{$0.id==last.source}) {
            retimeRolledShot(&last,media:media,newLength:length,atStart:false)
        }
        resizeShot(&last,to:length)
        project.shots[project.shots.count-1]=last
        return true
    }

    static func rollLimits(after index:Int,in project:Project) -> ClosedRange<Int> {
        guard project.shots.indices.contains(index),project.shots.indices.contains(index+1) else{return 0...0}
        let left=project.shots[index], right=project.shots[index+1]
        guard !left.locked,!right.locked else{return 0...0}
        for shot in [left,right] where shot.kind != .title {
            guard let media=project.videos.first(where:{$0.id==shot.source}),
                  sourceFramesLeft(shot,media:media)>0 else{return 0...0}
        }
        let lower=max(1-left.frames,right.frames-108000)
        let upper=min(right.frames-1,108000-left.frames)
        return lower<=0 && upper>=0 ? lower...upper : 0...0
    }

    static func rollCut(after index:Int, by requested:Int, in project:inout Project) -> Bool {
        let limits=rollLimits(after:index,in:project)
        let shift=min(limits.upperBound,max(limits.lowerBound,requested))
        guard shift != 0 else{return false}
        for (i,change) in [(index,shift),(index+1,-shift)] {
            var shot=project.shots[i]
            let newLength=shot.frames+change
            if shot.kind != .title,let media=project.videos.first(where:{$0.id==shot.source}) {
                retimeRolledShot(&shot,media:media,newLength:newLength,atStart:i==index+1)
            }
            resizeShot(&shot,to:newLength)
            project.shots[i]=shot
        }
        return true
    }

    private static func retimeRolledShot(_ shot:inout Shot,media:Media,newLength:Int,atStart:Bool) {
        let change=newLength-shot.frames
        let available=sourceFramesLeft(shot,media:media)
        let motion=playback(shot,available:available)
        var hold=motion.hold
        var rate=motion.rate
        if rate>0 {
            let span=sourceSpan(shot,media:media)
            if atStart,change<0 {
                let advance=min(span-1,Int((Double(-change)*rate).rounded(.down)))
                shot.offset += advance
                if newLength<=hold {
                    rate=0
                    hold=0
                }
            } else if atStart,change>0 {
                // Extend towards the start of the source, then stretch the
                // same source interval if the requested lead is longer.
                let lead=min(shot.offset,Int((Double(change)*rate).rounded(.down)))
                shot.offset -= lead
                rate=min(rate,Double(span+lead)/Double(newLength-hold))
            } else if change<0 {
                hold=max(0,hold+change)
            } else {
                rate=min(rate,Double(available)/Double(newLength-hold))
            }
        }
        shot.playbackRate=rate
        shot.holdFrames=hold == 0 ? nil : min(hold,newLength-1)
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
