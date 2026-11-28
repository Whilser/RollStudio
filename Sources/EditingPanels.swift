import SwiftUI
import AVFoundation

private typealias PanelState<Value> = State<Value>

final class EditUndoTarget {}

enum EditorPanel: Identifiable {
    case insert(UUID,Bool), replace(UUID), sourceRange(UUID), range, regions(UUID), music

    var id: String {
        switch self {
        case let .insert(id,after): return "insert-\(id)-\(after)"
        case let .replace(id): return "replace-\(id)"
        case let .sourceRange(id): return "source-range-\(id)"
        case .range: return "range"
        case let .regions(id): return "regions-\(id)"
        case .music: return "music"
        }
    }
}

struct ClipPicker: View {
    let media: [Media]
    let title: String
    let choose: (Media)->Void
    @Environment(\.dismiss) private var dismiss
    @PanelState private var query = ""

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(title).font(.title2)
            TextField("Поиск по имени файла",text:$query)
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:144),spacing:12)],spacing:12) {
                    ForEach(media.filter { query.isEmpty || $0.name.localizedStandardContains(query) }) { clip in
                        Button {
                            choose(clip)
                            dismiss()
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                MediaThumbnail(url:clip.url,width:144,height:81)
                                Text(clip.name).lineLimit(1).truncationMode(.middle).frame(width:144,alignment:.leading)
                                Text(timecode(clip.frames)).monospacedDigit().foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(clip.name)
                    }
                }
            }.frame(height:360)
            HStack { Spacer(); Button("Отмена"){dismiss()}.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width:540)
    }
}

struct MontageRangePicker: View {
    let shots: [Shot]
    let apply: (ClosedRange<Int>)->Void
    @Environment(\.dismiss) private var dismiss
    @PanelState private var first: Int
    @PanelState private var last: Int

    init(shots:[Shot],selected:Int,apply:@escaping (ClosedRange<Int>)->Void) {
        self.shots=shots
        self.apply=apply
        _first=State(initialValue:selected+1)
        _last=State(initialValue:min(shots.count,selected+4))
    }

    var body: some View {
        let start=shots.prefix(first-1).reduce(0){$0+$1.frames}
        let end=shots.prefix(last).reduce(0){$0+$1.frames}
        let editable=shots[(first-1)...(last-1)].contains { !$0.locked && $0.kind != .title }
        VStack(alignment:.leading,spacing:12) {
            Text("Пересобрать участок").font(.title2)
            Stepper("С кадра \(first)",value:$first,in:1...last)
            Stepper("По кадр \(last)",value:$last,in:first...shots.count)
            Text("\(timecode(start)) — \(timecode(end))").monospacedDigit()
            Text("Титры, закреплённые кадры и склейки сохранятся.").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Отмена"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("Пересобрать"){apply((first-1)...(last-1))}.keyboardShortcut(.defaultAction).disabled(!editable)
            }
        }.padding(20).frame(width:390)
    }
}

struct SourceRegionPicker: View {
    let media: Media
    let apply: ([SourceRegion])->Void
    @Environment(\.dismiss) private var dismiss
    @PanelState private var regions: [SourceRegion]
    @PanelState private var first = 0.0
    @PanelState private var end: Double

    init(media:Media,apply:@escaping ([SourceRegion])->Void) {
        self.media=media
        self.apply=apply
        _regions=State(initialValue:media.regions ?? [])
        _end=State(initialValue:Double(min(90,media.frames)))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Отметить фрагменты").font(.title2)
            Text(media.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            HStack(spacing:12) {
                MediaThumbnail(url:media.url,offset:Int(first),width:168,height:95)
                MediaThumbnail(url:media.url,offset:Int(end)-1,width:168,height:95)
            }
            if media.frames > 1 {
                Slider(value:Binding(get:{first},set:{ first=min($0,end-1) }),
                       in:0...Double(media.frames-1),step:1) { Text("Начало") }
                Slider(value:Binding(get:{end},set:{ end=max($0,first+1) }),
                       in:1...Double(media.frames),step:1) { Text("Конец") }
            }
            Text("\(timecode(Int(first))) — \(timecode(Int(end)))").monospacedDigit()
            HStack {
                Button("Любимый фрагмент"){add(favorite:true)}
                Button("Пропустить фрагмент"){add(favorite:false)}
            }
            if !regions.isEmpty {
                ScrollView {
                    VStack(alignment:.leading,spacing:6) {
                        ForEach(regions.indices,id:\.self) { i in
                            let region=regions[i]
                            HStack {
                                Text(region.favorite ? "Любимый" : "Пропустить")
                                Spacer()
                                Text("\(timecode(region.start)) — \(timecode(region.end))").monospacedDigit()
                                Button(role:.destructive) {regions.remove(at:i)} label:{Image(systemName:"trash")}
                                    .accessibilityLabel("Удалить отметку")
                            }
                        }
                    }
                }.frame(maxHeight:140)
            }
            HStack {
                Spacer()
                Button("Отмена"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("Сохранить"){apply(regions);dismiss()}.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:420)
    }

    private func add(favorite:Bool) {
        let region=SourceRegion(start:Int(first),end:Int(end),favorite:favorite)
        if !regions.contains(region) {regions.append(region)}
    }
}

struct MusicRangePicker: View {
    let url: URL
    let apply: (Double,Int)->Void
    let density: String
    @Environment(\.dismiss) private var dismiss
    @PanelState private var start: Double
    @PanelState private var length: Double
    @PanelState private var duration = 0.0
    @PanelState private var peaks: [Double] = []
    @PanelState private var cuts: [Int] = []
    @PanelState private var failure: String?

    init(url:URL,initialStart:Double,length:Int,density:String,apply:@escaping (Double,Int)->Void) {
        self.url=url
        self.density=density
        self.apply=apply
        _start=State(initialValue:initialStart.rounded(.down))
        _length=State(initialValue:Double(length))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Диапазон музыки").font(.title2)
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            if let failure {Text(failure).foregroundStyle(.secondary)}
            else if duration == 0 {ProgressView("Читаем звуковую дорожку…")}
            else {
                waveform.frame(height:96).background(.quaternary,in:RoundedRectangle(cornerRadius:4))
                    .accessibilityLabel("Форма звуковой волны и точки склеек")
                if duration > 1 {
                    Slider(value:$start,in:0...max(1,duration-1),step:1) { Text("Начало") }
                        .onChange(of:start) { _,value in length=min(length,duration-value) }
                }
                if duration-start > 1 {
                    Slider(value:$length,in:1...min(300,duration-start),step:1) { Text("Длительность") }
                }
                Text("\(timecode(Int(start)*30)) — \(timecode(Int(start+length)*30)) · \(Int(length)) с")
                    .monospacedDigit()
            }
            HStack {
                Spacer()
                Button("Отмена"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("Применить"){apply(start,Int(length));dismiss()}
                    .disabled(duration == 0).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:620)
            .task {
                do {
                    let seconds=try await AVURLAsset(url:url).load(.duration).seconds
                    guard seconds.isFinite, seconds >= 1 else {throw Failure("Нужна звуковая дорожка длиной от одной секунды.")}
                    let count=max(1,Int(min(1_000_000,seconds.rounded(.down))))
                    let worker=Task.detached(priority:.utility) {try Rhythm.waveform(url,seconds:count)}
                    peaks=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                    start=min(start,Double(count-1))
                    length=min(length,Double(count)-start)
                    duration=Double(count)
                } catch is CancellationError {} catch {failure=error.localizedDescription}
            }
            .task(id:WaveSelection(start:start,length:Int(length),loaded:duration>0)) {
                cuts=[]
                guard duration>0 else{return}
                do {
                    try await Task.sleep(for:.milliseconds(250))
                    var draft=Project()
                    draft.density=density
                    draft.music=url
                    draft.musicStart=start
                    let snapshot=draft, frames=Int(length)*30
                    let worker=Task.detached(priority:.utility) {try Engine.musicCutPoints(snapshot,total:frames)}
                    let points=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                    if !Task.isCancelled {cuts=Array(points.dropFirst().dropLast())}
                } catch {}
            }
    }

    private var waveform: some View {
        Canvas { context,size in
            let left=size.width*start/duration
            let right=size.width*(start+length)/duration
            let selection=CGRect(x:left,y:0,width:right-left,height:size.height)
            context.fill(Path(selection),with:.color(.yellow.opacity(0.18)))
            var wave=Path()
            for (i,peak) in peaks.enumerated() {
                let x=size.width*(Double(i)+0.5)/Double(peaks.count)
                let amplitude=max(1,peak*size.height*0.48)
                wave.move(to:CGPoint(x:x,y:size.height/2-amplitude))
                wave.addLine(to:CGPoint(x:x,y:size.height/2+amplitude))
            }
            context.stroke(wave,with:.color(.secondary),lineWidth:1)
            for cut in cuts {
                let x=left+size.width*Double(cut)/30/duration
                context.fill(Path(CGRect(x:x,y:0,width:1,height:size.height)),with:.color(.yellow))
            }
        }
    }
}

private struct WaveSelection: Equatable {
    let start: Double
    let length: Int
    let loaded: Bool
}

/// Seconds stay editable while the project retains frame-accurate timing.
struct TransitionDurationField: View {
    static let width: CGFloat = 74
    @Binding var frames: Int
    let limit: Int
    let label: String
    @PanelState private var hovered = false
    @FocusState private var focused: Bool

    private var seconds: Binding<Double> {
        Binding(get:{Double(frames)/30},set:{value in
            guard value.isFinite else{return}
            frames=Int((min(Double(limit)/30,max(2.0/30,value))*30).rounded())
        })
    }

    var body: some View {
        HStack(spacing:2) {
            TextField(label,value:seconds,format:.number.precision(.fractionLength(2)))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focused)
                .accessibilityLabel(label)
            Text("с").foregroundStyle(.secondary)
            Stepper(label,value:$frames,in:2...limit)
                .labelsHidden()
                .controlSize(.mini)
                .opacity(hovered || focused ? 1 : 0)
                .accessibilityLabel(label)
        }
        .padding(.horizontal,5)
        .frame(width:Self.width,height:26)
        .background(.quaternary,in:RoundedRectangle(cornerRadius:5))
        .onHover {hovered=$0}
        .help("Длительность в секундах; стрелки изменяют её на один кадр")
    }
}
