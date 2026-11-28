import AppKit
import CoreText

extension Engine {
    static func titleImage(_ text: String, style: String?, width: Int, height: Int, at url: URL) throws {
        let image=try titleFrame(text,style:style,width:width,height:height)
        guard let data=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {throw Failure("Ошибка записи титров")}
        try data.write(to:url)
    }

    static func titleFrame(_ text: String, style: String?, width: Int, height: Int) throws -> CGImage {
        guard let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure("Ошибка создания титров") }
        let light = style == "Светлый"
        ctx.setFillColor(CGColor(gray:light ? 0.96:0.045,alpha:1)); ctx.fill(CGRect(x:0,y:0,width:width,height:height))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let string = NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:CGFloat(width)/(style == "Трейлер" ? 15:21),weight:style == "Трейлер" ? .heavy:.semibold),.foregroundColor:light ? NSColor.black:NSColor.white,.paragraphStyle:paragraph])
        let setter = CTFramesetterCreateWithAttributedString(string)
        let w = CGFloat(width)*0.84, h = CGFloat(height)*0.9
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter,CFRange(),nil,CGSize(width:w,height:h),nil)
        let box = CGRect(x:(CGFloat(width)-w)/2,y:max(0,(CGFloat(height)-size.height)/2-5),width:w,height:min(h,size.height+10))
        CTFrameDraw(CTFramesetterCreateFrame(setter,CFRange(),CGPath(rect:box,transform:nil),nil),ctx)
        guard let image=ctx.makeImage() else {throw Failure("Ошибка создания титров")}
        return image
    }
    static func render(_ p: Project, to dest: URL, preview: Bool, range: Range<Int>? = nil, progress: (Int,Int)->Void) throws {
        let filmFrames=p.frames
        let musicDuration=p.music.flatMap {try? Self.musicDuration($0)}
        let tailFrames=musicDuration.map {p.musicTailFrames(duration:$0)} ?? 0
        let naturalMusicEnd=musicDuration.map {$0-p.musicStart<=Double(p.seconds)+0.000001} ?? false
        let finalFrames=filmFrames+tailFrames
        let opening=p.transition(at:0), closing=p.transition(at:p.shots.count)
        let automaticOpening=p.configuredTransition(at:0) == nil
        let automaticClosing=p.configuredTransition(at:p.shots.count) == nil
        let firstFrame=range?.lowerBound ?? 0
        let blackFrames=max(0,min(range?.upperBound ?? finalFrames,finalFrames)-max(firstFrame,filmFrames))
        let p=range.map { previewExcerpt(p,range:$0) } ?? p
        let outputFrames=p.frames+blackFrames
        let steps=p.shots.count+(blackFrames>0 ? 1:0)+1
        guard outputFrames>0 else { throw Failure("Сначала создайте монтаж") }
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
        let (width,height) = p.dimensions(longEdge:preview ? 640:p.width)
        var entries: [String] = []
        var hasOriginalAudio=false
        let total = filmFrames
        let intro = max(1,min(24,(total-1)/2))
        let outro = max(1,min(60,(total-1)/2))
        var cursor = firstFrame
        for (i,s) in p.shots.enumerated() {
            try Task.checkCancellation()
            progress(i,steps)
            let input=try visualInput(s,in:p,dir:dir,name:"title",width:width,height:height)
            var args=input.args
            var liveAudio:URL?
            let originalGain=p.originalGain(s)
            let rate=input.rate, hold=input.hold
            if let media=input.media,media.audio,originalGain>0,rate>0 {
                let sourceFrames=sourceSpan(s,media:media)
                liveAudio=try extractLiveAudio(media.url,offset:s.offset,frames:sourceFrames,in:dir)
            }
            if let liveAudio {
                hasOriginalAudio=true
                args += ["-i",liveAudio.path]
            } else {
                args += ["-f","lavfi","-i","anullsrc=r=48000:cl=stereo"]
            }
            var filters=pictureFilters(s,project:p,width:width,height:height,rate:rate,hold:hold,limit:input.limit)
            var cutZoom=p.cutZoom(at:i)
            if cursor != 0 {cutZoom.leading=0}
            if i+1==p.shots.count,cursor+s.frames != total {cutZoom.trailing=0}
            if cutZoom.leading>0 || cutZoom.trailing>0 {
                filters.append(zoomAtCutFilter(cutZoom,frames:s.frames,width:width,height:height))
            }
            var edges=[String]()
            // Apply fades in film time even when a dissolve spans several short shots.
            if automaticOpening,cursor < intro {
                edges += ["tpad=start=\(cursor)","fade=t=in:s=0:n=\(intro)",
                            "trim=start_frame=\(cursor)","setpts=PTS-STARTPTS"]
            }
            let fadeStart = max(0,total-1-outro)
            if automaticClosing,cursor+s.frames > fadeStart {
                let elapsed = max(0,cursor-fadeStart)
                edges += ["tpad=start=\(elapsed)","fade=t=out:s=\(max(0,fadeStart-cursor)):n=\(outro)",
                            "trim=start_frame=\(elapsed)","setpts=PTS-STARTPTS"]
            }
            let incoming=i>0 ? p.transition(at:i) : nil
            let pair=incoming?.style == .zoomCut ? nil : incoming
            let starts=cursor==0 && opening?.style != .zoomCut ? opening : nil
            let ends=cursor+s.frames==total && closing?.style != .zoomCut ? closing : nil
            if pair != nil || starts != nil || ends != nil {
                let normalize=["format=yuv444p","settb=1/30","setpts=N"]
                var graph=["[0:v]"+(filters+normalize).joined(separator:",")+"[head]"]
                var video="head"
                var nextInput=2
                if let pair {
                    let tail=transitionTail(p.shots[i-1],frames:pair.frames,in:p)
                    let extra=try visualInput(tail,in:p,dir:dir,name:"tail",width:width,height:height)
                    args += extra.args
                    let previous=pictureFilters(tail,project:p,width:width,height:height,rate:extra.rate,
                                               hold:extra.hold,limit:extra.limit,freezeZoom:false)
                    let left=(previous+["tpad=stop_mode=clone:stop=\(s.frames)"]+normalize).joined(separator:",")
                    graph += ["[\(nextInput):v]\(left)[tail]",
                              "[tail][\(video)]\(transitionFilter(pair))[paired]"]
                    video="paired"
                    nextInput += 1
                }
                if starts != nil || ends != nil {
                    args += ["-f","lavfi","-i","color=black:s=\(width)x\(height):r=30"]
                    let color=(["trim=end_frame=\(s.frames+1)"]+normalize).joined(separator:",")
                    if starts != nil,ends != nil {
                        graph.append("[\(nextInput):v]\(color),split[blackIn][blackOut]")
                    } else {
                        graph.append("[\(nextInput):v]\(color)[\(starts != nil ? "blackIn" : "blackOut")]")
                    }
                }
                if let starts {
                    let effect=CutTransition(style:starts.style,frames:max(1,min(starts.frames,s.frames)-1))
                    graph.append("[blackIn][\(video)]\(transitionFilter(effect))[opened]")
                    video="opened"
                }
                if let ends {
                    let length=min(ends.frames,s.frames)
                    let effect=CutTransition(style:ends.style,frames:max(1,length-1))
                    graph.append("[\(video)][blackOut]\(transitionFilter(effect,offset:s.frames-length))[closed]")
                    video="closed"
                }
                graph.append("[\(video)]"+(edges+["format=yuv420p"]).joined(separator:",")+"[picture]")
                args += ["-filter_complex",graph.joined(separator:";"),"-map","[picture]"]
            } else {
                args += ["-vf",(filters+edges).joined(separator:","),"-map","0:v:0"]
            }
            cursor += s.frames
            let name = String(format:"part%05d.mov",i)
            var audioFilters=["aresample=48000"]
            if liveAudio != nil {
                if rate != 1 {
                    var tempo=rate
                    while tempo < 0.5 {audioFilters.append("atempo=0.5");tempo /= 0.5}
                    while tempo > 2 {audioFilters.append("atempo=2");tempo /= 2}
                    audioFilters.append("atempo=\(tempo)")
                }
                audioFilters += ["atrim=duration=\(sec(max(1,s.frames-hold)))","volume=\(originalGain)"]
            }
            audioFilters += ["apad","atrim=duration=\(sec(s.frames))","asetpts=PTS-STARTPTS"]
            args += ["-map","1:a:0","-af",audioFilters.joined(separator:","),"-ac","2","-c:a","pcm_s16le","-c:v","libx264","-preset",preview ? "ultrafast":"veryfast","-crf",preview ? "26":"18","-threads","4","-t",sec(s.frames),dir.appendingPathComponent(name).path]
            _ = try ff(args)
            entries.append("file '\(name)'")
        }
        try Task.checkCancellation()
        if blackFrames>0 {
            progress(entries.count,steps)
            let name="music-tail.mov"
            _ = try ff(["-f","lavfi","-i","color=black:s=\(width)x\(height):r=30",
                        "-f","lavfi","-i","anullsrc=r=48000:cl=stereo",
                        "-c:v","libx264","-pix_fmt","yuv420p",
                        "-preset",preview ? "ultrafast":"veryfast","-crf",preview ? "26":"18",
                        "-threads","4","-c:a","pcm_s16le","-t",sec(blackFrames),dir.appendingPathComponent(name).path])
            entries.append("file '\(name)'")
        }
        try Task.checkCancellation()
        progress(entries.count,steps)
        let list = dir.appendingPathComponent("list.txt")
        try (entries.joined(separator:"\n")+"\n").write(to:list,atomically:true,encoding:.utf8)
        var mix = ["-f","concat","-safe","1","-i",list.path]
        func audioFade(endingAt end:Int) -> String {
            let length=min(60,max(1,end/2))
            let offset=end-length-firstFrame
            return offset>=0 && offset<outputFrames
                ? "afade=t=out:st=\(sec(offset)):d=\(sec(length))" : "anull"
        }
        let tail=audioFade(endingAt:finalFrames)
        if let music = p.music {
            var volume="volume=\(p.musicVolume)"
            if p.duckMusicUnderSpeech != false,hasOriginalAudio,p.musicVolume>0 {
                let audio=dir.appendingPathComponent("speech-analysis.wav")
                _ = try ff(mix+["-map","0:a","-ac","1","-ar","16000","-af","apad=pad_dur=1","-c:a","pcm_s16le",audio.path])
                try Task.checkCancellation()
                do {
                    let regions=try MusicDucking.speech(in:audio)
                    volume=MusicDucking.volumeFilter(musicVolume:p.musicVolume,speech:regions)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw Failure("Не удалось распознать речь. Отключите «Приглушать музыку под речь» в настройках звука и повторите. \(error.localizedDescription)")
                }
            }
            let originalFade=tailFrames>0 ? audioFade(endingAt:filmFrames) : "anull"
            let musicFade=tailFrames>0 && !naturalMusicEnd ? tail : "anull"
            let mixFade=tailFrames>0 ? "anull" : tail
            let mixFilter="[1:a]\(volume),\(musicFade)[bed];[0:a]\(originalFade)[original];" +
                "[original][bed]amix=inputs=2:duration=first:normalize=0,alimiter=limit=0.95:latency=1,\(mixFade)[a]"
            mix += ["-ss","\(p.musicStart)","-i",music.path,"-filter_complex",mixFilter,"-map","0:v","-map","[a]"]
        } else { mix += ["-map","0:v","-map","0:a","-af",tail] }
        let staging = dest.deletingLastPathComponent().appendingPathComponent(".roll-\(UUID().uuidString).mp4")
        defer { try? fm.removeItem(at:staging) }
        _ = try ff(mix + ["-c:v","copy","-c:a","aac","-b:a","192k","-movflags","+faststart","-t",sec(outputFrames),staging.path])
        try Task.checkCancellation()
        if fm.fileExists(atPath:dest.path) { _ = try fm.replaceItemAt(dest,withItemAt:staging) }
        else { try fm.moveItem(at:staging,to:dest) }
        progress(steps,steps)
    }
    private static func zoomAtCutFilter(_ zoom:CutZoom,frames:Int,width:Int,height:Int) -> String {
        let enter=zoom.leading>0 ? "clip(1-on/\(max(1,zoom.leading-1)),0,1)" : "0"
        let exit=zoom.trailing>0 ? "clip(1-(\(frames-1)-on)/\(max(1,zoom.trailing-1)),0,1)" : "0"
        let amount="1+\(CutZoom.amount)*pow(max(\(enter),\(exit)),\(CutZoom.curve))"
        return "zoompan=z='\(amount)':x='iw/2-iw/zoom/2':y='ih/2-ih/zoom/2':d=1:s=\(width)x\(height):fps=30"
    }

    private static func transitionFilter(_ transition:CutTransition,offset:Int=0) -> String {
        let style=transition.style
        let base="xfade=transition=\(style.ffmpeg):duration=\(sec(transition.frames)):offset=\(sec(offset))"
        let expression:String
        switch style {
        case .dipBlack,.dipWhite:
            let luma=style == .dipBlack ? 16 : 235
            let fill="if(eq(PLANE,0),\(luma),128)"
            let picture="if(gte(P,0.5),A,B)"
            let visible="min(1,max(0,(abs(P-0.5)-0.1)/0.4))"
            expression="\(fill)+(\(picture)-\(fill))*\(visible)"
        case .zoomTransition:
            let outgoing=scaledSample("a",scale:"1+0.42*min(1,2*(1-P))")
            let incoming=scaledSample("b",scale:"1+0.42*min(1,2*P)")
            expression="P*\(outgoing)+(1-P)*\(incoming)"
        case .pushIn:
            let size="((1-P)*(1-P)*(1+2*P))"
            let inside="lt(abs(X-W/2),W*\(size)/2)*lt(abs(Y-H/2),H*\(size)/2)"
            let outgoing=scaledSample("a",scale:"1+0.16*\(size)")
            let incoming=scaledSample("b",scale:"max(0.001,\(size))")
            expression="if(gte(1-P,1),B,if(\(inside),\(incoming),\(outgoing)))"
        default:
            return base
        }
        return base+":expr='\(expression)'"
    }

    // The transition inputs are normalized to three full-resolution YUV planes.
    private static func scaledSample(_ input:String,scale:String) -> String {
        let x="W/2+(X-W/2)/(\(scale))", y="H/2+(Y-H/2)/(\(scale))"
        return "if(eq(PLANE,0),\(input)0(\(x),\(y)),if(eq(PLANE,1),\(input)1(\(x),\(y)),\(input)2(\(x),\(y))))"
    }

    private static func visualInput(_ shot:Shot,in project:Project,dir:URL,name:String,width:Int,height:Int) throws
        -> (args:[String],media:Media?,rate:Double,hold:Int,limit:Int?) {
        if shot.kind == .title {
            let png=dir.appendingPathComponent(name+".png")
            try titleImage(shot.title,style:shot.titleStyle,width:width,height:height,at:png)
            return (["-loop","1","-framerate","30","-i",png.path],nil,speed(shot),0,nil)
        }
        guard let media=project.videos.first(where:{$0.id==shot.source}) else {throw Failure("Отсутствует исходник кадра")}
        if !project.vertical {
            let source=media.displayWidth == nil ? try inspect(media.url) : media
            guard source.landscape else{throw Failure("На шкале есть вертикальное видео. Пересоберите монтаж для 16:9 или выберите 9:16.")}
        }
        let available=max(1,sourceFramesLeft(shot,media:media))
        let motion=playback(shot,available:available)
        return (["-ss",sec(shot.offset),"-i",media.url.path],media,motion.rate,motion.hold,shot.sourceEnd == nil ? nil : available)
    }

    private static func pictureFilters(_ s:Shot,project p:Project,width:Int,height:Int,rate:Double,hold:Int,
                                       limit sourceFramesLimit:Int?,freezeZoom:Bool=true) -> [String] {
        var filters = ["setpts=PTS-STARTPTS"]
        if let limit=sourceFramesLimit {filters.append("trim=end=\(sec(limit))")}
        if rate == 0 { filters += ["trim=end_frame=1"] }
        else if rate != 1 { filters += ["setpts=PTS/\(rate)"] }
        filters += ["fps=30:start_time=0:eof_action=pass","trim=end_frame=\(max(1,s.frames-hold))"]
        if p.vertical {
            let x = max(0,min(1,s.cropX ?? 0.5)), y = max(0,min(1,s.cropY ?? 0.5))
            filters += ["scale=\(width):\(height):force_original_aspect_ratio=increase:force_divisible_by=2:reset_sar=1",
                        "crop=\(width):\(height):(iw-ow)*\(x):(ih-oh)*\(y)"]
        } else {
            filters += ["scale=\(width):\(height):force_original_aspect_ratio=decrease:force_divisible_by=2:reset_sar=1",
                        "pad=\(width):\(height):(ow-iw)/2:(oh-ih)/2"]
        }
        filters += ["setsar=1","tpad=stop_mode=clone:stop_duration=\(sec(s.frames))","trim=end_frame=\(s.frames)","format=yuv420p"]
        if p.grade == "Чёрно-белый" || s.effects.contains(where:{$0.name.contains("=bw")}) { filters += ["hue=s=0"] }
        if p.grade == "Тёплый" { filters += ["colorbalance=rs=0.06:bs=-0.05"] }
        if p.grade == "Холодный" { filters += ["colorbalance=rs=-0.05:bs=0.06"] }
        if let zoom = s.effects.first(where:{$0.name.contains("scale")}) {
            let factor = zoom.name.contains("125") ? "1.25" : zoom.name.contains("dynamic") ? "1+0.15*on/\(s.frames)" : "1.15"
            filters += ["zoompan=z='\(factor)':x='iw/2-iw/zoom/2':y='ih/2-ih/zoom/2':d=1:s=\(width)x\(height):fps=30"]
        }
        if freezeZoom && (hold > 0 || rate == 0) {
            let begin = rate == 0 ? 0 : s.frames-hold
            let length = max(1,s.frames-begin-1)
            filters += ["zoompan=z='1+0.18*max(0,on-\(begin))/\(length)':x='iw/2-iw/zoom/2':y='ih/2-ih/zoom/2':d=1:s=\(width)x\(height):fps=30"]
        }
        for e in s.effects where e.name.contains("fade") || e.name.contains("flash") {
            let incoming = e.name.contains("-in")
            let color = e.name.contains("flash") ? "white" : "black"
            // Offset the filter clock so fades spanning neighbouring shots stay continuous.
            let shift = max(0,-e.start)
            filters += ["setpts=PTS+\(shift)/30/TB","fade=t=\(incoming ? "in":"out"):s=\(max(0,e.start)):n=\(max(1,e.frames)):c=\(color)","setpts=PTS-STARTPTS"]
        }
        return filters
    }

    static func previewExcerpt(_ project:Project,range:Range<Int>) -> Project {
        var excerpt=project
        excerpt.musicStart += Double(range.lowerBound)/30
        var cursor=0
        excerpt.shots=project.shots.compactMap { shot in
            let start=cursor
            cursor += shot.frames
            let left=max(0,range.lowerBound-start)
            let right=min(shot.frames,range.upperBound-start)
            guard left < right else{return nil}
            var part=shot
            part.frames=right-left
            if left>0 {part.incomingTransition=nil}
            if shot.kind != .title, let media=project.videos.first(where:{$0.id==shot.source}) {
                let motion=playback(shot,available:max(1,sourceFramesLeft(shot,media:media)))
                let moving=shot.frames-motion.hold
                let advance=min(left,moving-1)
                part.offset=min(media.frames-1,part.offset+Int((Double(advance)*motion.rate).rounded(.down)))
                part.holdFrames=min(part.frames-1,max(0,right-max(left,moving)))
                part.playbackRate=left >= moving ? 0 : motion.rate
            }
            part.effects=shot.effects.map { Effect(name:$0.name,start:$0.start-left,frames:$0.frames) }
            return part
        }
        return excerpt
    }

    static func sec(_ frames: Int) -> String { String(format:"%.9f",Double(frames)/30) }
}
