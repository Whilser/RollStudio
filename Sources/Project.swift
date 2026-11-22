import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let rollProject = UTType(exportedAs: "local.rollstudio.project", conformingTo: .json)
}
struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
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
    var locked = false
    var scale = "Любой"
    var group: Int?
    var effects: [Effect] = []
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
    var liveVolume = 1.0
    var originalAudioForAll: Bool?
    var didAutoMontage: Bool?

    func usesOriginalAudio(_ shot:Shot) -> Bool {
        shot.kind != .title && (shot.originalAudio ?? (originalAudioForAll == true || shot.kind == .live))
    }

    func originalGain(_ shot:Shot) -> Double {
        usesOriginalAudio(shot) ? liveVolume*(shot.originalVolume ?? 1) : 0
    }
    var seconds = 20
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
    var frames: Int { shots.reduce(0) { $0 + $1.frames } }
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
