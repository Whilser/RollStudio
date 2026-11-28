import SwiftUI

struct RollCutHandle: View {
    let frame: Int
    let pointsPerFrame: CGFloat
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
                    .offset(x:drag.map {CGFloat(adjustment(for:$0))*pointsPerFrame} ?? 0)
                    .allowsHitTesting(false)
            }
            .frame(width:12,height:44)
            .contentShape(Rectangle())
            .overlay(alignment:.top) {
                if let drag {
                    let delta=adjustment(for:drag)
                    Text(timecode(frame+delta))
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal,6).padding(.vertical,3)
                        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:4))
                        .fixedSize()
                        .offset(x:CGFloat(delta)*pointsPerFrame,y:-18)
                        .allowsHitTesting(false)
                }
            }
            .gesture(DragGesture(minimumDistance:2,coordinateSpace:.global)
                .updating($drag) { value,state,_ in state=value.translation.width }
                .onEnded { commit(adjustment(for:$0.translation.width)) })
            .help("Перетащите склейку между кадрами")
            .accessibilityLabel("Положение склейки")
            .accessibilityValue(timecode(frame))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: if limits.contains(1) {commit(1)}
                case .decrement: if limits.contains(-1) {commit(-1)}
                @unknown default: break
                }
            }
    }

    private func adjustment(for distance:CGFloat) -> Int {
        let raw=Int((distance/pointsPerFrame).rounded())
        let target=frame+min(limits.upperBound,max(limits.lowerBound,raw))
        if let mark=marks.lazy.filter({limits.contains($0-frame)}).min(by:{abs($0-target)<abs($1-target)}),
           abs(CGFloat(mark-target)*pointsPerFrame)<=8 {
            return mark-frame
        }
        return target-frame
    }
}
