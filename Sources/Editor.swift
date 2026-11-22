import SwiftUI
import AVKit
import UniformTypeIdentifiers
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
    @ViewState private var filmSettingsExpanded = true
    @ViewState private var soundExpanded = true
    @ViewState private var player: AVPlayer?
    @ViewState private var timeObserver: Any?
    @ViewState private var playingShot: UUID?
    @ViewState private var musicCuts: [Int] = []
    @ViewState private var previewURL: URL?
    @ViewState private var running: Task<Void,Never>?
    @ViewState private var status = "Добавьте исходные видео"
    @ViewState private var error: String?
    @ViewState private var progress = 0.0
    @ViewState private var isTarget = false
    private let gold = Color(red:1,green:0.76,blue:0.26)
    private var cutSettings: MusicCutSettings {
        MusicCutSettings(url:project.music,start:project.musicStart,
                         density:project.density,frames:project.music == nil ? 0 : max(project.seconds*30,project.frames))
    }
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
                Button { render(false) } label: {
                    Label("Экспорт MP4",systemImage:"square.and.arrow.up")
                }.disabled(project.shots.isEmpty)
            }.padding(14)
            Divider()
            HSplitView {
                VStack(alignment:.leading,spacing:14) {
                    library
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
                        Button { filmSettingsExpanded=false;render(true) } label:{ Label("Предпросмотр",systemImage:"play.fill") }.disabled(project.shots.isEmpty)
                        Spacer()
                        Text(timecode(project.frames)).font(.system(.title3,design:.monospaced))
                    }.padding(10)
                }.frame(minWidth:330,maxWidth:.infinity)
                ScrollViewReader { inspectorScroll in
                ScrollView { VStack(alignment:.leading,spacing:14) {
                    DisclosureGroup("Параметры фильма",isExpanded:$filmSettingsExpanded) {
                        VStack(alignment:.leading,spacing:14) {
                            Picker("Формат",selection:Binding(get:{project.vertical},set:{changeFormat($0)})) {
                                Text("16:9").tag(false);Text("9:16").tag(true)
                            }.pickerStyle(.segmented)
                            .accessibilityLabel("Формат фильма")
                            HStack {
                                Text("Длина, с")
                                TextField("Секунды",value:Binding(get:{ project.seconds },set:{project.seconds=max(1,min(300,$0))}),format:.number).frame(width:48)
                                Stepper("Длина",value:$project.seconds,in:1...300).labelsHidden()
                            }
                            HStack { ForEach([1,2,3,5],id:\.self) { m in
                                Button("\(m) мин"){project.seconds=m*60}.controlSize(.small)
                            } }
                            HStack {
                                Picker("Плотность",selection:$project.density) { ForEach(["Редкая","Средняя","Частая"],id:\.self){Text($0)} }
                                SettingHelp(message:"Ориентир длины плана: редкая — 4 с, средняя — 2,5 с, частая — 1,2 с. Границы подстраиваются под акценты музыки. Применяется при пересборке.")
                            }
                            HStack {
                                Toggle("По хронологии съёмки",isOn:$project.chronological)
                                SettingHelp(message:"Подбирает клипы от ранних к поздним по дате в метаданных или по дате создания файла. Применяется при пересборке.")
                            }
                            HStack {
                                Toggle("Учитывать лица",isOn:$project.faces)
                                SettingHelp(message:"Проверяет пять кадров каждого клипа и использует размер лиц при подборе крупных, средних и общих планов. Применяется при пересборке.")
                            }
                            HStack {
                                Picker("Цвет",selection:$project.grade) { ForEach(["Оригинал","Чёрно-белый","Тёплый","Холодный"],id:\.self){Text($0)} }
                                SettingHelp(message:"Цветовой фильтр для предпросмотра и экспорта. «Оригинал» оставляет исходный цвет.")
                            }
                            HStack {
                                Picker("Экспорт",selection:$project.width) { Text("1080p").tag(1920); Text("720p").tag(1280); Text("360p").tag(640) }
                                SettingHelp(message:"Разрешение файла MP4. При 1080p горизонтальный фильм — 1920×1080, вертикальный — 1080×1920. Предпросмотр имеет отдельное разрешение.")
                            }
                            DisclosureGroup("Звук",isExpanded:$soundExpanded) {
                                soundControls.padding(.top,6)
                            }
                        }.padding(.top,8)
                    }
                    if let i = index { Divider(); inspector(i).id(project.shots[i].id) }
                }.padding(14) }
                .onChange(of:filmSettingsExpanded) { _,expanded in
                    if !expanded, let selected {inspectorScroll.scrollTo(selected,anchor:.top)}
                }
                }.frame(minWidth:240,idealWidth:270,maxWidth:320)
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
                                .draggable("shot:"+s.id.uuidString)
                                .dropDestination(for:String.self) { items,location in
                                    guard let value=items.first,value.hasPrefix("shot:"),
                                          let id=UUID(uuidString:String(value.dropFirst(5))) else{return false}
                                    let width=max(72,min(360,Double(s.frames)*0.95))
                                    return moveShot(id,relativeTo:s.id,after:location.x>=width/2)
                                }
                                .accessibilityValue(playingShot == s.id ? "Текущий план":"")
                                .contextMenu { if s.kind != .title { Button("Заменить фрагмент"){selected=s.id;refresh(only:s.id)}.disabled(s.locked) }; Menu("Вставить перед") { ForEach(project.eligible) { m in Button(m.name){insertMedia(m,at:i)} } }; Menu("Вставить после") { ForEach(project.eligible) { m in Button(m.name){insertMedia(m,at:i+1)} } }; Button("Дублировать"){var copy=s;copy.id=UUID();project.shots.insert(copy,at:i+1);selected=copy.id}; Button("Удалить"){project.shots.remove(at:i);selected=nil} }
                            }
                        }
                        musicTrack

                    }
                }
                .onChange(of:playingShot) { _,id in if let id { proxy.scrollTo(id,anchor:.center) } }
                }
            }.padding(12).dropDestination(for:String.self){ list,_ in
                guard running == nil,let raw=list.first else{return false}
                if let media=project.eligible.first(where:{"media:"+$0.id.uuidString==raw}) {
                    insertMedia(media,at:index.map{$0+1} ?? project.shots.count);return true
                }
                return false
            }
        }.disabled(running != nil)
        .safeAreaInset(edge:.bottom,spacing:0) { HStack {
            Circle().fill(running == nil ? Color.green : gold).frame(width:7,height:7)
            Text(status).lineLimit(1)
            Spacer()
            if let running { ProgressView(value:progress).frame(width:100);Button("Отменить"){running.cancel()} }
        }.font(.caption).padding(.horizontal,14).padding(.vertical,6).background(.bar) }
        .frame(minWidth:860,minHeight:580)
        .background(WindowFramePersistence().frame(width:0,height:0))
        .preferredColorScheme(.dark)
        .alert("RollStudio",isPresented:Binding(get:{error != nil},set:{if !$0 { error=nil }})){Button("OK"){error=nil}} message:{Text(error ?? "")}
        .onChange(of:project) { _,_ in clearPreview() }
        .task(id:cutSettings) { await loadMusicCuts() }
        .onDisappear { running?.cancel(); clearPreview() }
    }
    private var soundControls: some View {
        VStack(alignment:.leading,spacing:8) {
            VolumeSlider(label:"Музыка",volume:$project.musicVolume)
            Picker("Оригинальный звук",selection:Binding(
                get:{project.originalAudioForAll == true},
                set:{project.originalAudioForAll=$0}
            )) {
                Text("На выбранных").tag(false)
                Text("На всех").tag(true)
            }
            VolumeSlider(label:"Общая громкость оригинала",volume:$project.liveVolume)
            Stepper("Начало музыки · \(Int(project.musicStart)) с",value:$project.musicStart,in:0...7200)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var library: some View {
        let used=Set(project.shots.filter {$0.kind != .title}.compactMap(\.source))
        let eligible=Set(project.eligible.map(\.id))
        let audio=project.audioSources
        HStack { Text("Исходники").font(.headline); Spacer(); Text("\(project.videos.count+audio.count)").foregroundStyle(.secondary) }
        Button { importPanel(includeAudio:true) } label: {
            Label("Добавить видео или аудио",systemImage:"plus").frame(maxWidth:.infinity).padding(.vertical,12)
        }.buttonStyle(.plain).overlay(RoundedRectangle(cornerRadius:6).strokeBorder(isTarget ? gold:.gray,style:StrokeStyle(dash:[4,4])))
        ScrollView {
            VStack(alignment:.leading,spacing:6) {
                ForEach(project.videos) { m in
                    HStack {
                        MediaThumbnail(url:m.url)
                        VStack(alignment:.leading) { Text(m.name).lineLimit(1);Text(timecode(m.frames)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        Spacer()
                        let suitable=eligible.contains(m.id)
                        let inTimeline=used.contains(m.id)
                        let label = !suitable ? "Не подходит для формата фильма" :
                            inTimeline ? "Используется в монтаже" : "Подходит, свободен"
                        if project.didAutoMontage == true {
                            Circle()
                                .fill(!suitable ? Color.red : inTimeline ? Color.green : Color.yellow)
                                .frame(width:8,height:8)
                                .help(label)
                                .accessibilityLabel(label)
                        }
                    }.padding(6).background(.quaternary,in:RoundedRectangle(cornerRadius:5))
                    .draggable("media:"+m.id.uuidString)
                    .contextMenu {
                        Button("Показать в Finder"){NSWorkspace.shared.activateFileViewerSelecting([m.url])}
                        Button("Заменить файл…"){importPanel(replacing:m.id)}
                        Button("Убрать из медиатеки"){project.videos.removeAll{$0.id==m.id};project.shots.removeAll{$0.source==m.id}}
                    }
                }
                ForEach(audio,id:\.self) { url in
                    Button { selectMusic(url) } label: {
                        HStack {
                            Image(systemName:"music.note")
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            if project.music==url { Image(systemName:"checkmark").foregroundStyle(gold) }
                        }.padding(6).frame(maxWidth:.infinity,alignment:.leading)
                    }.buttonStyle(.plain)
                    .background(.quaternary,in:RoundedRectangle(cornerRadius:5))
                    .help("Использовать на музыкальной дорожке")
                    .contextMenu {
                        Button("Использовать как музыку"){selectMusic(url)}
                        if project.music==url {
                            Button("Убрать с музыкальной дорожки"){project.music=nil;project.musicStart=0}
                        }
                        Button("Убрать из исходников"){project.removeAudio(url)}
                    }
                }

            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
        .dropDestination(for:URL.self){urls,_ in guard running == nil else{return false};importSources(urls);return true} isTargeted:{isTarget=$0}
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
            Picker("Видео",selection:Binding(get:{project.shots[i].source},set:{ id in
                project.shots[i].source=id
                project.shots[i].offset=0
                project.shots[i].cropX=nil
                project.shots[i].cropY=nil
                resizeShot(i,to:project.shots[i].frames)
            })) { Text("Выберите").tag(nil as UUID?);ForEach(project.eligible){Text($0.name).tag(Optional($0.id))} }
            if let m=project.videos.first(where:{$0.id==project.shots[i].source}) {
                if project.vertical { CropEditor(media:m,shot:b) }
                Stepper("Вход · \(timecode(project.shots[i].offset))",value:Binding(get:{project.shots[i].offset},set:{ offset in
                    project.shots[i].offset=offset
                    resizeShot(i,to:project.shots[i].frames)
                }),in:0...max(0,m.frames-1),step:1)
            }
        }
        if project.shots[i].kind != .title {
            Picker("Оригинальный звук",selection:b.originalAudio) {
                Text("По настройке фильма").tag(nil as Bool?)
                Text("Включить").tag(Optional(true))
                Text("Выключить").tag(Optional(false))
            }
            VolumeSlider(label:"Громкость плана",volume:Binding(
                get:{project.shots[i].originalVolume ?? 1},set:{project.shots[i].originalVolume=$0}))
        }
        let duration=Binding(get:{project.shots[i].frames},set:{resizeShot(i,to:$0)})
        HStack {
            Text("Длина, кадры")
            TextField("Кадры",value:duration,format:.number).frame(width:66)
            Stepper("Длительность",onIncrement:{duration.wrappedValue += 1},
                    onDecrement:{duration.wrappedValue -= 1}).labelsHidden()
        }
        Text("Длина \(timecode(project.shots[i].frames)) · максимум \(timecode(maxDuration(i)))")
            .font(.caption).foregroundStyle(.secondary)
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
    private func moveShot(_ id:UUID,relativeTo target:UUID,after:Bool) -> Bool {
        guard running == nil,id != target,
              let from=project.shots.firstIndex(where:{$0.id==id}),
              let to=project.shots.firstIndex(where:{$0.id==target}) else{return false}
        let insertion=to+(after ? 1:0)
        let destination=insertion-(from<insertion ? 1:0)
        guard destination != from else{return true}
        let shot=project.shots.remove(at:from)
        project.shots.insert(shot,at:destination)
        selected=id
        return true
    }

    private func maxDuration(_ i:Int)->Int {
        let shot=project.shots[i]
        guard shot.kind != .title, let media=project.videos.first(where:{$0.id==shot.source}) else{return 108000}
        let available=max(1,media.frames-shot.offset)
        let rate=Engine.speed(shot)
        if rate <= 0 {return min(108000,available)}
        let motionFrames=Int(min(108000,(Double(available)/rate).rounded(.down)))
        return max(1,min(available,motionFrames+max(0,shot.holdFrames ?? 0)))
    }
    private func resizeShot(_ i:Int,to requested:Int) {
        let length=max(1,min(maxDuration(i),requested))
        var shot=project.shots[i]
        let change=length-shot.frames
        guard change != 0 else{return}
        shot.frames=length
        if let hold=shot.holdFrames {shot.holdFrames=min(hold,length-1)}
        shot.effects=shot.effects.compactMap { effect in
            var effect=effect
            if effect.name.contains("-out"),effect.start >= 0 {
                effect.start=max(0,effect.start+change)
            }
            effect.frames=min(effect.frames,length-effect.start)
            return effect.frames>0 ? effect:nil
        }
        project.shots[i]=shot
    }

    private func loadMusicCuts() async {
        let settings=cutSettings
        let snapshot=project
        musicCuts=[]
        guard settings.url != nil else{return}
        let worker=Task.detached(priority:.utility) {
            return try Engine.musicCutPoints(snapshot,total:settings.frames)
        }
        if let cuts=try? await worker.value, !Task.isCancelled {musicCuts=cuts}
    }

    private func insertMedia(_ media:Media,at index:Int,frames:Int=90) {
        let shot=Shot(source:media.id,frames:min(frames,media.frames))
        project.shots.insert(shot,at:index)
        selected=shot.id
    }

    private func insertMedia(_ media:Media,atFrame frame:Int,frames:Int) {
        var cursor=0
        for (index,shot) in project.shots.enumerated() {
            if frame == cursor {insertMedia(media,at:index,frames:frames);return}
            if frame < cursor+shot.frames {
                let left=frame-cursor
                var right=shot
                right.id=UUID()
                right.frames=shot.frames-left
                if let source=project.videos.first(where:{$0.id==shot.source}) {
                    let moving=max(0,min(left,shot.frames-(shot.holdFrames ?? 0)))
                    right.offset=min(source.frames-1,shot.offset+Int(Double(moving)*Engine.speed(shot)))
                }
                if let hold=shot.holdFrames {right.holdFrames=min(hold,max(0,right.frames-1))}
                right.effects=shot.effects.compactMap { effect in
                    guard effect.start+effect.frames>left else{return nil}
                    return Effect(name:effect.name,start:effect.start-left,frames:effect.frames)
                }
                project.shots[index].frames=left
                project.shots[index].holdFrames=shot.holdFrames.map { max(0,$0-right.frames) }
                project.shots[index].effects=shot.effects.compactMap { effect in
                    guard effect.start<left else{return nil}
                    return Effect(name:effect.name,start:effect.start,frames:min(effect.frames,left-effect.start))
                }
                project.shots.insert(right,at:index+1)
                insertMedia(media,at:index+1,frames:frames)
                return
            }
            cursor += shot.frames
        }
        insertMedia(media,at:project.shots.count,frames:frames)
    }

    private var musicTrack: some View {
        let geometry = MusicTrackGeometry(shots:project.shots)
        let lastFrame=musicCuts.last ?? 0
        return VStack(alignment:.leading,spacing:3) {
            Label(project.music?.lastPathComponent ?? "Без фоновой музыки",systemImage:"waveform")
                .font(.caption).padding(.horizontal,6)
            if musicCuts.count>1 {
                let segments=Array(zip(musicCuts,musicCuts.dropFirst()))
                ZStack(alignment:.topLeading) {
                    ForEach(segments.indices,id:\.self) { i in
                        let (start,end)=segments[i]
                        let x=geometry.x(at:start)
                        let width=geometry.x(at:end)-x
                        HStack(spacing:3) {
                            Rectangle().fill(gold).frame(width:1,height:20)
                            if start<=project.frames && !project.eligible.isEmpty {
                                Menu {
                                    ForEach(project.eligible) { media in
                                        Button(media.name) {insertMedia(media,atFrame:start,frames:end-start)}
                                    }
                                } label: { Text(timecode(end-start)).monospacedDigit().lineLimit(1) }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                            } else {
                                Text(timecode(end-start)).monospacedDigit().lineLimit(1)
                            }
                        }
                        .font(.caption2).frame(width:max(1,width),alignment:.leading).clipped()
                        .help("Склейка \(timecode(start)) · до следующей \(timecode(end-start))")
                        .offset(x:x)
                    }
                    Rectangle().fill(gold).frame(width:1,height:20).offset(x:geometry.x(at:lastFrame))
                }
                .frame(width:max(geometry.x(at:lastFrame)+1,geometry.x(at:project.frames)),height:20,alignment:.topLeading)
            }
        }.padding(.vertical,5).frame(minWidth:300,alignment:.leading).background(Color.teal.opacity(0.25))
    }

    func insert(_ kind:Kind) {
        let source=kind == .title ? nil:project.eligible.first
        let s=Shot(kind:kind,source:source?.id,frames:min(90,source?.frames ?? 90))
        project.shots.insert(s,at:index.map{$0+1} ?? project.shots.count);selected=s.id
    }
    func importPanel(replacing:UUID?=nil,includeAudio:Bool=false) {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=includeAudio ? [.movie,.video,.audio] : [.movie,.video]
        panel.allowsMultipleSelection=replacing==nil
        guard panel.runModal() == .OK else{return}
        if includeAudio {importSources(panel.urls)}
        else {load(panel.urls,replacing:replacing)}
    }

    func importSources(_ urls:[URL]) {
        var video:[URL]=[]
        var audio:[URL]=[]
        for url in urls {
            let type=(try? url.resourceValues(forKeys:[.contentTypeKey]).contentType) ?? UTType(filenameExtension:url.pathExtension)
            if type?.conforms(to:.audio) == true {audio.append(url)}
            else {video.append(url)}
        }
        project.addAudio(audio)
        load(video)
    }

    func selectMusic(_ url:URL) {
        guard project.music != url else{return}
        project.addAudio([url])
        project.music=url
        project.musicStart=0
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
        if panel.runModal() == .OK, let url=panel.url {selectMusic(url)}
    }
    func generate() {
        let p=project
        work("Подбор фрагментов") { try Engine.generate(p) } apply:{ result in project=result;project.didAutoMontage=true;selected=result.shots.first?.id;status="Монтаж готов · \(result.shots.count) блоков" }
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
        work("Подбор фрагментов"){try Engine.generate(p,keepTimeline:true,only:only)} apply:{project=$0;if only == nil {project.didAutoMontage=true};status="Подбор завершён"}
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
            guard !(p.videos.map(\.url)+p.audioSources).contains(where:{$0.resolvingSymlinksInPath().standardizedFileURL==path}) else{error="Выберите имя, отличное от исходного файла";return}
            dest=url
        }
        work(preview ? "Подготовка просмотра":"Экспорт фильма") {
            try Engine.render(p,to:dest,preview:preview){a,b in DispatchQueue.main.async {progress=Double(a)/Double(b)}}
            return dest
        } apply:{ url in
            if preview {clearPreview();selected=p.shots.first?.id;previewURL=url;let movie=AVPlayer(url:url);player=movie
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

private struct MusicCutSettings: Equatable {
    let url:URL?
    let start:Double
    let density:String
    let frames:Int
}

private struct MusicTrackGeometry {
    let shots:[Shot]

    func x(at frame:Int)->CGFloat {
        var x:CGFloat=0
        var remaining=frame
        for shot in shots {
            let width=max(72,min(360,Double(shot.frames)*0.95))+2
            if remaining<shot.frames {return x+width*Double(remaining)/Double(shot.frames)}
            remaining -= shot.frames
            x += width
        }
        return x+Double(remaining)*0.95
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


private struct VolumeSlider: View {
    let label:String
    @Binding var volume:Double

    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(label)
                Spacer()
                Text(volume,format:.percent.precision(.fractionLength(0))).monospacedDigit()
            }.font(.caption)
            Slider(value:$volume,in:0...1,step:0.01).accessibilityLabel(label)
        }
    }
}


private struct SettingHelp: View {
    let message:String
    @ViewState private var shown=false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName:"questionmark.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(message)
        .accessibilityLabel("Подсказка")
        .accessibilityHint(message)
        .popover(isPresented:$shown,arrowEdge:.trailing) {
            Text(message).font(.callout).frame(width:240,alignment:.leading).padding(12)
        }
    }
}
