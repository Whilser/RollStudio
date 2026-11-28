import SwiftUI

/// Draw the two perforated edges behind the editing cards so the holes
/// scroll with the footage and the card widths still match the music track.
struct FilmStrip: View {
    static let edgeHeight: CGFloat = 13

    var body: some View {
        Canvas { context, size in
            let edge = Self.edgeHeight
            let bounds = CGRect(origin:.zero,size:size)
            context.fill(Path(bounds),with:.color(Color(red:0.12,green:0.09,blue:0.07)))
            var rails=Path()
            rails.addRect(CGRect(x:0,y:0,width:size.width,height:edge))
            rails.addRect(CGRect(x:0,y:size.height-edge,width:size.width,height:edge))
            context.fill(rails,with:.color(Color(red:0.26,green:0.19,blue:0.14)))

            let pitch:CGFloat=16, width:CGFloat=9, height:CGFloat=6
            let count=max(0,Int((size.width+pitch-width)/pitch))
            let span=CGFloat(max(0,count-1))*pitch+width
            let first=max(0,(size.width-span)/2)
            var holes=Path()
            for index in 0..<count {
                let x=first+CGFloat(index)*pitch
                for y in [(edge-height)/2,size.height-(edge+height)/2] {
                    holes.addRoundedRect(in:CGRect(x:x,y:y,width:width,height:height),
                                         cornerSize:CGSize(width:1.5,height:1.5))
                }
            }
            context.fill(holes,with:.color(Color(red:0.06,green:0.06,blue:0.05)))
            context.stroke(holes,with:.color(Color(red:0.61,green:0.44,blue:0.29).opacity(0.68)),lineWidth:0.75)

            var seams=Path()
            for y in [edge-0.5,size.height-edge+0.5] {
                seams.move(to:CGPoint(x:0,y:y))
                seams.addLine(to:CGPoint(x:size.width,y:y))
            }
            context.stroke(seams,with:.color(Color(red:0.70,green:0.50,blue:0.31).opacity(0.46)),lineWidth:1)
            context.stroke(Path(bounds.insetBy(dx:0.5,dy:0.5)),
                           with:.color(Color(red:0.70,green:0.50,blue:0.31).opacity(0.32)),lineWidth:1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
