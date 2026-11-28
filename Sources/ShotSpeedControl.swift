import SwiftUI

private typealias SpeedState<Value> = State<Value>

struct ShotSpeedControl: View {
    let shot: Shot
    let media: Media
    let available: Bool
    let apply: (Double)->Void

    @SpeedState private var input: String
    @SpeedState private var hasDraft = false
    private let presets: [Double]=[0.25,0.5,0.75,1,1.25,1.5,2,3,4]

    init(shot:Shot,media:Media,available:Bool,apply:@escaping (Double)->Void) {
        self.shot=shot
        self.media=media
        self.available=available
        self.apply=apply
        let rate=Engine.playback(shot,available:Engine.sourceFramesLeft(shot,media:media)).rate
        _input=State(initialValue:Self.format(rate))
    }

    private var motion: (rate:Double,hold:Int) {
        Engine.playback(shot,available:Engine.sourceFramesLeft(shot,media:media))
    }

    private var requested: Double? {
        let text=input.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")
        guard let value=Double(text),Engine.selectableSpeeds.contains(value) else{return nil}
        return value
    }

    var body: some View {
        let rate=requested
        let length=rate.flatMap {Engine.speedChangeLength(shot,media:media,rate:$0)}
        let edited=hasDraft
        let changed=rate.map {abs($0-motion.rate)>0.000001} ?? false
        let canApply=available && length != nil && ((edited && changed) || motion.hold>0)
        let notice: String? = if edited && rate==nil {
            "Введите скорость от 0,01× до 4×"
        } else if edited && length==nil && available {
            "Мало исходника для выбранной скорости"
        } else if edited,let length,length<shot.frames {
            "Длина кадра станет \(timecode(length))"
        } else if motion.rate==0 {
            "Стоп-кадр"
        } else {
            nil
        }

        ViewThatFits(in:.horizontal) {
            speedRow(compact:false,rate:rate,canApply:canApply,notice:notice)
            speedRow(compact:true,rate:rate,canApply:canApply,notice:notice)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .disabled(!available)
        .onChange(of:motion.rate) { _,rate in
            input=Self.format(rate)
            hasDraft=false
        }
    }

    private func speedRow(compact:Bool,rate:Double?,canApply:Bool,notice:String?) -> some View {
        HStack(spacing:4) {
            if compact {
                Image(systemName:"hare.fill")
                    .help("Скорость кадра")
                    .accessibilityLabel("Скорость кадра")
            } else {
                Text("Скорость")
            }
            TextField("Скорость",text:Binding(get:{input},set:setDraft))
                .labelsHidden()
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width:48)
                .onSubmit {
                    if canApply,let rate {commit(rate)}
                }
            Group {
                if let notice {
                    Image(systemName:"exclamationmark.circle")
                        .foregroundStyle(.orange)
                        .help(notice)
                        .accessibilityLabel(notice)
                } else {
                    Text("×").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }.frame(width:13)
            Menu {
                ForEach(presets,id:\.self) { value in
                    Button(Self.format(value)+"×"){setDraft(Self.format(value))}
                }
            } label:{Image(systemName:"chevron.down")}
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Готовые значения скорости")
                .accessibilityLabel("Готовые значения скорости")
            Button("1×"){setDraft(Self.format(1))}
                .controlSize(.small)
                .help("Выбрать обычную скорость")
                .accessibilityLabel("Выбрать обычную скорость")
            Button("Применить") {
                if let rate {commit(rate)}
            }
            .controlSize(.small)
            .disabled(!canApply)
            .help(notice ?? "Применить скорость")
        }.fixedSize(horizontal:true,vertical:false)
    }

    private func setDraft(_ text:String) {
        input=text
        hasDraft=true
    }

    private func commit(_ rate:Double) {
        input=Self.format(rate)
        hasDraft=false
        apply(rate)
    }

    private static func format(_ rate:Double) -> String {
        rate.formatted(.number.precision(.fractionLength(2)))
    }
}
