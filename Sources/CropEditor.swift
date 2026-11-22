import SwiftUI
import AVFoundation

struct CropEditor: View {
    let media:Media
    @Binding var shot:Shot
    private typealias LocalState<T> = State<T>
    @LocalState private var frame:NSImage?
    var body: some View {
        VStack(alignment:.leading) {
            Text("Ракурс 9:16").font(.caption)
            GeometryReader { g in
                let w=g.size.width, h=g.size.height
                let aspect=CGFloat(media.displayWidth ?? 16)/CGFloat(max(1,media.displayHeight ?? 9))
                let fitW=min(w,h*aspect), fitH=fitW/aspect
                let cw=min(fitW,fitH*9/16), ch=cw*16/9
                let dx=(w-fitW)/2, dy=(h-fitH)/2
                let cx=dx+cw/2+(fitW-cw)*(shot.cropX ?? 0.5)
                let cy=dy+ch/2+(fitH-ch)*(shot.cropY ?? 0.5)
                ZStack {
                    Color.black
                    if let frame { Image(nsImage:frame).resizable().frame(width:fitW,height:fitH) }
                    Rectangle().strokeBorder(.yellow,lineWidth:2).frame(width:cw,height:ch).position(x:cx,y:cy)
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { value in
                    if fitW-cw>0.5 { shot.cropX=max(0,min(1,(value.location.x-dx-cw/2)/(fitW-cw))) }
                    if fitH-ch>0.5 { shot.cropY=max(0,min(1,(value.location.y-dy-ch/2)/(fitH-ch))) }
                })
            }.frame(height:125)
            HStack {
                Text("Перетащите рамку").font(.caption).foregroundStyle(.secondary)
                Spacer();Button("По центру"){shot.cropX=nil;shot.cropY=nil}.controlSize(.small)
            }
        }.task(id:"\(media.url.path)#\(shot.offset)") {
            frame=nil
            let generator=AVAssetImageGenerator(asset:AVURLAsset(url:media.url))
            generator.appliesPreferredTrackTransform=true;generator.maximumSize=CGSize(width:600,height:400)
            let time=CMTime(value:Int64(shot.offset),timescale:30)
            if let pic=try? await generator.image(at:time),!Task.isCancelled {frame=NSImage(cgImage:pic.image,size:.zero)}
        }
    }
}
