import SwiftUI

struct RollCutHandle: View {
    let frame: Int
    let leftFrames: Int
    let rightFrames: Int?
    let leading: Bool
    let limits: ClosedRange<Int>
    let marks: [Int]
    let commit: (Int)->Void
    @GestureState private var drag: CGFloat?

    var body: some View {
        Rectangle()
            .fill(.clear)
            .overlay {
                Capsule()
                    .fill(drag == nil ? Color.secondary : Color.yellow)
                    .frame(width:3,height:drag == nil ? 24 : 44)
                    .offset(x:drag.map {position(for:adjustment(for:$0))} ?? 0)
                    .allowsHitTesting(false)
            }
            .frame(width:12,height:44)
            .contentShape(Rectangle())
            .overlay(alignment:.top) {
                if let drag {
                    let delta=adjustment(for:drag)
                    Text(dragLabel(delta))
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal,6).padding(.vertical,3)
                        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:4))
                        .fixedSize()
                        .offset(x:position(for:delta),y:-18)
                        .allowsHitTesting(false)
                }
            }
            .gesture(DragGesture(minimumDistance:2,coordinateSpace:.global)
                .updating($drag) { value,state,_ in state=value.translation.width }
                .onEnded { commit(adjustment(for:$0.translation.width)) })
            .help(rightFrames == nil ? "Перетащите, чтобы изменить конец фильма" : "Перетащите склейку между кадрами")
            .accessibilityLabel(leading ? "Левая граница кадра" : "Правая граница кадра")
            .accessibilityValue(timecode(frame))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: if limits.contains(1) {commit(1)}
                case .decrement: if limits.contains(-1) {commit(-1)}
                @unknown default: break
                }
            }
    }

    private func dragLabel(_ delta:Int) -> String {
        let left=timecode(leftFrames+delta)
        return rightFrames.map {"\(left) · \(timecode($0-delta))"} ?? left
    }

    private func pointsPerFrame(toLeft:Bool) -> CGFloat {
        guard let frames=toLeft ? leftFrames : rightFrames else{return 0.95}
        return max(72,min(360,Double(frames)*0.95))/Double(frames)
    }

    private func position(for delta:Int) -> CGFloat {
        CGFloat(delta)*pointsPerFrame(toLeft:delta<0)
    }

    private func adjustment(for distance:CGFloat) -> Int {
        let raw=Int((distance/pointsPerFrame(toLeft:distance<0)).rounded())
        let shift=min(limits.upperBound,max(limits.lowerBound,raw))
        guard shift != 0 else{return 0}
        let target=position(for:shift)
        let nearby=marks.lazy.map{$0-frame}.filter{$0 != 0 && limits.contains($0)}
        if let mark=nearby.min(by:{abs(position(for:$0)-target)<abs(position(for:$1)-target)}),
           abs(position(for:mark)-target)<=8 {
            return mark
        }
        return shift
    }
}
