import Foundation

extension Engine {
    /// Each asset carries the retiming, title and colour effects for one editable cut.
    static func writeXML(_ p: Project, parts: URL, to dest: URL) throws {
        let staging = dest.deletingLastPathComponent().appendingPathComponent(".roll-\(UUID().uuidString)")
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:staging)}
        func time(_ frames:Int)->String {"\(frames)/30s"}
        func element(_ tag:String,_ attrs:[String:String])->XMLElement {
            let e=XMLElement(name:tag)
            for (key,value) in attrs {e.addAttribute(XMLNode.attribute(withName:key,stringValue:value) as! XMLNode)}
            return e
        }
        func volume(_ value:Double)->XMLElement {
            element("adjust-volume",["amount":String(format:"%.2fdB",20*log10(max(0.000001,value)))])
        }
        let root=element("fcpxml",["version":"1.10"]), resources=element("resources",[:])
        root.addChild(resources)
        let (width,height) = p.dimensions(longEdge:p.width)
        resources.addChild(element("format",["id":"r1","width":"\(width)","height":"\(height)","frameDuration":"1/30s","colorSpace":"1-1-1 (Rec. 709)"]))
        let library=element("library",[:]), event=element("event",["name":"RollStudio"]), project=element("project",["name":"Фильм"])
        let sequence=element("sequence",["format":"r1","duration":time(p.frames),"tcStart":"0s","tcFormat":"NDF","audioLayout":"stereo","audioRate":"48k"])
        let spine=element("spine",[:])
        root.addChild(library);library.addChild(event);event.addChild(project);project.addChild(sequence);sequence.addChild(spine)
        func asset(_ name:String,_ id:String,_ frames:Int,video:Bool) {
            var attrs=["id":id,"name":name,"start":"0s","duration":time(frames),"hasAudio":"1","audioSources":"1","audioChannels":"2","audioRate":"48000"]
            if video {attrs["hasVideo"]="1";attrs["format"]="r1"}
            let def=element("asset",attrs)
            def.addChild(element("media-rep",["kind":"original-media","src":dest.appendingPathComponent(name).absoluteString]))
            resources.addChild(def)
        }
        var musicClip:XMLElement?
        if let music=p.music {
            let file="Music.m4a"
            _ = try ff(["-ss","\(p.musicStart)","-i",music.path,"-vn","-af","aresample=48000,apad,\(audioEdges(p.frames))","-ac","2","-t",sec(p.frames),"-c:a","aac","-b:a","192k",staging.appendingPathComponent(file).path])
            asset(file,"r2",p.frames,video:false)
            musicClip=element("asset-clip",["ref":"r2","lane":"-1","offset":"0s","start":"0s","duration":time(p.frames),"name":music.lastPathComponent])
            musicClip?.addChild(volume(p.musicVolume))
        }
        var cursor=0
        for (i,s) in p.shots.enumerated() {
            try Task.checkCancellation()
            let file=String(format:"part%05d.mov",i), id="r\(i+3)"
            try fm.copyItem(at:parts.appendingPathComponent(file),to:staging.appendingPathComponent(file))
            asset(file,id,s.frames,video:true)
            let clip=element("asset-clip",["ref":id,"offset":time(cursor),"start":"0s","duration":time(s.frames),"name":s.kind.rawValue+" "+String(i+1)])
            clip.addChild(volume(p.liveVolume))
            if i==0,let musicClip {clip.addChild(musicClip)}
            spine.addChild(clip);cursor += s.frames
        }
        let doc=XMLDocument(rootElement:root)
        doc.version="1.0";doc.characterEncoding="UTF-8"
        let dtd=XMLDTD();dtd.name="fcpxml";doc.dtd=dtd
        try doc.xmlData(options:.nodePrettyPrint).write(to:staging.appendingPathComponent("Film.fcpxml"))
        try fm.moveItem(at:staging,to:dest)
    }
}
