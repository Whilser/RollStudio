import AppKit
import CoreText

extension Engine {
    static func titleImage(_ text: String, style: String?, width: Int, height: Int, at url: URL) throws {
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
        guard let image = ctx.makeImage(), let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { throw Failure("Ошибка записи титров") }
        try data.write(to:url)
    }
    static func render(_ p: Project, to dest: URL, preview: Bool, progress: (Int,Int)->Void) throws {
        guard !p.shots.isEmpty else { throw Failure("Сначала создайте монтаж") }
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
        let (width,height) = p.dimensions(longEdge:preview ? 640:p.width)
        var entries: [String] = []
        let total = p.frames
        let intro = max(1,min(24,(total-1)/2))
        let outro = max(1,min(60,(total-1)/2))
        var cursor = 0
        for (i,s) in p.shots.enumerated() {
            try Task.checkCancellation()
            progress(i,p.shots.count+1)
            var args: [String], liveAudio: URL?
            let originalGain=p.originalGain(s)
            var rate = speed(s)
            var hold = min(s.frames-1,max(0,s.holdFrames ?? 0))
            if s.kind == .title {
                let png = dir.appendingPathComponent("title.png")
                try titleImage(s.title,style:s.titleStyle,width:width,height:height,at:png)
                args = ["-loop","1","-framerate","30","-i",png.path]
            } else {
                guard let m = p.videos.first(where:{$0.id == s.source}) else { throw Failure("У блока №\(i+1) отсутствует исходник") }
                if !p.vertical {
                    let source = m.displayWidth == nil ? try inspect(m.url) : m
                    guard source.landscape else {throw Failure("Блок №\(i+1) содержит вертикальное видео. Пересоберите монтаж для 16:9 или выберите 9:16.")}
                }
                args = ["-ss",sec(s.offset),"-i",m.url.path]
                if s.kind == .montage && rate > 0 {
                    let available = Double(max(1,m.frames-s.offset))
                    if available < Double(s.frames-hold)*rate {
                        rate = max(0.5, min(rate,available/Double(s.frames-hold)))
                        hold = max(hold,s.frames-Int(available/rate))
                    }
                }
                if m.audio && originalGain > 0 && rate > 0 {
                    let movingFrames=max(1,s.frames-hold)
                    let sourceFrames=min(max(1,m.frames-s.offset),max(1,Int(ceil(Double(movingFrames)*rate))))
                    liveAudio = try extractLiveAudio(m.url,offset:s.offset,frames:sourceFrames,in:dir)
                }
            }
            if let liveAudio { args += ["-i",liveAudio.path] }
            else { args += ["-f","lavfi","-i","anullsrc=r=48000:cl=stereo"] }
            var filters = ["setpts=PTS-STARTPTS"]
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
            if hold > 0 || rate == 0 {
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
            // Apply fades in film time even when a dissolve spans several short shots.
            if cursor < intro {
                filters += ["tpad=start=\(cursor)","fade=t=in:s=0:n=\(intro)",
                            "trim=start_frame=\(cursor)","setpts=PTS-STARTPTS"]
            }
            let fadeStart = max(0,total-1-outro)
            if cursor+s.frames > fadeStart {
                let elapsed = max(0,cursor-fadeStart)
                filters += ["tpad=start=\(elapsed)","fade=t=out:s=\(max(0,fadeStart-cursor)):n=\(outro)",
                            "trim=start_frame=\(elapsed)","setpts=PTS-STARTPTS"]
            }
            cursor += s.frames
            let name = String(format:"part%05d.mov",i)
            var audioFilters=["aresample=48000"]
            if liveAudio != nil {
                if rate != 1 {audioFilters.append("atempo=\(rate)")}
                audioFilters += ["atrim=duration=\(sec(max(1,s.frames-hold)))","volume=\(originalGain)"]
            }
            audioFilters += ["apad","atrim=duration=\(sec(s.frames))","asetpts=PTS-STARTPTS"]
            args += ["-map","0:v:0","-map","1:a:0","-vf",filters.joined(separator:","),"-af",audioFilters.joined(separator:","),"-ac","2","-c:a","pcm_s16le","-c:v","libx264","-preset",preview ? "ultrafast":"veryfast","-crf",preview ? "26":"18","-threads","4","-t",sec(s.frames),dir.appendingPathComponent(name).path]
            _ = try ff(args)
            entries.append("file '\(name)'")
        }
        try Task.checkCancellation()
        progress(p.shots.count,p.shots.count+1)
        let list = dir.appendingPathComponent("list.txt")
        try (entries.joined(separator:"\n")+"\n").write(to:list,atomically:true,encoding:.utf8)
        var mix = ["-f","concat","-safe","1","-i",list.path]
        if let music = p.music {
            mix += ["-ss","\(p.musicStart)","-i",music.path,"-filter_complex","[1:a]volume=\(p.musicVolume)[bed];[0:a][bed]amix=inputs=2:duration=first:normalize=0,alimiter=limit=0.95:latency=1,\(audioEdges(total))[a]","-map","0:v","-map","[a]"]
        } else { mix += ["-map","0:v","-map","0:a","-af",audioEdges(total)] }
        let staging = dest.deletingLastPathComponent().appendingPathComponent(".roll-\(UUID().uuidString).mp4")
        defer { try? fm.removeItem(at:staging) }
        _ = try ff(mix + ["-c:v","copy","-c:a","aac","-b:a","192k","-movflags","+faststart","-t",sec(p.frames),staging.path])
        try Task.checkCancellation()
        if fm.fileExists(atPath:dest.path) { _ = try fm.replaceItemAt(dest,withItemAt:staging) }
        else { try fm.moveItem(at:staging,to:dest) }
        progress(p.shots.count+1,p.shots.count+1)
    }
    static func audioEdges(_ frames:Int)->String {
        let length=min(60,max(1,frames/2))
        return "afade=t=out:st=\(sec(frames-length)):d=\(sec(length))"
    }
    static func sec(_ frames: Int) -> String { String(format:"%.9f",Double(frames)/30) }
}
