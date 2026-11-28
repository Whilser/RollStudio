import SwiftUI
import AVKit
import UniformTypeIdentifiers
private typealias ViewState<Value> = State<Value>

@main struct RollStudioApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: Project()) { doc in Editor(document:doc.$document) }
        .defaultSize(width:1180,height:760)
    }
}

struct Editor: View {
    @Binding var document: Project
    @Environment(\.undoManager) private var undoManager
    @ViewState private var undoTarget = EditUndoTarget()
    @ViewState private var panel: EditorPanel?
    @ViewState private var previewOrigin = 0
    @ViewState private var livePreview = LivePreview()
    @ViewState private var livePreviewTask: Task<Void,Never>?
    @ViewState private var liveRequest: UUID?
    @ViewState private var liveProject: Project?
    @ViewState private var liveRange: Range<Int>?
    @ViewState private var playWhenReady = false
    @ViewState private var showExcluded = false
    @ViewState private var unavailableMedia: Set<URL> = []

    private var project: Project {
        get { document }
        nonmutating set { applyEdit(newValue, exclusions:excludedSources) }
    }
    private var editableProject: Binding<Project> {
        Binding(get:{project},set:{project=$0})
    }
    @ViewState private var selected: UUID?
    @ViewState private var excludedSources: Set<URL> = []
    @ViewState private var filmSettingsExpanded = true
    @ViewState private var soundExpanded = true
    @ViewState private var player: AVPlayer?
    @ViewState private var timeObserver: Any?
    @ViewState private var playerStatusObserver: NSKeyValueObservation?
    @ViewState private var playingShot: UUID?
    @ViewState private var musicCuts: [Int] = []
    @ViewState private var musicInfo: TimelineMusic?
    @ViewState private var previewURL: URL?
    @ViewState private var running: Task<Void,Never>?
    @ViewState private var preparingPreview = false
    @ViewState private var status = "Добавьте исходные видео"
    @ViewState private var error: String?
    @ViewState private var progress = 0.0
    @ViewState private var isTarget = false
    private let gold = Color(red:1,green:0.76,blue:0.26)
    private var musicDuration: Double? {
        guard musicInfo?.url == project.music else{return nil}
        return musicInfo?.duration
    }
    private var musicEndFrame: Int? {
        musicDuration.map {project.musicFrames(duration:$0,limit:project.seconds*30)}
    }
    private var blackTailFrames: Int {
        musicDuration.map {project.musicTailFrames(duration:$0)} ?? 0
    }
    private var timelineFrames: Int {project.frames+blackTailFrames}
    private var cutSettings: MusicCutSettings {
        let limit=max(project.seconds*30,project.frames)
        let frames=musicDuration.map {project.musicFrames(duration:$0,limit:limit)} ?? limit
        return MusicCutSettings(url:project.music,start:project.musicStart,
                                density:project.density,frames:project.music == nil ? 0 : frames)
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
                        if preparingPreview || livePreviewTask != nil {
                            PreviewPreparation(progress:preparingPreview ? progress : nil,tint:gold)
                        } else if let player {
                            MovieMonitor(player:player)
                        } else { VStack(spacing:12) {
                            Image(systemName:"play.rectangle").font(.system(size:52,weight:.thin)).foregroundStyle(.secondary)
                            Text(project.shots.isEmpty ? "Окно просмотра":"Монтаж готов к просмотру").foregroundStyle(.secondary)
                        } }
                    }
                    HStack {
                        Button { filmSettingsExpanded=false;prepareLivePreview(fromStart:true) } label:{ Label("Предпросмотр",systemImage:"play.fill") }
                            .disabled(project.shots.isEmpty)
                            .help("Смотреть с начала. Пробел — просмотр с выделенного кадра, пауза и продолжение.")
                            .contextMenu {
                                Button("Точный предпросмотр с рендером"){render(true)}.disabled(project.shots.isEmpty)
                            }
                        Button { previewCut() } label:{Label("Склейка",systemImage:"scissors")}
                            .disabled(index == nil).help("Проиграть до трёх секунд с каждой стороны склейки выбранного плана")
                        Spacer()
                        Text(timecode(timelineFrames)).font(.system(.title3,design:.monospaced))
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
                                Stepper("Длина",value:editableProject.seconds,in:1...300).labelsHidden()
                            }
                            HStack { ForEach([1,2,3,5],id:\.self) { m in
                                Button("\(m) мин"){project.seconds=m*60}.controlSize(.small)
                            } }
                            HStack {
                                Picker("Плотность",selection:editableProject.density) { ForEach(["Редкая","Средняя","Частая"],id:\.self){Text($0)} }
                                SettingHelp(message:"Ориентир длины плана: редкая — 4 с, средняя — 2,5 с, частая — 1,2 с. Границы подстраиваются под акценты музыки. Применяется при пересборке.")
                            }
                            HStack {
                                Toggle("По хронологии съёмки",isOn:editableProject.chronological)
                                SettingHelp(message:"Подбирает клипы от ранних к поздним по дате в метаданных или по дате создания файла. Применяется при пересборке.")
                            }
                            HStack {
                                Toggle("Учитывать лица",isOn:editableProject.faces)
                                SettingHelp(message:"Проверяет пять кадров каждого клипа и использует размер лиц при подборе крупных, средних и общих планов. Применяется при пересборке.")
                            }
                            HStack {
                                Picker("Цвет",selection:editableProject.grade) { ForEach(["Оригинал","Чёрно-белый","Тёплый","Холодный"],id:\.self){Text($0)} }
                                SettingHelp(message:"Цветовой фильтр для предпросмотра и экспорта. «Оригинал» оставляет исходный цвет.")
                            }
                            HStack {
                                Picker("Экспорт",selection:editableProject.width) { Text("1080p").tag(1920); Text("720p").tag(1280); Text("360p").tag(640) }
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
                }.frame(minWidth:300,idealWidth:300,maxWidth:320)
            }
            Divider()
            VStack(alignment:.leading,spacing:10) {
                ViewThatFits(in:.horizontal) {
                    HStack {
                        timelineHeading
                        Spacer(minLength:12)
                        timelineActions
                    }
                    VStack(alignment:.leading,spacing:8) {
                        timelineHeading
                        timelineActions
                    }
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
                                    if let liveRange,!liveRange.contains(frames) {
                                        self.liveRange=nil
                                        player?.currentItem?.forwardPlaybackEndTime = .invalid
                                    }
                                    if frames >= previewOrigin,
                                       let player, Double(frames-previewOrigin)/30 < player.currentItem?.duration.seconds ?? 0 {
                                        player.seek(to:CMTime(value:Int64(frames-previewOrigin),timescale:30),toleranceBefore:.zero,toleranceAfter:.zero)
                                    }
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
                                        HStack(spacing:4) {
                                            Image(systemName:icon(s.kind))
                                            Text("\(i+1)")
                                            if s.locked {Image(systemName:"lock.fill")}
                                            let warnings=shotWarnings(s)
                                            if !warnings.isEmpty {
                                                Image(systemName:"exclamationmark.triangle.fill")
                                                    .foregroundStyle(.yellow)
                                                    .help(warnings)
                                                    .accessibilityLabel(warnings)
                                            }
                                        }
                                        Text(s.kind == .title ? s.title : project.videos.first(where:{$0.id==s.source})?.name ?? "Выберите клип").lineLimit(1)
                                        Text(timelineDuration(s.frames)).monospacedDigit()
                                            .help("Длительность \(timecode(s.frames))")
                                    }.font(.caption).padding(7).frame(width:max(72,min(360,Double(s.frames)*0.95)),alignment:.leading)
                                        .background((s.kind == .title ? Color.purple : s.kind == .live ? .teal : gold).opacity(0.22),
                                                    in:RoundedRectangle(cornerRadius:3))
                                        .overlay(RoundedRectangle(cornerRadius:4).stroke(playingShot == s.id ? gold : selected == s.id ? .white : .clear,lineWidth:2))
                                        .overlay(alignment:.topTrailing) {
                                            let effects=project.appliedTransitionStyles(at:i)
                                            if !effects.isEmpty {
                                                let labels=effects.map(\.label).joined(separator:" · ")
                                                Image(systemName:"circle.lefthalf.filled")
                                                    .font(.caption)
                                                    .foregroundStyle(gold)
                                                    .padding(4)
                                                    .background(.black.opacity(0.85),in:Circle())
                                                    .padding(8)
                                                    .help(labels)
                                                    .accessibilityLabel(labels)
                                            }
                                        }
                                }.buttonStyle(.plain).id(s.id)
                                .draggable("shot:"+s.id.uuidString)
                                .dropDestination(for:String.self) { items,location in
                                    guard let value=items.first,value.hasPrefix("shot:"),
                                          let id=UUID(uuidString:String(value.dropFirst(5))) else{return false}
                                    let width=max(72,min(360,Double(s.frames)*0.95))
                                    return moveShot(id,relativeTo:s.id,after:location.x>=width/2)
                                }
                                .accessibilityValue(playingShot == s.id ? "Текущий план":"")
                                .contextMenu {
                                    if s.kind != .title {
                                        Button("Выбрать отрезок…"){openShotRange(s.id)}.disabled(sourceForRange(s) == nil)
                                        Button("Заменить фрагмент"){selected=s.id;refresh(only:s.id)}.disabled(s.locked)
                                        Button("Заменить на…"){panel = .replace(s.id)}
                                            .disabled(s.locked || project.eligible.isEmpty)
                                    }
                                    if i==project.shots.count-1,let end=musicEndFrame,end>project.frames,
                                       Engine.lastShotLimits(in:project,musicEnd:end).contains(end-project.frames) {
                                        Button("Растянуть до конца музыки"){trimLastShot(s.id,by:end-project.frames)}
                                    }
                                    Button("Вставить перед…"){panel = .insert(s.id,false)}.disabled(project.eligible.isEmpty)
                                    Button("Вставить после…"){panel = .insert(s.id,true)}.disabled(project.eligible.isEmpty)
                                    Button("Дублировать"){
                                        var copy=s
                                        copy.id=UUID()
                                        project.shots.insert(copy,at:i+1)
                                        selected=copy.id
                                    }
                                    Button("Удалить"){deleteShot(i)}
                                }
                                .overlay(alignment:.trailing) {rollHandle(for:s,boundary:i+1,leading:false)}
                                .overlay(alignment:.leading) {rollHandle(for:s,boundary:i,leading:true)}
                            }
                            if blackTailFrames>0 {
                                Color.clear.frame(width:CGFloat(blackTailFrames)*0.95,height:0)
                            }
                        }
                        .overlay(alignment:.trailing) {
                            if blackTailFrames>0 {blackTailCard(blackTailFrames)}
                        }
                        .padding(.vertical,project.shots.isEmpty ? 0 : FilmStrip.edgeHeight)
                        .background {
                            if !project.shots.isEmpty {FilmStrip()}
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
            else if livePreviewTask != nil {
                Button("Отменить"){
                    cancelLiveRequest()
                    if liveProject != project {clearPreview()}
                    status="Отменено"
                }
            }
        }.font(.caption).padding(.horizontal,14).padding(.vertical,6).background(.bar) }
        .frame(minWidth:860,minHeight:580)
        .background(WindowFramePersistence(onPreviewShortcut:handlePreviewShortcut).frame(width:0,height:0))
        .preferredColorScheme(.dark)
        .alert("RollStudio",isPresented:Binding(get:{error != nil},set:{if !$0 { error=nil }})){Button("OK"){error=nil}} message:{Text(error ?? "")}
        .sheet(item:$panel) { item in
            switch item {
            case let .insert(id,after):
                ClipPicker(media:project.eligible,title:after ? "Вставить после кадра" : "Вставить перед кадром") { media in
                    guard let target=project.shots.firstIndex(where:{$0.id==id}) else{return}
                    insertMedia(media,at:target+(after ? 1 : 0))
                }
            case let .replace(id):
                ClipPicker(media:project.eligible,title:"Заменить кадр") { media in
                    var updated=project
                    guard Engine.replaceShot(id,with:media,in:&updated) else{return}
                    applyEdit(updated,exclusions:excludedSources,name:"Заменить кадр")
                    selected=id
                }
            case let .sourceRange(id):
                if let shot=project.shots.first(where:{$0.id==id}), let media=sourceForRange(shot) {
                    ShotRangePicker(shot:shot,media:media) { offset in
                        var updated=project
                        guard Engine.slideShot(id,to:offset,in:&updated) else{return}
                        applyEdit(updated,exclusions:excludedSources,name:"Выбрать отрезок")
                        selected=id
                    }
                }
            case .range:
                MontageRangePicker(shots:project.shots,selected:index ?? 0) { range in
                    panel=nil
                    refresh(range:range)
                }
            case let .regions(id):
                if let media=project.videos.first(where:{$0.id==id}) {
                    SourceRegionPicker(media:media) { regions in
                        if let i=project.videos.firstIndex(where:{$0.id==id}) {project.videos[i].regions=regions}
                    }
                }
            case .music:
                if let url=project.music {
                    MusicRangePicker(url:url,initialStart:project.musicStart,length:project.seconds,density:project.density) { start,length in
                        var updated=project
                        updated.musicStart=start
                        updated.seconds=length
                        project=updated
                    }
                }
            }
        }
        .onChange(of:project) { _,updated in
            if !updated.shots.isEmpty,liveProject != nil || livePreviewTask != nil {
                prepareLivePreview(autoplay:false,afterEdit:true)
            } else {
                cancelLiveRequest()
                clearPreview()
            }
        }
        .task(id:project.music) {await loadMusicDuration()}
        .task(id:cutSettings) {await loadMusicCuts()}
        .task(id:project.videos.map(\.url)) { await checkMediaFiles() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            Task {await checkMediaFiles()}
        }
        .onDisappear { running?.cancel(); cancelLiveRequest(); clearPreview() }
    }
    private var soundControls: some View {
        VStack(alignment:.leading,spacing:8) {
            VolumeSlider(label:"Музыка",volume:editableProject.musicVolume)
            Picker("Оригинальный звук",selection:Binding(
                get:{project.originalAudioForAll == true},
                set:{project.originalAudioForAll=$0}
            )) {
                Text("На выбранных").tag(false)
                Text("На всех").tag(true)
            }
            VolumeSlider(label:"Общая громкость оригинала",volume:editableProject.liveVolume)
            if project.music != nil {
                Toggle("Приглушать музыку под речь",isOn:Binding(
                    get:{project.duckMusicUnderSpeech != false},
                    set:{project.duckMusicUnderSpeech=$0}
                ))
                Button("Диапазон музыки…"){panel = .music}
                Stepper("Начало музыки · \(Int(project.musicStart)) с",value:editableProject.musicStart,in:0...7200)
            }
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
        if !excludedSources.isEmpty {
            Toggle("Только исключённые",isOn:$showExcluded)
        }
        ScrollView {
            VStack(alignment:.leading,spacing:6) {
                ForEach(project.videos.filter { !showExcluded || excludedSources.isEmpty || excludedSources.contains(sourceURL($0)) }) { m in
                    HStack {
                        MediaThumbnail(url:m.url)
                        VStack(alignment:.leading) { Text(m.name).lineLimit(1);Text(timecode(m.frames)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        Spacer()
                        let suitable=eligible.contains(m.id)
                        let inTimeline=used.contains(m.id)
                        let label = !suitable ? "Не подходит для формата фильма" :
                            inTimeline ? "Используется в монтаже" : "Подходит, свободен"
                        if excludedSources.contains(sourceURL(m)) {
                            Button { restoreSource(m) } label:{Image(systemName:"arrow.uturn.backward.circle")}
                                .buttonStyle(.borderless)
                                .help("Вернуть в автомонтаж")
                                .accessibilityLabel("Вернуть в автомонтаж")
                        } else if project.didAutoMontage == true {
                            Circle()
                                .fill(!suitable ? Color.red : inTimeline ? Color.green : Color.yellow)
                                .frame(width:8,height:8)
                                .help(label)
                                .accessibilityLabel(label)
                        }
                    }.padding(6).background(.quaternary,in:RoundedRectangle(cornerRadius:5))
                    .draggable("media:"+m.id.uuidString)
                    .contextMenu {
                        Button("Отметить фрагменты…"){panel = .regions(m.id)}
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
        let b = editableProject.shots[i]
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
                project.shots[i].sourceEnd=nil
                project.shots[i].cropX=nil
                project.shots[i].cropY=nil
                resizeShot(i,to:project.shots[i].frames)
            })) { Text("Выберите").tag(nil as UUID?);ForEach(project.eligible){Text($0.name).tag(Optional($0.id))} }
            if let m=project.videos.first(where:{$0.id==project.shots[i].source}) {
                if project.vertical { CropEditor(media:m,shot:b) }
                Stepper("Вход · \(timecode(project.shots[i].offset))",value:Binding(get:{project.shots[i].offset},set:{ offset in
                    project.shots[i].offset=offset
                    project.shots[i].sourceEnd=nil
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
        speedControls(project.shots[i])
        Divider().padding(.top,4)
        VStack(alignment:.leading,spacing:12) {
            transitionControl(i,incoming:true)
            transitionControl(i,incoming:false)
        }
        Divider()
        VStack(alignment:.leading,spacing:14) {
            Toggle("Зафиксировать блок",isOn:b.locked)
            HStack {
                Button { project.shots.swapAt(i,i-1) } label:{Image(systemName:"arrow.left")}.disabled(i==0)
                Button { project.shots.swapAt(i,i+1) } label:{Image(systemName:"arrow.right")}.disabled(i+1==project.shots.count)
                Button { deleteShot(i) } label:{Image(systemName:"trash")}
            }
        }.padding(.top,6)
    }

    @ViewBuilder private func rollHandle(for shot:Shot,boundary:Int,leading:Bool) -> some View {
        if !leading,boundary==project.shots.count {
            let end=musicEndFrame
            let limits=Engine.lastShotLimits(in:project,musicEnd:end)
            if limits != 0...0 {
                RollCutHandle(frame:project.frames,leftFrames:shot.frames,rightFrames:nil,leading:false,
                              limits:limits,marks:musicCuts+(end.map {[$0]} ?? [])) { delta in
                    trimLastShot(shot.id,by:delta)
                }
            }
        } else {
            let limits=Engine.rollLimits(after:boundary-1,in:project)
            if limits != 0...0 {
                let left=project.shots[boundary-1], right=project.shots[boundary]
                let frame=project.shots.prefix(boundary).reduce(0){$0+$1.frames}
                RollCutHandle(frame:frame,leftFrames:left.frames,rightFrames:right.frames,leading:leading,
                              limits:limits,marks:musicCuts) { delta in
                    var updated=project
                    guard let current=updated.shots.firstIndex(where:{$0.id==shot.id}) else{return}
                    let previous=leading ? current-1 : current
                    guard Engine.rollCut(after:previous,by:delta,in:&updated) else{return}
                    applyEdit(updated,exclusions:excludedSources,name:"Передвинуть склейку")
                    selected=shot.id
                }
            }
        }
    }

    private func trimLastShot(_ id:UUID,by delta:Int) {
        var updated=project
        guard updated.shots.last?.id==id,Engine.trimLastShot(by:delta,in:&updated,musicEnd:musicEndFrame) else{return}
        applyEdit(updated,exclusions:excludedSources,name:"Изменить конец фильма")
        selected=id
    }

    private var timelineHeading: some View {
        HStack(spacing:8) {
            Text("Монтажная шкала").font(.headline)
            Text("30 кадр/с").foregroundStyle(.secondary)
        }.fixedSize(horizontal:true,vertical:false)
    }

    private var timelineActions: some View {
        let shot=index.map {project.shots[$0]}
        let canReplace=shot.map { $0.kind != .title && !$0.locked } ?? false
        return HStack {
            Button("Заменить фрагмент") {
                if canReplace,let shot {refresh(only:shot.id)}
            }.disabled(!canReplace)
            Button("Выбрать отрезок…") {
                if let shot {openShotRange(shot.id)}
            }.disabled(shot.flatMap(sourceForRange) == nil)
            Button("Пересобрать участок…"){panel = .range}.disabled(project.shots.isEmpty)
            Button("Обновить кадры"){refresh()}.disabled(project.shots.isEmpty)
            Menu("Добавить блок") {
                ForEach(Kind.allCases,id:\.self) { kind in Button(kind.rawValue){insert(kind)} }
            }
        }.fixedSize(horizontal:true,vertical:false)
    }

    func changeFormat(_ vertical:Bool) {
        let excluded=excludedSources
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
                    p=try Engine.generate(p,keepTimeline:true,only:p.shots[i].id,excludedSources:excluded)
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

    private func checkMediaFiles() async {
        let urls=project.videos.map(\.url)
        let missing=await Task.detached(priority:.utility) {
            Set(urls.filter { !FileManager.default.isReadableFile(atPath:$0.path) })
        }.value
        if !Task.isCancelled, urls == project.videos.map(\.url) {unavailableMedia=missing}
    }

    private func openShotRange(_ id:UUID) {
        player?.pause()
        selected=id
        panel = .sourceRange(id)
    }

    private func sourceForRange(_ shot:Shot) -> Media? {
        guard !shot.locked,shot.kind != .title else{return nil}
        return project.videos.first {
            $0.id==shot.source && !unavailableMedia.contains($0.url) && Engine.sourceFramesLeft(shot,media:$0)>0
        }
    }

    private func shotWarnings(_ shot:Shot) -> String {
        guard shot.kind != .title else{return ""}
        guard let media=project.videos.first(where:{$0.id==shot.source}),
              !unavailableMedia.contains(media.url),
              Engine.sourceFramesLeft(shot,media:media)>0 else{return "Исходник недоступен"}
        let motion=Engine.playback(shot,available:Engine.sourceFramesLeft(shot,media:media))
        var warnings:[String]=[]
        if motion.rate>0 && motion.rate<=0.5 {
            warnings.append("Сильное замедление · \(motion.rate.formatted(.number.precision(.fractionLength(0...2))))×")
        }
        if motion.rate==0 || motion.hold>0 {warnings.append("Есть стоп-кадр")}
        return warnings.joined(separator:"\n")
    }

    private func sourceURL(_ media:Media) -> URL {
        media.url.resolvingSymlinksInPath().standardizedFileURL
    }

    private func restoreSource(_ media:Media) {
        var exclusions=excludedSources
        exclusions.remove(sourceURL(media))
        applyEdit(project,exclusions:exclusions,name:"Вернуть исходник")
    }

    private func deleteShot(_ index:Int) {
        var updated=project
        var exclusions=excludedSources
        guard updated.shots.indices.contains(index) else{return}
        if let source=Engine.deleteShot(index,from:&updated) {exclusions.insert(source)}
        applyEdit(updated,exclusions:exclusions,name:"Удалить кадр")
        selected=project.shots.isEmpty ? nil : project.shots[max(0,index-1)].id
    }

    private func applyEdit(_ updated:Project, exclusions:Set<URL>, name:String="Изменить проект") {
        let previous=document
        let previousExclusions=excludedSources
        guard updated != previous || exclusions != previousExclusions else{return}
        undoManager?.registerUndo(withTarget:undoTarget) { _ in
            applyEdit(previous,exclusions:previousExclusions,name:name)
        }
        undoManager?.setActionName(name)
        if updated != previous {document=updated}
        excludedSources=exclusions
        if exclusions.isEmpty {showExcluded=false}
    }

    private func maxDuration(_ i:Int)->Int {
        let shot=project.shots[i]
        guard shot.kind != .title, let media=project.videos.first(where:{$0.id==shot.source}) else{return 108000}
        let available=max(1,min(media.frames,shot.sourceEnd ?? media.frames)-shot.offset)
        let rate=Engine.speed(shot)
        if rate <= 0 {return 108000}
        let motionFrames=Int(min(108000,(Double(available)/rate+0.000001).rounded(.down)))
        return max(1,min(108000,motionFrames+max(0,shot.holdFrames ?? 0)))
    }
    private func resizeShot(_ i:Int,to requested:Int) {
        let length=max(1,min(maxDuration(i),requested))
        guard length != project.shots[i].frames else{return}
        var updated=project
        Engine.resizeShot(&updated.shots[i],to:length)
        project=updated
    }

    @ViewBuilder private func speedControls(_ shot:Shot) -> some View {
        if shot.kind != .title,let media=project.videos.first(where:{$0.id==shot.source}) {
            ShotSpeedControl(shot:shot,media:media,available:sourceForRange(shot) != nil) { rate in
                var updated=project
                guard Engine.changeSpeed(shot.id,to:rate,in:&updated) else{return}
                applyEdit(updated,exclusions:excludedSources,name:"Изменить скорость")
                selected=shot.id
            }
        }
    }

    private func loadMusicDuration() async {
        guard let url=project.music else{musicInfo=nil;return}
        let duration=await Task.detached(priority:.utility) {try? Engine.musicDuration(url)}.value
        guard !Task.isCancelled,project.music==url else{return}
        musicInfo=duration.map {TimelineMusic(url:url,duration:$0)}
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

    private func timelineDurationLabel(_ frames:Int) -> some View {
        Text(timelineDuration(frames))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func timelineDuration(_ frames:Int) -> String {
        let seconds=(frames+15)/30
        return String(format:"%d:%02d",seconds/60,seconds%60)
    }

    private func blackTailCard(_ frames:Int) -> some View {
        let width=CGFloat(frames)*0.95
        return RoundedRectangle(cornerRadius:3)
            .fill(.black)
            .overlay {
                if width>=28 {
                    Text(timelineDuration(frames)).font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width:width)
            .help("Чёрный экран до конца музыки · \(timecode(frames))")
            .accessibilityLabel("Чёрный экран до конца музыки")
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
                                } label: { timelineDurationLabel(end-start) }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                            } else {
                                timelineDurationLabel(end-start)
                            }
                        }
                        .font(.caption2).frame(width:max(1,width),alignment:.leading).clipped()
                        .help("Склейка \(timecode(start)) · до следующей \(timecode(end-start))")
                        .offset(x:x)
                    }
                    Rectangle().fill(gold).frame(width:1,height:20).offset(x:geometry.x(at:lastFrame))
                }
                .frame(width:max(geometry.x(at:lastFrame)+1,geometry.x(at:timelineFrames)),height:20,alignment:.topLeading)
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
                var updated=project
                for i in updated.shots.indices where updated.shots[i].source==id {
                    updated.shots[i].offset=min(updated.shots[i].offset,m.frames-1)
                    updated.shots[i].sourceEnd=nil
                }
                project=updated
            }
            status="В медиатеке · \(videos.count)"
        }
    }
    func musicPanel() {
        let panel=NSOpenPanel();panel.allowedContentTypes=[.audio]
        if panel.runModal() == .OK, let url=panel.url {selectMusic(url)}
    }
    func generate() {
        let excluded=excludedSources
        let p=project
        work("Подбор фрагментов") { try Engine.generate(p,excludedSources:excluded) } apply:{ result in project=result;project.didAutoMontage=true;selected=result.shots.first?.id;status="Монтаж готов · \(result.shots.count) блоков" }
    }
    @ViewBuilder private func transitionControl(_ index:Int,incoming:Bool) -> some View {
        let boundary=incoming ? index : index+1
        let label=incoming ? "Вход" : "Выход"
        let displayed=project.displayedTransition(for:index,incoming:incoming)
        let limit=project.transitionLimit(at:boundary,style:displayed?.style)
        let zoomLimit=project.transitionLimit(at:boundary,style:.zoomCut)
        let length=max(2,min(limit,displayed?.frames ?? 2))
        let hasTiming=displayed != nil && limit>=2

        HStack(spacing:6) {
            HStack(spacing:2) {
                if !incoming { Rectangle().frame(width:1,height:10) }
                Image(systemName:"arrow.right")
                if incoming { Rectangle().frame(width:1,height:10) }
            }
            .foregroundStyle(.secondary)
            .frame(width:20,height:26)
            .help(label)
            .accessibilityHidden(true)

            Picker(label,selection:Binding(
                get:{project.displayedTransition(for:index,incoming:incoming)?.style},
                set:{style in
                    guard let style else {
                        updateTransition(nil,at:boundary)
                        return
                    }
                    let maximum=project.transitionLimit(at:boundary,style:style)
                    guard maximum>=2 else{return}
                    let preferred=style == .zoomCut ? CutZoom.defaultFrames : (displayed?.frames ?? 15)
                    updateTransition(CutTransition(style:style,frames:min(maximum,preferred)),at:boundary)
                }
            )) {
                Text("Срез").tag(nil as CutStyle?)
                ForEach(CutStyle.allCases,id:\.self) { style in
                    Text(style.label).tag(Optional(style))
                        .disabled(project.transitionLimit(at:boundary,style:style)<2)
                }
            }
            .labelsHidden()
            .frame(maxWidth:.infinity,alignment:.leading)
            .help("\(label): \(displayed?.style.label ?? "Срез")")
            .disabled(max(limit,zoomLimit)<2)

            if hasTiming {
                TransitionDurationField(frames:Binding(get:{length},set:{frames in
                    guard let effect=project.displayedTransition(for:index,incoming:incoming) else{return}
                    updateTransition(CutTransition(style:effect.style,frames:frames),at:boundary)
                }),limit:max(2,limit),label:"Длительность — \(label.lowercased())")

                Button {
                    guard let effect=project.displayedTransition(for:index,incoming:incoming) else{return}
                    let frame=project.shots.prefix(boundary).reduce(0){$0+$1.frames}
                    let lead=boundary==project.shots.count || effect.style == .zoomCut ? length : 0
                    let start=max(0,frame-lead-45)
                    let end=min(timelineFrames,frame+length+45)
                    prepareLivePreview(range:start..<end)
                } label:{
                    Image(systemName:"play.fill")
                        .font(.system(size:10,weight:.semibold))
                        .frame(width:26,height:26)
                        .background(.quaternary,in:RoundedRectangle(cornerRadius:5))
                }
                .buttonStyle(.plain)
                .help("Смотреть: \(label.lowercased())")
                .accessibilityLabel("Смотреть: \(label.lowercased())")
            } else {
                Text("—")
                    .foregroundStyle(.secondary)
                    .frame(width:TransitionDurationField.width,height:26)
                    .accessibilityLabel("Длительность не применяется")
                Color.clear.frame(width:26,height:26)
                    .accessibilityHidden(true)
            }
        }.font(.system(size:12))
    }

    private func updateTransition(_ transition:CutTransition?,at boundary:Int) {
        var updated=project
        updated.setTransition(transition,at:boundary)
        applyEdit(updated,exclusions:excludedSources,name:"Изменить переход")
    }
    func refresh(only:UUID?=nil,range:ClosedRange<Int>?=nil) {
        let excluded=excludedSources
        let p=project
        work("Подбор фрагментов"){try Engine.generate(p,keepTimeline:true,only:only,range:range,excludedSources:excluded)} apply:{project=$0;if only == nil {project.didAutoMontage=true};status="Подбор завершён"}
    }
    func clearPreview() {
        liveProject=nil
        liveRange=nil
        previewOrigin=0
        playerStatusObserver=nil
        if let timeObserver { player?.removeTimeObserver(timeObserver); self.timeObserver=nil }
        playingShot=nil
        player?.pause();player=nil
        if let previewURL {try? FileManager.default.removeItem(at:previewURL);self.previewURL=nil}
    }
    private func handlePreviewShortcut() -> Bool {
        guard panel == nil, error == nil, !project.shots.isEmpty else{return false}
        guard running == nil else{return true}
        if livePreviewTask != nil {
            playWhenReady.toggle()
            return true
        }
        if let player,liveProject == nil || liveProject == project {
            if player.timeControlStatus != .paused {
                player.pause()
            } else {
                let end=liveRange.map {LivePreview.time($0.upperBound).seconds} ?? player.currentItem?.duration.seconds ?? .nan
                if end.isFinite,player.currentTime().seconds >= end-1/60.0 {
                    seekPreview(player,to:liveRange?.lowerBound ?? 0,autoplay:true)
                } else {
                    player.play()
                }
            }
        } else {
            filmSettingsExpanded=false
            prepareLivePreview()
        }
        return true
    }

    private func cancelLiveRequest() {
        livePreviewTask?.cancel()
        livePreviewTask=nil
        liveRequest=nil
    }

    private func prepareLivePreview(range:Range<Int>?=nil,autoplay:Bool=true,afterEdit:Bool=false,fromStart:Bool=false) {
        guard running == nil,!project.shots.isEmpty else{return}
        let snapshot=project
        func startFrame() -> Int {range?.lowerBound ?? (fromStart ? 0 : selectedStart(in:snapshot))}
        cancelLiveRequest()
        if let player,liveProject == snapshot {
            liveRange=range
            player.currentItem?.forwardPlaybackEndTime=range.map {LivePreview.time($0.upperBound)} ?? .invalid
            seekPreview(player,to:startFrame(),autoplay:autoplay)
            status=range == nil ? "Предпросмотр" : "Предпросмотр склейки"
            return
        }

        player?.pause()
        playWhenReady=autoplay
        let request=UUID()
        liveRequest=request
        status="Подготовка предпросмотра"
        livePreviewTask=Task { @MainActor in
            defer {
                if liveRequest == request {
                    liveRequest=nil
                    livePreviewTask=nil
                }
            }
            do {
                if afterEdit {try await Task.sleep(for:.milliseconds(120))}
                let timeline=try await livePreview.makeComposition(snapshot,clock:Bundle.main.url(forResource:"PreviewClock",withExtension:"mp4"),musicDuration:musicDuration)
                try Task.checkCancellation()
                guard liveRequest == request,project == snapshot else{return}
                let item=timeline.playerItem()
                item.forwardPlaybackEndTime=range.map {LivePreview.time($0.upperBound)} ?? .invalid
                startPreview(item,shots:snapshot.shots,origin:0,at:startFrame(),autoplay:playWhenReady)
                liveProject=snapshot
                liveRange=range
                status=range == nil ? "Предпросмотр" : "Предпросмотр склейки"
            } catch is CancellationError {
            } catch {
                guard liveRequest == request else{return}
                clearPreview()
                status="Предпросмотр недоступен"
                if !afterEdit {self.error=error.localizedDescription+"\nДля проверки можно открыть точный предпросмотр через контекстное меню."}
            }
        }
    }

    private func selectedStart(in snapshot:Project) -> Int {
        guard let selected,let index=snapshot.shots.firstIndex(where:{$0.id==selected}) else{return 0}
        return snapshot.shots.prefix(index).reduce(0){$0+$1.frames}
    }

    private func seekPreview(_ movie:AVPlayer,to frame:Int,autoplay:Bool) {
        movie.pause()
        movie.seek(to:LivePreview.time(frame),toleranceBefore:.zero,toleranceAfter:.zero) { finished in
            Task { @MainActor in
                if finished,autoplay,player === movie {movie.play()}
            }
        }
    }

    private func previewCut() {
        guard let i=index else{return}
        let boundary=project.shots.prefix(i+1).reduce(0){$0+$1.frames}
        prepareLivePreview(range:max(0,boundary-90)..<min(timelineFrames,boundary+90))
    }
    func render(_ preview:Bool,range:Range<Int>?=nil) {
        let p=project
        let startFrame=preview && range == nil ? selectedStart(in:p) : 0
        let dest:URL
        if preview {
            cancelLiveRequest()
            dest=FileManager.default.temporaryDirectory.appendingPathComponent("roll-preview-\(UUID().uuidString).mp4")
        }
        else {
            let panel=NSSavePanel();panel.allowedContentTypes=[.mpeg4Movie];panel.nameFieldStringValue="Мой фильм.mp4"
            guard panel.runModal() == .OK,let url=panel.url else{return}
            let path=url.resolvingSymlinksInPath().standardizedFileURL
            guard !(p.videos.map(\.url)+p.audioSources).contains(where:{$0.resolvingSymlinksInPath().standardizedFileURL==path}) else{error="Выберите имя, отличное от исходного файла";return}
            dest=url
        }
        work(preview ? "Подготовка предпросмотра":"Экспорт фильма",preparesPreview:preview) {
            try Engine.render(p,to:dest,preview:preview,range:range){a,b in DispatchQueue.main.async {progress=Double(a)/Double(b)}}
            return dest
        } apply:{ url in
            if preview {
                startPreview(AVPlayerItem(url:url),file:url,shots:p.shots,origin:range?.lowerBound ?? 0,at:startFrame)
                status=range == nil ? "Предпросмотр" : "Предпросмотр склейки"
            } else {
                status="Сохранено · \(url.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
    private func startPreview(_ item:AVPlayerItem,file:URL?=nil,shots:[Shot],origin:Int,at startFrame:Int,autoplay:Bool=true) {
        clearPreview()
        previewOrigin=origin
        previewURL=file
        let movie=AVPlayer(playerItem:item)
        player=movie
        playerStatusObserver=item.observe(\.status,options:[.initial,.new]) { item,_ in
            guard item.status == .failed else{return}
            let message=item.error?.localizedDescription ?? "Не удалось открыть видео."
            Task { @MainActor in
                guard player === movie else{return}
                clearPreview()
                status="Предпросмотр недоступен"
                error=file == nil ? message+"\nТочный предпросмотр доступен в контекстном меню кнопки просмотра." : message
            }
        }

        var end=0
        let boundaries=shots.map { shot in
            end += shot.frames
            return (end,shot.id)
        }
        func beginPlayback(shouldPlay:Bool) {
            guard player === movie else{return}
            timeObserver=movie.addPeriodicTimeObserver(forInterval:CMTime(value:1,timescale:30),queue:.main) { [weak movie] time in
                guard movie != nil,player === movie,time.isNumeric else{return}
                let frame=CMTimeConvertScale(time,timescale:30,method:.roundTowardNegativeInfinity).value+Int64(origin)
                let id=boundaries.first(where:{Int64($0.0)>frame})?.1 ?? boundaries.last?.1
                if playingShot != id {
                    playingShot=id
                    selected=id
                }
            }
            if shouldPlay {movie.play()}
        }

        if startFrame > 0 {
            let time=CMTime(value:Int64(startFrame),timescale:30)
            movie.seek(to:time,toleranceBefore:.zero,toleranceAfter:.zero) { finished in
                Task { @MainActor in beginPlayback(shouldPlay:finished && autoplay) }
            }
        } else {
            beginPlayback(shouldPlay:autoplay)
        }
    }

    func work<T>(_ label:String,preparesPreview:Bool=false,_ action:@escaping ()throws->T,apply:@escaping (T)->Void) {
        guard running == nil else{return}
        status=label;progress=0
        preparingPreview=preparesPreview
        if preparesPreview {player?.pause()}
        running=Task { @MainActor in
            let worker=Task.detached(priority:.userInitiated){try action()}
            defer {
                preparingPreview=false
                running=nil
            }
            do {
                let value=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                try Task.checkCancellation();apply(value)
            } catch is CancellationError {status="Отменено"}
            catch {self.error=error.localizedDescription;status="Операция не выполнена"}
        }
    }
}

private struct PreviewPreparation: View {
    let progress: Double?
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing:10) {
            if reduceMotion {
                if let progress {
                    ProgressView(value:progress).frame(width:120)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName:"film").font(.title).foregroundStyle(tint)
                        .accessibilityHidden(true)
                }
            } else {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.large)
                    .accessibilityHidden(true)
            }
            Text("Подготовка предпросмотра").font(.headline).foregroundStyle(.white)
            if let progress {
                Text(progress,format:.percent.precision(.fractionLength(0)))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .tint(tint)
        .accessibilityElement(children:.combine)
    }
}

private struct TimelineMusic {
    let url: URL
    let duration: Double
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

struct MediaThumbnail: View {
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

struct MovieMonitor: NSViewRepresentable {
    let player: AVPlayer
    var controlsStyle: AVPlayerViewControlsStyle = .floating
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = controlsStyle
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
