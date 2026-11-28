import AVFoundation
import CoreImage
import CoreGraphics

struct PreviewComposition: @unchecked Sendable {
    let asset: AVComposition
    let video: AVVideoComposition
    let audio: AVAudioMix

    @MainActor func playerItem() -> AVPlayerItem {
        let item=AVPlayerItem(asset:asset)
        item.videoComposition=video
        item.audioMix=audio
        return item
    }
}

/// The preview is an edit list over the original files. It never writes a movie.
actor LivePreview {
    private struct Track {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let range: CMTimeRange
    }

    private struct Source {
        let video: Track?
        let audio: Track?
        let transform: CGAffineTransform
        let frameDuration: CMTime

        static func read(_ url:URL) async throws -> Source {
            let asset=AVURLAsset(url:url)
            async let videoTracks=asset.loadTracks(withMediaType:.video)
            async let audioTracks=asset.loadTracks(withMediaType:.audio)
            let video=try await videoTracks.first
            let audio=(try? await audioTracks)?.first
            return try await Source(
                video:video.mapAsync {try await Track(asset:asset,track:$0,range:$0.load(.timeRange))},
                audio:audio.mapAsync {try await Track(asset:asset,track:$0,range:$0.load(.timeRange))},
                transform:video?.load(.preferredTransform) ?? .identity,
                frameDuration:video?.load(.minFrameDuration) ?? time(1)
            )
        }
    }

    private var sources:[URL:Source]=[:]

    func makeComposition(_ project:Project,clock:URL?,musicDuration:Double?=nil) async throws -> PreviewComposition {
        let urls=Set(project.videos.filter { media in project.shots.contains {$0.source==media.id && $0.kind != .title} }.map(\.url))
        let needsClock=project.music != nil || project.shots.contains {$0.kind == .title}
        let requested=urls.union([project.music,needsClock ? clock:nil].compactMap{$0})
        sources=sources.filter { requested.contains($0.key) }
        let missing=requested.filter { sources[$0] == nil }
        try await withThrowingTaskGroup(of:(URL,Source).self) { group in
            for url in missing {
                group.addTask { (url,try await Source.read(url)) }
            }
            for try await (url,source) in group {sources[url]=source}
        }
        try Task.checkCancellation()

        let composition=AVMutableComposition()
        guard let picture=composition.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid),
              let original=composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid),
              let music=composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)
        else {throw Failure("Не удалось открыть предпросмотр")}
        let originalMix=AVMutableAudioMixInputParameters(track:original)
        let musicMix=AVMutableAudioMixInputParameters(track:music)
        let (width,height)=project.dimensions(longEdge:640)
        var instructions:[PreviewInstruction]=[]
        var cursor=0
        var hasOriginal=false, hasMusic=false

        func insertShot(_ shot:Shot,on track:AVMutableCompositionTrack,at cursor:Int,
                        index:Int,withAudio:Bool) throws -> PreviewLayer {
            let at=Self.time(cursor)
            let duration=Self.time(shot.frames)
            var transform=CGAffineTransform.identity
            var title:CIImage?
            var freezeStart:Int?
            if shot.kind == .title {
                guard let clock,let source=sources[clock]?.video else {throw Failure("Недоступен ресурс предпросмотра титров")}
                let slice=CMTimeRange(start:source.range.start,duration:Self.time(1))
                try Self.insert(slice,track:source.track,on:track,at:at,duration:duration)
                title=CIImage(cgImage:try Engine.titleFrame(shot.title,style:shot.titleStyle,width:width,height:height))
            } else {
                guard let media=project.videos.first(where:{$0.id==shot.source}),
                      let source=sources[media.url],let video=source.video
                else {throw Failure("У кадра №\(index+1) отсутствует доступный исходник")}
                transform=source.transform
                let start=CMTimeAdd(video.range.start,Self.time(shot.offset))
                let available=CMTimeSubtract(video.range.end,start)
                guard available > .zero else {throw Failure("Точка входа кадра №\(index+1) за пределами исходника")}
                let motion=Engine.playback(shot,available:max(1,Engine.sourceFramesLeft(shot,media:media)))
                let moving=motion.rate == 0 ? 0 : shot.frames-motion.hold
                let span=Engine.sourceSpan(shot,media:media)
                let sourceDuration=min(available,Self.time(span))
                if moving>0 {
                    let slice=CMTimeRange(start:start,duration:sourceDuration)
                    try Self.insert(slice,track:video.track,on:track,at:at,duration:Self.time(moving))
                    let gain=project.originalGain(shot)
                    if withAudio,gain > 0, let audio=source.audio {
                        // Keep audio aligned with the video even when the source tracks start at different times.
                        let overlap=CMTimeRangeGetIntersection(slice,otherRange:audio.range)
                        if overlap.isValid,overlap.duration > .zero {
                            let scale=Self.time(moving).seconds/sourceDuration.seconds
                            let audioAt=CMTimeAdd(at,Self.seconds(CMTimeSubtract(overlap.start,start).seconds*scale))
                            let audioDuration=min(Self.seconds(overlap.duration.seconds*scale),
                                                  CMTimeSubtract(Self.time(cursor+moving),audioAt))
                            if audioDuration > .zero {
                                try Self.insert(overlap,track:audio.track,on:original,at:audioAt,duration:audioDuration)
                                Self.applyGain(Float(gain),to:originalMix,from:audioAt,to:CMTimeAdd(audioAt,audioDuration),total:project.frames)
                                hasOriginal=true
                            }
                        }
                    }
                }
                if moving < shot.frames {
                    if withAudio {freezeStart=moving}
                    let quantum=source.frameDuration.isNumeric && source.frameDuration > .zero
                        ? source.frameDuration : Self.time(1)
                    let stillLength=min(quantum,sourceDuration)
                    let stillStart=CMTimeSubtract(CMTimeAdd(start,sourceDuration),stillLength)
                    let still=CMTimeRange(start:stillStart,duration:stillLength)
                    try Self.insert(still,track:video.track,on:track,at:Self.time(cursor+moving),duration:Self.time(shot.frames-moving))
                }
            }
            return PreviewLayer(shot:shot,track:track.trackID,transform:transform,still:title,freezeStart:freezeStart)
        }

        var outgoing:AVMutableCompositionTrack?
        for (index,shot) in project.shots.enumerated() {
            try Task.checkCancellation()
            let current=try insertShot(shot,on:picture,at:cursor,index:index,withAudio:true)
            let cutZoom=project.cutZoom(at:index)
            var leading=0
            if index>0,let transition=project.transition(at:index),transition.style != .zoomCut {
                if outgoing == nil {
                    outgoing=composition.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid)
                }
                guard let outgoing else{throw Failure("Не удалось открыть переход")}
                let tail=Engine.transitionTail(project.shots[index-1],frames:transition.frames,in:project)
                let previous=try insertShot(tail,on:outgoing,at:cursor,index:index-1,withAudio:false)
                leading=transition.frames
                instructions.append(PreviewInstruction(current:current,from:cursor,total:project.frames,
                    start:cursor,length:leading,project:project,cutZoom:cutZoom,
                    previous:previous,cut:transition))
            }
            if leading<shot.frames {
                instructions.append(PreviewInstruction(current:current,from:cursor,total:project.frames,
                    start:cursor+leading,length:shot.frames-leading,project:project,cutZoom:cutZoom))
            }
            cursor += shot.frames
        }

        let musicSource=project.music.flatMap {sources[$0]?.audio}
        let duration=musicSource.map {musicDuration ?? $0.range.duration.seconds}
        let blackFrames=duration.map {project.musicTailFrames(duration:$0)} ?? 0
        let naturalMusicEnd=duration.map {$0-project.musicStart<=Double(project.seconds)+0.000001} ?? false
        if blackFrames>0 {
            guard let clock,let video=sources[clock]?.video else {throw Failure("Недоступен ресурс предпросмотра")}
            let slice=CMTimeRange(start:video.range.start,duration:Self.time(1))
            try Self.insert(slice,track:video.track,on:picture,at:Self.time(cursor),duration:Self.time(blackFrames))
            let black=CIImage(color:.black).cropped(to:CGRect(x:0,y:0,width:width,height:height))
            let layer=PreviewLayer(shot:Shot(kind:.title,frames:blackFrames),track:picture.trackID,transform:.identity,
                                   still:black,freezeStart:nil)
            instructions.append(PreviewInstruction(current:layer,from:cursor,total:project.frames,start:cursor,
                                    length:blackFrames,project:project,cutZoom:CutZoom(),blackTail:true))
            cursor += blackFrames
        }

        if project.musicVolume>0,let source=musicSource {
            let start=CMTimeAdd(source.range.start,Self.seconds(project.musicStart))
            let span=min(Self.time(cursor),CMTimeSubtract(source.range.end,start))
            if span > .zero {
                try music.insertTimeRange(CMTimeRange(start:start,duration:span),of:source.track,at:.zero)
                if blackFrames>0 && naturalMusicEnd {
                    musicMix.setVolume(Float(project.musicVolume),at:.zero)
                } else {
                    Self.applyGain(Float(project.musicVolume),to:musicMix,from:.zero,to:span,total:cursor)
                }
                hasMusic=true
            }
        }
        if !hasOriginal {composition.removeTrack(original)}
        if !hasMusic {composition.removeTrack(music)}
        let video=AVMutableVideoComposition()
        video.customVideoCompositorClass=PreviewCompositor.self
        video.renderSize=CGSize(width:width,height:height)
        video.frameDuration=Self.time(1)
        video.instructions=instructions
        let mix=AVMutableAudioMix()
        mix.inputParameters=(hasOriginal ? [originalMix] : [])+(hasMusic ? [musicMix] : [])
        return PreviewComposition(asset:composition,video:video,audio:mix)
    }

    private static func insert(_ range:CMTimeRange,track:AVAssetTrack,on target:AVMutableCompositionTrack,
                               at:CMTime,duration:CMTime) throws {
        try target.insertTimeRange(range,of:track,at:at)
        if range.duration != duration {
            target.scaleTimeRange(CMTimeRange(start:at,duration:range.duration),toDuration:duration)
        }
    }

    private static func applyGain(_ gain:Float,to mix:AVMutableAudioMixInputParameters,from:CMTime,to:CMTime,total:Int) {
        let length=min(60,max(1,total/2))
        let fadeStart=time(total-length)
        func volume(_ at:CMTime)->Float {
            gain*Float(max(0,min(1,CMTimeSubtract(time(total),at).seconds/time(length).seconds)))
        }
        mix.setVolume(volume(from),at:from)
        let start=max(from,fadeStart)
        if to>start {
            mix.setVolumeRamp(fromStartVolume:volume(start),toEndVolume:volume(to),timeRange:CMTimeRange(start:start,end:to))
        }
    }

    static func time(_ frames:Int)->CMTime {CMTime(value:Int64(frames),timescale:30)}
    private static func seconds(_ value:Double)->CMTime {CMTime(seconds:value,preferredTimescale:60000)}
}

private extension Optional {
    func mapAsync<T>(_ convert:(Wrapped) async throws -> T) async rethrows -> T? {
        if let value=self {return try await convert(value)}
        return nil
    }
}

private struct PreviewLayer {
    let shot: Shot
    let track: CMPersistentTrackID
    let transform: CGAffineTransform
    let still: CIImage?
    let freezeStart: Int?
}

private final class PreviewInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let current: PreviewLayer
    let previous: PreviewLayer?
    let cut: CutTransition?
    let from: Int
    let total: Int
    let vertical: Bool
    let grade: String
    let opening: CutTransition?
    let closing: CutTransition?
    let automaticOpening: Bool
    let automaticClosing: Bool
    let cutZoom: CutZoom
    let blackTail: Bool

    let passthroughTrackID=kCMPersistentTrackID_Invalid
    let enablePostProcessing=true
    let containsTweening=true
    var requiredSourceTrackIDs:[NSValue]? {
        [current.track,previous?.track].compactMap { $0.map {NSNumber(value:$0)} }
    }

    init(current:PreviewLayer,from:Int,total:Int,start:Int,length:Int,project:Project,cutZoom:CutZoom,
         previous:PreviewLayer?=nil,cut:CutTransition?=nil,blackTail:Bool=false) {
        self.current=current
        self.previous=previous
        self.cut=cut
        self.from=from
        self.total=total
        self.cutZoom=cutZoom
        self.blackTail=blackTail
        vertical=project.vertical
        grade=project.grade
        opening=project.transition(at:0)
        closing=project.transition(at:project.shots.count)
        automaticOpening=project.configuredTransition(at:0) == nil
        automaticClosing=project.configuredTransition(at:project.shots.count) == nil
        timeRange=CMTimeRange(start:LivePreview.time(start),duration:LivePreview.time(length))
    }
}

private final class PreviewCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let context=CIContext(options:[.cacheIntermediates:false])
    private let outputSpace=CGColorSpace(name:CGColorSpace.sRGB)!
    private let pixelFormat:[String:any Sendable]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA]
    var sourcePixelBufferAttributes:[String:any Sendable]? {pixelFormat}
    var requiredPixelBufferAttributesForRenderContext:[String:any Sendable] {pixelFormat}

    func renderContextChanged(_ newRenderContext:AVVideoCompositionRenderContext) {}

    func startRequest(_ request:AVAsynchronousVideoCompositionRequest) {
        guard let instruction=request.videoCompositionInstruction as? PreviewInstruction,
              let output=request.renderContext.newPixelBuffer() else {
            request.finish(with:Failure("Не удалось вывести кадр предпросмотра"))
            return
        }
        let bounds=CGRect(origin:.zero,size:request.renderContext.size)
        if instruction.blackTail {
            context.render(CIImage(color:.black),to:output,bounds:bounds,colorSpace:outputSpace)
            request.finish(withComposedVideoFrame:output)
            return
        }
        let frame=Int(CMTimeConvertScale(request.compositionTime,timescale:30,method:.roundHalfAwayFromZero).value)
        let local=max(0,frame-instruction.from)
        var image=picture(instruction.current,in:instruction,request:request,bounds:bounds,local:local)
        let zoom=instruction.cutZoom
        if zoom.leading>0 || zoom.trailing>0 {
            let remaining=instruction.current.shot.frames-1-local
            let enter=zoom.leading>0 ? clamp(1-Double(local)/Double(max(1,zoom.leading-1))) : 0
            let exit=zoom.trailing>0 ? clamp(1-Double(remaining)/Double(max(1,zoom.trailing-1))) : 0
            let factor=1+CutZoom.amount*pow(max(enter,exit),CutZoom.curve)
            if factor>1 {image=scaled(image,by:factor,in:bounds)}
        }
        if let cut=instruction.cut,let previous=instruction.previous {
            let tail=picture(previous,in:instruction,request:request,bounds:bounds,local:local)
            let progress=clamp(Double(local)/Double(cut.frames))
            image=transition(cut.style,from:tail,to:image,progress:progress,bounds:bounds)
        }
        let total=instruction.total
        let black=CIImage(color:.black).cropped(to:bounds)
        if let opening=instruction.opening,opening.style != .zoomCut,frame<opening.frames {
            image=transition(opening.style,from:black,to:image,
                             progress:clamp(Double(frame)/Double(opening.frames-1)),bounds:bounds)
        }
        if let closing=instruction.closing,closing.style != .zoomCut,frame>=total-closing.frames {
            image=transition(closing.style,from:image,to:black,
                             progress:clamp(Double(frame-total+closing.frames)/Double(closing.frames-1)),bounds:bounds)
        }
        let intro=max(1,min(24,(total-1)/2)), outro=max(1,min(60,(total-1)/2))
        let openingVisibility=instruction.automaticOpening ? clamp(Double(frame)/Double(intro)) : 1
        let closingVisibility=instruction.automaticClosing ? clamp(Double(total-1-frame)/Double(outro)) : 1
        image=fade(image,visible:min(openingVisibility,closingVisibility),color:.black)
        context.render(image,to:output,bounds:bounds,colorSpace:outputSpace)
        request.finish(withComposedVideoFrame:output)
    }

    private func picture(_ layer:PreviewLayer,in instruction:PreviewInstruction,
                         request:AVAsynchronousVideoCompositionRequest,bounds:CGRect,local:Int) -> CIImage {
        var image:CIImage
        if let title=layer.still {
            image=title
        } else if let buffer=request.sourceFrame(byTrackID:layer.track) {
            let flip=CGAffineTransform(scaleX:1,y:-1)
            image=CIImage(cvPixelBuffer:buffer).transformed(by:flip.concatenating(layer.transform).concatenating(flip))
            let extent=image.extent
            let sx=bounds.width/extent.width, sy=bounds.height/extent.height
            let scale=instruction.vertical ? max(sx,sy) : min(sx,sy)
            let offsetX=(bounds.width-extent.width*scale)*(instruction.vertical ? clamp(layer.shot.cropX ?? 0.5) : 0.5)
            let offsetY=(bounds.height-extent.height*scale)*(instruction.vertical ? 1-clamp(layer.shot.cropY ?? 0.5) : 0.5)
            image=image.transformed(by:CGAffineTransform(a:scale,b:0,c:0,d:scale,
                                                        tx:offsetX-extent.minX*scale,ty:offsetY-extent.minY*scale))
        } else {
            image=CIImage(color:.black)
        }
        image=image.composited(over:CIImage(color:.black)).cropped(to:bounds)
        let shot=layer.shot
        if instruction.grade == "Чёрно-белый" || shot.effects.contains(where:{$0.name.contains("=bw")}) {
            image=image.applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:0])
        } else if instruction.grade == "Тёплый" || instruction.grade == "Холодный" {
            let warm=instruction.grade == "Тёплый"
            image=image.applyingFilter("CIColorMatrix",parameters:["inputBiasVector":CIVector(x:warm ? 0.06:-0.05,y:0,z:warm ? -0.05:0.06,w:0)])
        }
        var zoom=1.0
        if let effect=shot.effects.first(where:{$0.name.contains("scale")}) {
            zoom=effect.name.contains("125") ? 1.25 : effect.name.contains("dynamic") ? 1+0.15*Double(local)/Double(shot.frames) : 1.15
        }
        if let begin=layer.freezeStart {
            zoom *= 1+0.18*clamp(Double(local-begin)/Double(max(1,shot.frames-begin-1)))
        }
        if zoom != 1 {
            image=image.transformed(by:CGAffineTransform(a:zoom,b:0,c:0,d:zoom,
                                                        tx:bounds.midX*(1-zoom),ty:bounds.midY*(1-zoom)))
        }
        for effect in shot.effects where effect.name.contains("fade") || effect.name.contains("flash") {
            let amount=clamp(Double(local-effect.start)/Double(max(1,effect.frames)))
            image=fade(image,visible:effect.name.contains("-in") ? amount : 1-amount,
                       color:effect.name.contains("flash") ? .white : .black)
        }
        return image.cropped(to:bounds)
    }

    private func transition(_ style:CutStyle,from:CIImage,to:CIImage,progress:Double,bounds:CGRect) -> CIImage {
        if progress<=0 {return from}
        if progress>=1 {return to}
        switch style {
        case .dissolve:
            return dissolve(from,to,progress:progress)
        case .dipBlack,.dipWhite:
            let color:CIColor=style == .dipBlack ? .black : .white
            let visible=clamp((abs(progress-0.5)-0.1)/0.4)
            return fade(progress<0.5 ? from:to,visible:visible,color:color)
        case .wipeLeft,.wipeRight:
            let width=bounds.width*progress
            let x=style == .wipeLeft ? bounds.maxX-width : bounds.minX
            let strip=CGRect(x:x,y:bounds.minY,width:width,height:bounds.height)
            return progress>0 ? to.cropped(to:strip).composited(over:from) : from
        case .slide:
            let outgoing=from.transformed(by:CGAffineTransform(translationX:-bounds.width*progress,y:0))
            let incoming=to.transformed(by:CGAffineTransform(translationX:bounds.width*(1-progress),y:0))
            return incoming.composited(over:outgoing)
        case .zoomTransition:
            let outgoing=scaled(from,by:1+0.42*min(1,2*progress),in:bounds)
            let incoming=scaled(to,by:1+0.42*min(1,2*(1-progress)),in:bounds)
            return dissolve(outgoing,incoming,progress:progress)
        case .motionBlur:
            let blend=dissolve(from,to,progress:progress)
            let radius=bounds.width*0.25*min(progress,1-progress)*2
            return blend.clampedToExtent().applyingFilter("CIMotionBlur",parameters:[
                kCIInputRadiusKey:radius,kCIInputAngleKey:0
            ]).transformed(by:CGAffineTransform(translationX:-radius,y:0)).cropped(to:bounds)
        case .pushIn:
            let size=smooth(progress)
            let outgoing=scaled(from,by:1+0.16*size,in:bounds)
            let incoming=scaled(to,by:max(0.001,size),in:bounds)
            return incoming.composited(over:outgoing)
        case .zoomCut:
            return to
        case .zoomIn:
            let inverse=max(0.001,smooth(clamp(1-2*progress)))
            let outgoing=scaled(from,by:1/inverse,in:bounds)
            return dissolve(outgoing,to,progress:smooth(clamp(2*progress-1)))
        }
    }

    private func dissolve(_ from:CIImage,_ to:CIImage,progress:Double) -> CIImage {
        from.applyingFilter("CIDissolveTransition",parameters:[kCIInputTargetImageKey:to,kCIInputTimeKey:progress])
    }

    private func scaled(_ image:CIImage,by scale:Double,in bounds:CGRect) -> CIImage {
        image.transformed(by:CGAffineTransform(a:scale,b:0,c:0,d:scale,
                                               tx:bounds.midX*(1-scale),ty:bounds.midY*(1-scale)))
            .cropped(to:bounds)
    }

    private func smooth(_ value:Double) -> Double {value*value*(3-2*value)}

    private func fade(_ image:CIImage,visible:Double,color:CIColor)->CIImage {
        guard visible < 1 else{return image}
        return CIImage(color:CIColor(red:color.red,green:color.green,blue:color.blue,alpha:1-visible)).composited(over:image)
    }

    private func clamp(_ value:Double)->Double {max(0,min(1,value))}
}
