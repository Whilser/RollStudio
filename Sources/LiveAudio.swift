import AVFoundation

extension Engine {
    // Probe the current file at render time, including for previously saved projects.
    static func extractLiveAudio(_ url: URL, offset: Int, frames: Int, in dir: URL) throws -> URL {
        let data = try run("ffprobe", ["-v","error","-select_streams","a","-show_entries",
            "stream=index,codec_name:stream_disposition=default","-of","json",url.path])
        let info = try JSONDecoder().decode(AudioStreams.self, from:data)
        let tracks = info.streams.sorted { lhs,rhs in
            if lhs.isSpatial != rhs.isSpatial { return !lhs.isSpatial }
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.index < rhs.index
        }
        let wav = dir.appendingPathComponent("live.wav")
        for track in tracks {
            try Task.checkCancellation()
            do {
                _ = try ff(["-xerror","-ss",sec(offset),"-i",url.path,"-map","0:\(track.index)",
                            "-t",sec(frames),"-ac","2","-ar","48000","-c:a","pcm_s16le",wav.path])
                if (try wav.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) > 100 { return wav }
            } catch { continue }
        }
        // AVFoundation can access system decoders that this FFmpeg build lacks.
        let asset = AVURLAsset(url:url)
        let range = CMTimeRange(start:CMTime(value:Int64(offset),timescale:30),
                                duration:CMTime(value:Int64(frames),timescale:30))
        let output = dir.appendingPathComponent("live.m4a")
        for track in asset.tracks(withMediaType:.audio) {
            try Task.checkCancellation()
            let overlap = CMTimeRangeGetIntersection(range,otherRange:track.timeRange)
            guard overlap.duration.seconds > 0 else { continue }
            let composition = AVMutableComposition()
            guard let channel = composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid) else { continue }
            do { try channel.insertTimeRange(overlap,of:track,at:CMTimeSubtract(overlap.start,range.start)) }
            catch { continue }
            guard let export = AVAssetExportSession(asset:composition,presetName:AVAssetExportPresetAppleM4A) else { continue }
            try? fm.removeItem(at:output)
            export.outputURL=output
            export.outputFileType = .m4a
            let done = DispatchSemaphore(value:0)
            export.exportAsynchronously { done.signal() }
            done.wait()
            if export.status == .completed { return output }
        }
        throw Failure("Не удалось прочитать живой звук в \(url.lastPathComponent). Чтобы продолжить с фоновой музыкой, установите «Живой звук» на ноль.")
    }
}

private struct AudioStreams: Decodable {
    struct Track: Decodable {
        let index: Int
        let codec_name: String?
        let disposition: [String:Int]?
        var isSpatial: Bool { codec_name == "apple_apac" }
        var isDefault: Bool { disposition?["default"] == 1 }
    }
    let streams: [Track]
}
