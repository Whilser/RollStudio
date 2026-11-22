import SwiftUI
import AVKit
private typealias ViewState<Value> = State<Value>

@main struct RollStudioApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: Project()) { doc in Editor(project:doc.$document) }
        .defaultSize(width:1180,height:760)
    }
}

struct Editor: View {
    @Binding var project: Project
    @ViewState private var selected: UUID?
    @ViewState private var tab = "Материалы"
    @ViewState private var player: AVPlayer?
    @ViewState private var timeObserver: Any?
    @ViewState private var playingShot: UUID?
    @ViewState private var previewURL: URL?
    @ViewState private var running: Task<Void,Never>?
    @ViewState private var status = "Добавьте исходные видео"
    @ViewState private var error: String?
    @ViewState private var progress = 0.0
    @ViewState private var isTarget = false
    private let gold = Color(red:1,green:0.76,blue:0.26)
    private var index: Int? { project.shots.firstIndex { $0.id == selected } }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Image(systemName:"film.stack").foregroundStyle(gold)
                Text("RollStudio").font(.title2.bold())
                Spacer()
                Button { importPanel() } label:{ Label("Видео",systemImage:"plus.rectangle.on.rectangle") }
                Button { musicPanel() } label:{ Label("Музыка",systemImage:"music.note") }
                Divider().frame(height:20)
                Button(project.shots.isEmpty ? "Смонтировать":"Пересобрать монтаж") { generate() }
                    .buttonStyle(.borderedProminent).tint(gold).foregroundStyle(.black)
                Menu { Button("Фильм MP4…"){render(false)}; Button("Проект Final Cut Pro…"){exportXML()} } label:{ Label("Экспорт",systemImage:"square.and.arrow.up") }.fixedSize().disabled(project.shots.isEmpty)
            }.padding(14)
            Divider()
            HSplitView {
                VStack(alignment:.leading,spacing:14) {
                    Picker("",selection:$tab) { ForEach(["Материалы","Блоки"],id:\.self){Text($0)} }.pickerStyle(.segmented)
                    if tab == "Материалы" { library } else {
                        ForEach(Kind.allCases,id:\.self) { kind in
                            Button { insert(kind) } label:{ Label(kind.rawValue,systemImage:icon(kind)).frame(maxWidth:.infinity,alignment:.leading) }
                                .draggable(kind.rawValue)
                        }
                        Spacer()
                    }
                }.padding(12).frame(minWidth:200,idealWidth:235,maxWidth:290)
                VStack(spacing:0) {
                    ZStack {
                        Color.black
                        if let player { MovieMonitor(player:player) }
                        else { VStack(spacing:12) {
                            Image(systemName:"play.rectangle").font(.system(size:52,weight:.thin)).foregroundStyle(.secondary)
                            Text(project.shots.isEmpty ? "Окно просмотра":"Монтаж готов к просмотру").foregroundStyle(.secondary)
                        } }
                    }
                    HStack {
                        Button { render(true) } label:{ Label("Предпросмотр",systemImage:"play.fill") }.disabled(project.shots.isEmpty)
                        Spacer()
                        Text(timecode(project.frames)).font(.system(.title3,design:.monospaced))
                    }.padding(10)
                }.frame(minWidth:330,maxWidth:.infinity)
                ScrollView { VStack(alignment:.leading,spacing:14) {
                    Text("Параметры фильма").font(.headline)
                    Picker("Формат",selection:Binding(get:{project.vertical},set:{changeFormat($0)})) {
                        Text("16:9").tag(false);Text("9:16").tag(true)
                    }.pickerStyle(.segmented)
                    .accessibilityLabel("Формат фильма")
                    Picker("Сценарий",selection:$project.mode) {
                        ForEach(["Своя музыка","Wanderlust","Wanderlust · альт."],id:\.self){Text($0)}
                    }
                    if project.mode == "Своя музыка" {
                        HStack {
                            Text("Длина, с")
                            TextField("Секунды",value:Binding(get:{ project.seconds },set:{project.seconds=max(1,min(300,$0))}),format:.number).frame(width:48)
                            Stepper("Длина",value:$project.seconds,in:1...300).labelsHidden()
                        }
                        HStack { ForEach([1,2,3,5],id:\.self) { m in
                            Button("\(m) мин"){project.seconds=m*60}.controlSize(.small)
                        } }
                        Picker("Плотность",selection:$project.density) { ForEach(["Редкая","Средняя","Частая"],id:\.self){Text($0)} }
                    } else { TextField("Автор титров",text:$project.author); Text("Тема · 1 минута").foregroundStyle(.secondary) }
                    Toggle("По хронологии съёмки",isOn:$project.chronological)
                    Toggle("Учитывать лица",isOn:$project.faces)
                    Picker("Цвет",selection:$project.grade) { ForEach(["Оригинал","Чёрно-белый","Тёплый","Холодный"],id:\.self){Text($0)} }
                    Picker("Экспорт",selection:$project.width) { Text("1080p").tag(1920); Text("720p").tag(1280); Text("360p").tag(640) }
                    DisclosureGroup("Звук") {
                        VStack(alignment:.leading) {
                            Text("Музыка"); Slider(value:$project.musicVolume,in:0...1)
                            Text("Живой звук"); Slider(value:$project.liveVolume,in:0...1)
                            if project.mode == "Своя музыка" { Stepper("Начало музыки · \(Int(project.musicStart)) с",value:$project.musicStart,in:0...7200) }
                        }.padding(.top,6)
                    }
                    if let i = index { Divider(); inspector(i).id(project.shots[i].id) }
                }.padding(14) }.frame(minWidth:240,idealWidth:270,maxWidth:320)
            }
            Divider()
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("Монтажная шкала").font(.headline)
                    Text("30 кадр/с").foregroundStyle(.secondary)
                    Spacer()
                    Button("Обновить кадры"){refresh()}.disabled(project.shots.isEmpty)
                    Menu("Добавить блок") { ForEach(Kind.allCases,id:\.self) { k in Button(k.rawValue){insert(k)} } }
                        .fixedSize()
                }
                ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:2) {
                            if project.shots.isEmpty { Text("Перетащите блок или нажмите «Смонтировать»").foregroundStyle(.secondary).padding(12) }
                            ForEach(Array(project.shots.enumerated()),id:\.element.id) { i,s in
                                Button {
                                    selected = s.id
                                    let frames = project.shots.prefix(i).reduce(0){$0+$1.frames}
                                    player?.seek(to:CMTime(value:Int64(frames),timescale:30),toleranceBefore:.zero,toleranceAfter:.zero)
                                } label:{
                                    VStack(alignment:.leading,spacing:5) {
                                        if s.kind == .title {
                                            Text(s.title).font(.caption2.bold()).multilineTextAlignment(.center)
                                                .frame(maxWidth:.infinity).frame(height:48)
                                                .foregroundStyle(s.titleStyle == "Светлый" ? Color.black:.white)
                                                .background(s.titleStyle == "Светлый" ? Color.white:.black)
                                        } else if let m=project.videos.first(where:{$0.id==s.source}) {
                                            MediaThumbnail(url:m.url,offset:s.offset,width:max(58,min(346,Double(s.frames)*0.95-14)),height:48)
                                        }
                                        HStack { Image(systemName:icon(s.kind)); Text("\(i+1)"); if s.locked { Image(systemName:"lock.fill") } }
                                        Text(s.kind == .title ? s.title : project.videos.first(where:{$0.id==s.source})?.name ?? "Выберите клип").lineLimit(1)
                                        Text(timecode(s.frames)).monospacedDigit()
                                    }.font(.caption).padding(7).frame(width:max(72,min(360,Double(s.frames)*0.95)),alignment:.leading)
                                        .background((s.kind == .title ? Color.purple : s.kind == .live ? .teal : gold).opacity(0.22))
                                        .overlay(RoundedRectangle(cornerRadius:4).stroke(playingShot == s.id ? gold : selected == s.id ? .white : .clear,lineWidth:2))
                                }.buttonStyle(.plain).id(s.id)
                                .accessibilityValue(playingShot == s.id ? "Текущий план":"")
                                .contextMenu { if s.kind != .title { Button("Заменить фрагмент"){selected=s.id;refresh(only:s.id)}.disabled(s.locked) }; Button("Дублировать"){var copy=s;copy.id=UUID();project.shots.insert(copy,at:i+1);selected=copy.id}; Button("Удалить"){project.shots.remove(at:i);selected=nil} }
                            }
                        }
                        HStack { Image(systemName:"waveform"); Text(project.music?.lastPathComponent ?? "Без фоновой музыки"); Spacer() }
                            .font(.caption).padding(6).frame(minWidth:300).background(Color.teal.opacity(0.25))
                    }
                }
                .onChange(of:playingShot) { _,id in if let id { proxy.scrollTo(id,anchor:.center) } }
                }
            }.padding(12).dropDestination(for:String.self){ list,_ in
                guard running == nil,let raw=list.first,let kind=Kind(rawValue:raw) else{return false};insert(kind);return true
            }
        }.disabled(running != nil)
        .safeAreaInset(edge:.bottom,spacing:0) { HStack {
            Circle().fill(running == nil ? Color.green : gold).frame(width:7,height:7)
            Text(status).lineLimit(1)
            Spacer()
            if let running { ProgressView(value:progress).frame(width:100);Button("Отменить"){running.cancel()} }
        }.font(.caption).padding(.horizontal,14).padding(.vertical,6).background(.bar) }
        .frame(minWidth:860,minHeight:580)
        .preferredColorScheme(.dark)
        .alert("RollStudio",isPresented:Binding(get:{error != nil},set:{if !$0 { error=nil }})){Button("OK"){error=nil}} message:{Text(error ?? "")}
        .onChange(of:project) { _,_ in clearPreview() }
        .onDisappear { running?.cancel(); clearPreview() }
    }
    @ViewBuilder private var library: some View {
        HStack { Text("Исходники").font(.headline); Spacer(); Text("\(project.videos.count)").foregroundStyle(.secondary) }
        ScrollView {
            VStack(alignment:.leading,spacing:6) {
                ForEach(project.videos) { m in
                    HStack {
                        MediaThumbnail(url:m.url)
                        VStack(alignment:.leading) { Text(m.name).lineLimit(1);Text(timecode(m.frames)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        Spacer()
                    }.padding(6).background(.quaternary,in:RoundedRectangle(cornerRadius:5))
                    .contextMenu {
                        Button("Показать в Finder"){NSWorkspace.shared.activateFileViewerSelecting([m.url])}
                        Button("Заменить файл…"){importPanel(replacing:m.id)}
                        Button("Убрать из медиатеки"){project.videos.removeAll{$0.id==m.id};project.shots.removeAll{$0.source==m.id}}
                    }
                }
                Button { importPanel() } label: {
                    Label("Добавить видео",systemImage:"plus").frame(maxWidth:.infinity).padding(.vertical,12)
                }.buttonStyle(.plain).overlay(RoundedRectangle(cornerRadius:6).strokeBorder(isTarget ? gold:.gray,style:StrokeStyle(dash:[4,4])))
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
        .dropDestination(for:URL.self){urls,_ in guard running == nil else{return false};load(urls);return true} isTargeted:{isTarget=$0}
        if let m=project.music {
            Label(m.lastPathComponent,systemImage:"music.note").font(.caption).lineLimit(2)
                .contextMenu { Button("Убрать музыку"){project.music=nil; project.musicStart=0} }
        }
    }
    func icon(_ kind:Kind)->String { kind == .title ? "textformat" : kind == .live ? "speaker.wave.2.fill":"scissors" }
    @ViewBuilder func inspector(_ i:Int)->some View {
        let b = $project.shots[i]
        Text("Блок \(i+1)").font(.headline)
        Picker("Тип",selection:b.kind){ForEach(Kind.allCases,id:\.self){Text($0.rawValue)}}
        if project.shots[i].kind == .title { TextField("Текст",text:b.title,axis:.vertical).lineLimit(1...5)
            Picker("Оформление",selection:b.titleStyle) {
                Text("Тёмный").tag(nil as String?);Text("Светлый").tag(Optional("Светлый"));Text("Трейлер").tag(Optional("Трейлер"))
            }
        }
        else {
            Picker("Видео",selection:b.source) { Text("Выберите").tag(nil as UUID?);ForEach(project.eligible){Text($0.name).tag(Optional($0.id))} }
            if let m=project.videos.first(where:{$0.id==project.shots[i].source}) {
                if project.vertical { CropEditor(media:m,shot:b) }
                Stepper("Вход · \(timecode(project.shots[i].offset))",value:b.offset,in:0...max(0,m.frames-1),step:1)
            }
        }
        Stepper("Длина · \(timecode(project.shots[i].frames))",value:b.frames,in:1...9000,step:1)
        if project.shots[i].kind != .title {
            Button("Заменить фрагмент") { refresh(only:project.shots[i].id) }.disabled(project.shots[i].locked)
        }
        Picker("Вход",selection:transition(i,incoming:true)) { ForEach(["Срез","Затемнение","Вспышка"],id:\.self){Text($0)} }
        Picker("Выход",selection:transition(i,incoming:false)) { ForEach(["Срез","Затемнение","Вспышка"],id:\.self){Text($0)} }
        Toggle("Зафиксировать блок",isOn:b.locked)
        HStack {
            Button { project.shots.swapAt(i,i-1) } label:{Image(systemName:"arrow.left")}.disabled(i==0)
            Button { project.shots.swapAt(i,i+1) } label:{Image(systemName:"arrow.right")}.disabled(i+1==project.shots.count)
            Button { project.shots.remove(at:i);selected=nil } label:{Image(systemName:"trash")}
        }
    }
    func changeFormat(_ vertical:Bool) {
        var p=project
        p.portrait=vertical
        if p.shots.isEmpty || vertical {project=p;return}
        work("Подбор горизонтальных кадров") {
            try Engine.resolveDimensions(&p)
            if !p.eligible.isEmpty {
                let ids=Set(p.eligible.map(\.id))
                for i in p.shots.indices where p.shots[i].kind != .title && !ids.contains(p.shots[i].source ?? UUID()) {
                    let locked=p.shots[i].locked
                    p.shots[i].locked=false
                    p=try Engine.generate(p,keepTimeline:true,only:p.shots[i].id)
                    p.shots[i].locked=locked
                }
            } else if p.shots.contains(where:{$0.kind != .title}) { throw Failure("Для перехода на 16:9 добавьте горизонтальный исходник.") }
            return p
        } apply:{project=$0;status="Формат 16:9"}
    }
    func insert(_ kind:Kind) {
        let s=Shot(kind:kind,source:project.eligible.first?.id)
        project.shots.insert(s,at:index.map{$0+1} ?? project.shots.count);selected=s.id
    }
    func importPanel(replacing:UUID?=nil) {
        let panel=NSOpenPanel();panel.allowedContentTypes=[.movie,.video];panel.allowsMultipleSelection=replacing==nil
        if panel.runModal() == .OK { load(panel.urls,replacing:replacing) }
    }
    func load(_ urls:[URL],replacing:UUID?=nil) {
        guard !urls.isEmpty else{return}
        let before=project
        work("Импорт видео") {
            var videos=before.videos
            for url in urls {
                try Task.checkCancellation()
                if replacing == nil && videos.contains(where:{$0.url==url}) {continue}
                var m=try Engine.inspect(url)
                if let id=replacing,let i=videos.firstIndex(where:{$0.id==id}) {m.id=id;videos[i]=m}
                else {videos.append(m)}
            }
            return videos
        } apply:{ videos in
            project.videos=videos
            if let id=replacing,let m=videos.first(where:{$0.id==id}) {
                for i in project.shots.indices where project.shots[i].source==id {project.shots[i].offset=min(project.shots[i].offset,m.frames-1)}
            }
            status="В медиатеке · \(videos.count)"
        }
    }
    func musicPanel() {
        let panel=NSOpenPanel();panel.allowedContentTypes=[.audio]
        if panel.runModal() == .OK {project.music=panel.url;project.musicStart=0;project.mode="Своя музыка"}
    }
    func generate() {
        let p=project
        work("Подбор фрагментов") { try Engine.generate(p) } apply:{ result in project=result;selected=result.shots.first?.id;status="Монтаж готов · \(result.shots.count) блоков" }
    }
    func transition(_ i:Int,incoming:Bool)->Binding<String> {
        let suffix = incoming ? "-in" : "-out"
        return Binding(get:{
            guard project.shots.indices.contains(i), let e = project.shots[i].effects.first(where:{$0.name.contains(suffix)}) else{return "Срез"}
            return e.name.contains("flash") ? "Вспышка":"Затемнение"
        },set:{value in
            guard project.shots.indices.contains(i) else{return}
            let frames = project.shots[i].frames, length = min(12,max(1,frames/2))
            project.shots[i].effects.removeAll{$0.name.contains(suffix)}
            if value != "Срез" {
                project.shots[i].effects.append(Effect(name:(value == "Вспышка" ? "flash":"fade")+suffix,start:incoming ? 0:frames-length,frames:length))
            }
        })
    }
    func refresh(only:UUID?=nil) {
        let p=project
        work("Подбор фрагментов"){try Engine.generate(p,keepTimeline:true,only:only)} apply:{project=$0;status="Подбор завершён"}
    }
    func exportXML() {
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=true
        panel.prompt="Экспортировать сюда"
        guard panel.runModal() == .OK,let parent=panel.url else{return}
        let p=project
        work("Экспорт для Final Cut Pro") {
            let name="RollStudio-"+String(UUID().uuidString.prefix(8))
            let dest=parent.appendingPathComponent(name)
            try Engine.render(p,to:dest,preview:false,xml:true){a,b in DispatchQueue.main.async {progress=Double(a)/Double(b)}}
            return dest.appendingPathComponent("Film.fcpxml")
        } apply:{url in status="Монтаж экспортирован";NSWorkspace.shared.activateFileViewerSelecting([url])}
    }
    func clearPreview() {
        if let timeObserver { player?.removeTimeObserver(timeObserver); self.timeObserver=nil }
        playingShot=nil
        player?.pause();player=nil
        if let previewURL {try? FileManager.default.removeItem(at:previewURL);self.previewURL=nil}
    }
    func render(_ preview:Bool) {
        let p=project
        let dest:URL
        if preview { dest=FileManager.default.temporaryDirectory.appendingPathComponent("roll-preview-\(UUID().uuidString).mp4") }
        else {
            let panel=NSSavePanel();panel.allowedContentTypes=[.mpeg4Movie];panel.nameFieldStringValue="Мой фильм.mp4"
            guard panel.runModal() == .OK,let url=panel.url else{return}
            let path=url.resolvingSymlinksInPath().standardizedFileURL
            guard !(p.videos.map(\.url)+[p.music].compactMap{$0}).contains(where:{$0.resolvingSymlinksInPath().standardizedFileURL==path}) else{error="Выберите имя, отличное от исходного файла";return}
            dest=url
        }
        work(preview ? "Подготовка просмотра":"Экспорт фильма") {
            try Engine.render(p,to:dest,preview:preview){a,b in DispatchQueue.main.async {progress=Double(a)/Double(b)}}
            return dest
        } apply:{ url in
            if preview {clearPreview();previewURL=url;let movie=AVPlayer(url:url);player=movie
                var end=0
                let boundaries=p.shots.map { shot in end += shot.frames;return (end,shot.id) }
                timeObserver=movie.addPeriodicTimeObserver(forInterval:CMTime(value:1,timescale:30),queue:.main) { [weak movie] time in
                    guard movie != nil, player === movie,time.isNumeric else{return}
                    let frame=CMTimeConvertScale(time,timescale:30,method:.roundTowardNegativeInfinity).value
                    let id=boundaries.first(where: { Int64($0.0)>frame })?.1 ?? boundaries.last?.1
                    if playingShot != id {playingShot=id;selected=id}
                }
                movie.play();status="Предпросмотр"}
            else {status="Сохранено · \(url.lastPathComponent)";NSWorkspace.shared.activateFileViewerSelecting([url])}
        }
    }
    func work<T>(_ label:String,_ action:@escaping ()throws->T,apply:@escaping (T)->Void) {
        guard running == nil else{return}
        status=label;progress=0
        running=Task { @MainActor in
            let worker=Task.detached(priority:.userInitiated){try action()}
            defer {running=nil}
            do {
                let value=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                try Task.checkCancellation();apply(value)
            } catch is CancellationError {status="Отменено"}
            catch {self.error=error.localizedDescription;status="Операция не выполнена"}
        }
    }
}

private struct MediaThumbnail: View {
    let url: URL
    var offset = 0
    var width: CGFloat = 48
    var height: CGFloat = 34
    @ViewState private var frame: NSImage?
    var body: some View {
        Group {
            if let frame { Image(nsImage:frame).resizable().scaledToFill() }
            else { Image(systemName:"film").foregroundStyle(.secondary) }
        }
        .frame(width:width,height:height).background(.black).clipShape(RoundedRectangle(cornerRadius:3))
        .task(id:"\(url.absoluteString)#\(offset)") {
            frame=nil
            let gen=AVAssetImageGenerator(asset:AVURLAsset(url:url))
            gen.maximumSize=CGSize(width:480,height:180)
            gen.requestedTimeToleranceBefore = .zero;gen.requestedTimeToleranceAfter = CMTime(value:1,timescale:30);gen.appliesPreferredTrackTransform=true
            if let pic=try? await gen.image(at:CMTime(value:Int64(offset),timescale:30)),!Task.isCancelled {frame=NSImage(cgImage:pic.image,size:.zero)}
        }
    }
}

private struct MovieMonitor: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}
