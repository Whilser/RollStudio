import Foundation

func media(_ name:String, frames:Int) -> Media {
    Media(url:URL(fileURLWithPath:"/tmp/\(name).mov"),frames:frames,audio:false,date:Date(),displayWidth:1920,displayHeight:1080)
}
let a=media("a",frames:90), b=media("b",frames:300), c=media("c",frames:300)
var p=Project()
assert(p.seconds == 120)
p.videos=[a,b,c]
p.shots=[Shot(source:a.id,offset:30,frames:60),Shot(source:b.id,frames:90),Shot(source:c.id,frames:30)]
let total=p.frames
let excluded=Engine.deleteShot(1,from:&p)!
assert(p.frames == total && p.shots.count == 2 && p.shots[0].frames == 150)
assert(abs(Engine.speed(p.shots[0])-0.4)<0.000001)
assert(p.shots[0].offset == 30 && p.shots[1].source == c.id)
p.seconds=1
let rebuilt=try Engine.generate(p,excludedSources:[excluded])
assert(rebuilt.shots.allSatisfy{$0.source != b.id})
p.shots=[Shot(source:b.id,frames:30),Shot(source:c.id,frames:30)]
Engine.deleteShot(0,from:&p)
assert(p.frames == 60 && p.shots[0].source == c.id && Engine.speed(p.shots[0]) == 1)
Engine.deleteShot(0,from:&p)
assert(p.shots.isEmpty)
p.shots=[Shot(kind:.title,frames:30),Shot(source:b.id,frames:60)]
Engine.deleteShot(1,from:&p)
assert(p.frames == 90 && p.shots[0].kind == .title)
p.shots=[Shot(source:b.id,frames:30),Shot(source:c.id,frames:60)]
Engine.deleteShot(1,from:&p)
assert(p.frames == 90 && Engine.speed(p.shots[0]) == 1)
p.videos=[b];p.shots=[]
do {
    _=try Engine.generate(p,excludedSources:[excluded])
    fatalError("Excluded source reused")
} catch is Failure {}
print("PASS: deletion timing, slow motion, first/last/title plans, session exclusions, default duration")
