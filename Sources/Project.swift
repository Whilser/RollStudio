import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let rollProject = UTType(exportedAs: "local.rollstudio.project", conformingTo: .json)
}
struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
struct SourceRegion: Codable, Equatable {
    var start: Int
    var end: Int
    var favorite: Bool
}

struct Media: Identifiable, Codable, Equatable {
    var id = UUID()
    var url: URL
    var frames: Int
    var audio: Bool
    var date: Date
    var displayWidth: Int?
    var displayHeight: Int?
    var landscape: Bool { (displayWidth ?? 0) > (displayHeight ?? 0) }
    var samples: [Double] = []
    var regions: [SourceRegion]?
    var name: String { url.lastPathComponent }
}
enum Kind: String, Codable, CaseIterable {
    case montage = "Монтаж", live = "Живой звук", title = "Титры"
}
struct Effect: Codable, Equatable {
    var name: String
    var start: Int
    var frames: Int
}
enum CutStyle: String, Codable, CaseIterable {
    case dissolve, dipBlack, dipWhite, wipeLeft, wipeRight, slide
    case zoomTransition, motionBlur, pushIn, zoomIn, zoomCut

    var label: String {
        switch self {
        case .dissolve: return "Наплыв"
        case .dipBlack: return "Через чёрный"
        case .dipWhite: return "Через белый"
        case .wipeLeft: return "Шторка влево"
        case .wipeRight: return "Шторка вправо"
        case .slide: return "Сдвиг влево"
        case .zoomTransition: return "Приближение с наплывом"
        case .motionBlur: return "Размытие в движении"
        case .pushIn: return "Раскрытие из центра"
        case .zoomIn: return "Резкое приближение"
        case .zoomCut: return "Приближение на склейке"
        }
    }

    var ffmpeg: String {
        switch self {
        case .dissolve: return "fade"
        case .dipBlack,.dipWhite,.zoomTransition,.pushIn: return "custom"
        case .wipeLeft: return "wipeleft"
        case .wipeRight: return "wiperight"
        case .slide: return "slideleft"
        case .motionBlur: return "hblur"
        case .zoomIn: return "zoomin"
        case .zoomCut: return "fade"
        }
    }
}

struct CutTransition: Codable, Equatable {
    var style: CutStyle
    var frames: Int
    static let cut = CutTransition(style:.dissolve,frames:0)

    init(style:CutStyle,frames:Int=15) {
        self.style=style
        self.frames=frames
    }

    private enum CodingKeys: String, CodingKey {case style,frames,zoomTimingVersion}

    init(from decoder:Decoder) throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        style=try values.decode(CutStyle.self,forKey:.style)
        frames=try values.decode(Int.self,forKey:.frames)
        // Old projects did not record whether 12 frames was the default.
        if style == .zoomCut,frames == 12,!values.contains(.zoomTimingVersion) {
            frames=CutZoom.defaultFrames
        }
    }

    func encode(to encoder:Encoder) throws {
        var values=encoder.container(keyedBy:CodingKeys.self)
        try values.encode(style,forKey:.style)
        try values.encode(frames,forKey:.frames)
        if style == .zoomCut {try values.encode(1,forKey:.zoomTimingVersion)}
    }
}

struct CutZoom {
    static let amount=0.28
    static let curve=2.6
    static let defaultFrames=18
    var leading: Int = 0
    var trailing: Int = 0
}

struct Shot: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: Kind = .montage
    var source: UUID?
    var offset = 0
    var frames = 90
    var title = "Мой фильм"
    var titleStyle: String?
    var cropX: Double?
    var cropY: Double?
    var originalAudio: Bool?
    var originalVolume: Double?
    var playbackRate: Double?
    var holdFrames: Int?
    var sourceEnd: Int?
    var locked = false
    var scale = "Любой"
    var group: Int?
    var effects: [Effect] = []
    var incomingTransition: CutTransition?
}
struct Project: FileDocument, Codable, Equatable {
    static var readableContentTypes: [UTType] { [.rollProject] }
    var videos: [Media] = []
    var music: URL?
    var importedAudio: [URL]?

    var audioSources: [URL] {
        let urls=importedAudio ?? []
        if let music, !urls.contains(music) {return urls+[music]}
        return urls
    }

    mutating func addAudio(_ urls:[URL]) {
        guard !urls.isEmpty else{return}
        var sources=audioSources
        for url in urls where !sources.contains(url) {sources.append(url)}
        importedAudio=sources
        if music == nil {music=urls.first;musicStart=0}
    }

    mutating func removeAudio(_ url:URL) {
        importedAudio=audioSources.filter {$0 != url}
        if music == url {music=nil;musicStart=0}
    }
    var musicStart = 0.0
    var musicVolume = 0.75
    var duckMusicUnderSpeech: Bool?
    var liveVolume = 1.0
    var originalAudioForAll: Bool?
    var didAutoMontage: Bool?

    func usesOriginalAudio(_ shot:Shot) -> Bool {
        shot.kind != .title && (shot.originalAudio ?? (originalAudioForAll == true || shot.kind == .live))
    }

    func originalGain(_ shot:Shot) -> Double {
        usesOriginalAudio(shot) ? liveVolume*(shot.originalVolume ?? 1) : 0
    }
    var seconds = 120
    var density = "Средняя"
    var chronological = true
    var faces = false
    var author = ""
    var grade = "Оригинал"
    var portrait: Bool?
    var vertical: Bool { portrait == true }
    var eligible: [Media] { videos.filter { vertical || $0.landscape } }
    func dimensions(longEdge: Int) -> (Int,Int) {
        let shortEdge = longEdge * 9 / 16
        return vertical ? (shortEdge,longEdge) : (longEdge,shortEdge)
    }
    var width = 1920
    var shots: [Shot] = []
    var endingTransition: CutTransition?
    var frames: Int { shots.reduce(0) { $0 + $1.frames } }
    func musicFrames(duration:Double,limit:Int) -> Int {
        guard duration.isFinite,musicStart.isFinite,limit>0 else{return 0}
        let available=max(0,(duration-musicStart)*30)
        return Int(min(Double(limit),max(0,ceil(available-0.000001))))
    }

    func musicTailFrames(duration:Double) -> Int {
        guard !shots.isEmpty,music != nil,musicVolume>0 else{return 0}
        let gap=musicFrames(duration:duration,limit:seconds*30)-frames
        return (1...90).contains(gap) ? gap : 0
    }

    func transitionLimit(at boundary:Int,style:CutStyle?=nil) -> Int {
        guard !shots.isEmpty,(0...shots.count).contains(boundary) else{return 0}
        if shots.count==1 {return min(60,shots[0].frames,max(2,shots[0].frames/2))}
        if boundary==0 {return min(60,shots[0].frames)}
        if boundary==shots.count {return min(60,shots[boundary-1].frames)}
        if style == .zoomCut {return min(60,shots[boundary-1].frames)}
        return min(60,shots[boundary-1].frames,shots[boundary].frames)
    }

    func configuredTransition(at boundary:Int) -> CutTransition? {
        if boundary==shots.count {return endingTransition}
        return shots.indices.contains(boundary) ? shots[boundary].incomingTransition : nil
    }

    func transition(at boundary:Int) -> CutTransition? {
        guard let effect=configuredTransition(at:boundary),effect.frames>0 else{return nil}
        let limit=transitionLimit(at:boundary,style:effect.style)
        guard limit>=2 else{return nil}
        return CutTransition(style:effect.style,frames:min(limit,max(2,effect.frames)))
    }

    func cutZoom(at index:Int) -> CutZoom {
        let opening=index==0 ? transition(at:0) : nil
        let outgoing=transition(at:index+1)
        return CutZoom(leading:opening?.style == .zoomCut ? opening?.frames ?? 0 : 0,
                       trailing:outgoing?.style == .zoomCut ? outgoing?.frames ?? 0 : 0)
    }

    func appliedTransitionStyles(at index:Int) -> [CutStyle] {
        guard shots.indices.contains(index) else{return []}
        var styles:[CutStyle]=[]
        if let incoming=transition(at:index),index==0 || incoming.style != .zoomCut {
            styles.append(incoming.style)
        }
        if let outgoing=transition(at:index+1),index+1==shots.count || outgoing.style == .zoomCut,
           !styles.contains(outgoing.style) {
            styles.append(outgoing.style)
        }
        return styles
    }

    func displayedTransition(for index:Int,incoming:Bool) -> CutTransition? {
        guard shots.indices.contains(index) else{return nil}
        let boundary=incoming ? index : index+1
        if configuredTransition(at:boundary) != nil {return transition(at:boundary)}
        let suffix=incoming ? "-in" : "-out"
        if let effect=shots[index].effects.first(where:{Self.isEdgeEffect($0,suffix:suffix)}) {
            return CutTransition(style:effect.name.contains("flash") ? .dipWhite:.dipBlack,frames:effect.frames)
        }
        if boundary==0 || boundary==shots.count {
            return CutTransition(style:.dissolve,frames:min(boundary==0 ? 24 : 60,max(1,(frames-1)/2)))
        }
        return nil
    }

    mutating func setTransition(_ transition:CutTransition?,at boundary:Int) {
        guard !shots.isEmpty,(0...shots.count).contains(boundary) else{return}
        if boundary>0 {shots[boundary-1].effects.removeAll {Self.isEdgeEffect($0,suffix:"-out")}}
        if boundary<shots.count {shots[boundary].effects.removeAll {Self.isEdgeEffect($0,suffix:"-in")}}
        if boundary==0 {shots[0].incomingTransition=transition ?? .cut}
        else if boundary==shots.count {endingTransition=transition ?? .cut}
        else {shots[boundary].incomingTransition=transition}
    }

    private static func isEdgeEffect(_ effect:Effect,suffix:String) -> Bool {
        effect.name.contains(suffix) && (effect.name.contains("fade") || effect.name.contains("flash"))
    }
    init() {}
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw Failure("Пустой проект") }
        self = try JSONDecoder().decode(Self.self, from: data)
        guard shots.allSatisfy({ (1...108000).contains($0.frames) && $0.offset >= 0 }),
              [640,1280,1920].contains(width), (1...300).contains(seconds),
              videos.allSatisfy({ $0.frames > 0 && $0.url.isFileURL }),
              music?.isFileURL != false, musicStart >= 0 else { throw Failure("Некорректные параметры проекта") }
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try JSONEncoder().encode(self))
    }
}
func timecode(_ frames: Int) -> String {
    String(format: "%02d:%02d.%02d", frames / 1800, frames / 30 % 60, frames % 30)
}
