import SwiftUI
import AVKit

private typealias RangeState<Value> = State<Value>

struct ShotRangePicker: View {
    let shot: Shot
    let media: Media
    let apply: (Int)->Void
    private let span: Int
    private let rate: Double

    @Environment(\.dismiss) private var dismiss
    @RangeState private var start: Int
    @RangeState private var player: AVPlayer?
    @RangeState private var playbackUnavailable = false

    init(shot:Shot,media:Media,apply:@escaping (Int)->Void) {
        self.shot=shot
        self.media=media
        self.apply=apply
        span=Engine.sourceSpan(shot,media:media)
        rate=Engine.playback(shot,available:Engine.sourceFramesLeft(shot,media:media)).rate
        _start=State(initialValue:shot.offset)
    }

    private var latestStart: Int {media.frames-span}

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Выбрать отрезок").font(.title2)
            Text(media.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Group {
                if let player {
                    MovieMonitor(player:player,controlsStyle:.none)
                } else {
                    MediaThumbnail(url:media.url,offset:start,width:540,height:224)
                }
            }
            .frame(width:540,height:224)
            .background(.black)
            filmstrip
            if latestStart > 0 {
                HStack {
                    Slider(value:Binding(get:{Double(start)},set:{start=Int($0)}),
                           in:0...Double(latestStart),step:1) { Text("Точка входа") }
                    Stepper("Сдвиг на один кадр",value:$start,in:0...latestStart).labelsHidden()
                }
            } else {
                Text("В этом кадре уже используется весь исходник.").foregroundStyle(.secondary)
            }
            HStack {
                Text("\(timecode(start)) — \(timecode(start+span))").monospacedDigit()
                    .accessibilityLabel("От \(timecode(start)) до \(timecode(start+span)) в исходнике")
                Spacer()
                Text("На шкале \(timecode(shot.frames))").monospacedDigit().foregroundStyle(.secondary)
            }
            HStack {
                if rate > 0 {
                    Button { playSelection() } label:{Label("Проиграть отрезок",systemImage:"play.fill")}
                        .disabled(player == nil)
                }
                if playbackUnavailable {
                    Text("Видео недоступно для просмотра").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Отмена"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("Применить"){apply(start);dismiss()}
                    .disabled(start == shot.offset).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width:580)
        .task {
            let asset=AVURLAsset(url:media.url)
            let playable=(try? await asset.load(.isPlayable)) == true
            guard !Task.isCancelled else{return}
            if playable {
                player=AVPlayer(playerItem:AVPlayerItem(asset:asset))
                showStart()
            } else {
                playbackUnavailable=true
            }
        }
        .onChange(of:start) { _,_ in showStart() }
        .onDisappear {
            player?.pause()
            player=nil
        }
    }

    private var filmstrip: some View {
        GeometryReader { geometry in
            let count=min(7,media.frames)
            let width=geometry.size.width/CGFloat(count)
            HStack(spacing:0) {
                ForEach(0..<count,id:\.self) { i in
                    let sample=min(media.frames-1,(i*2+1)*media.frames/(count*2))
                    if latestStart > 0 {
                        Button {start=max(0,min(latestStart,sample-span/2))} label: {
                            MediaThumbnail(url:media.url,offset:sample,width:width,height:44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Перейти к \(timecode(sample))")
                    } else {
                        MediaThumbnail(url:media.url,offset:sample,width:width,height:44)
                    }
                }
            }
            .overlay(alignment:.leading) {
                let pixelsPerFrame=geometry.size.width/CGFloat(media.frames)
                let selectionWidth=min(geometry.size.width,max(2,CGFloat(span)*pixelsPerFrame))
                let x=min(geometry.size.width-selectionWidth,CGFloat(start)*pixelsPerFrame)
                RoundedRectangle(cornerRadius:3).strokeBorder(.yellow,lineWidth:2)
                    .frame(width:selectionWidth,height:44).offset(x:x)
                    .allowsHitTesting(false)
            }
        }.frame(height:44)
    }

    private func sourceTime(_ frame:Int) -> CMTime {
        CMTime(value:Int64(frame),timescale:30)
    }

    private func showStart() {
        guard let player else{return}
        player.pause()
        player.currentItem?.forwardPlaybackEndTime=sourceTime(start+span)
        player.seek(to:sourceTime(start),toleranceBefore:.zero,toleranceAfter:.zero)
    }

    private func playSelection() {
        guard let player else{return}
        let chosenStart=start
        player.pause()
        player.currentItem?.forwardPlaybackEndTime=sourceTime(chosenStart+span)
        player.seek(to:sourceTime(chosenStart),toleranceBefore:.zero,toleranceAfter:.zero) { finished in
            Task { @MainActor in
                guard finished,start==chosenStart,self.player === player else{return}
                player.playImmediately(atRate:Float(rate))
            }
        }
    }
}
