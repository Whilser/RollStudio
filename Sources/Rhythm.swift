import Foundation

enum Rhythm {
    static func waveform(_ url:URL,seconds:Int) throws -> [Double] {
        let pcm=try Engine.ff(["-i",url.path,"-t","\(seconds)","-vn","-ac","1","-ar","1000","-f","s16le","pipe:1"])
        return try pcm.withUnsafeBytes { buffer in
            let samples=buffer.bindMemory(to:Int16.self)
            guard !samples.isEmpty else {throw Failure("В файле нет звука")}
            let strideSize=max(1,(samples.count+511)/512)
            let peaks=stride(from:0,to:samples.count,by:strideSize).map { start in
                samples[start..<min(start+strideSize,samples.count)].map {abs(Int($0))}.max() ?? 0
            }
            let maximum=Double(max(1,peaks.max() ?? 1))
            return peaks.map { Double($0)/maximum }
        }
    }

    // Per-frame attack envelope in three bands, followed by a tempo/phase search.
    // Keeping candidate beats in output frames avoids accumulating rounding error.
    static func grid(_ url:URL,start:Double,seconds:Int) throws -> [Int] {
        let pcm = try Engine.ff(["-ss","\(start)","-i",url.path,"-t","\(seconds)","-vn","-ac","1","-ar","12000","-f","s16le","pipe:1"])
        let signal:[Double] = pcm.withUnsafeBytes { buffer in
            let samples = buffer.bindMemory(to:Int16.self)
            var bass=0.0, mid=0.0, prior=[0.0,0.0,0.0], envelope=[Double]()
            for start in stride(from:0,to:samples.count,by:400) {
                var power=[0.0,0.0,0.0]
                for sample in samples[start..<min(start+400,samples.count)] {
                    let x=Double(sample)/32768
                    bass += 0.065*(x-bass); mid += 0.53*(x-mid)
                    power[0] += bass*bass; power[1] += (mid-bass)*(mid-bass); power[2] += (x-mid)*(x-mid)
                }
                var flux=0.0
                for k in 0..<3 {
                    let level=log1p(100*power[k])
                    flux += max(0,level-prior[k])*(k==0 ? 1.5:1)
                    prior[k]=level
                }
                envelope.append(flux)
            }
            return envelope
        }
        guard signal.count >= 2 else {throw Failure("У музыки нет звука в выбранном диапазоне")}
        guard signal.count >= 60, (signal.max() ?? 0)>0.01 else {return []}
        var period=15.0, phase=0.0, best = -Double.infinity
        // Fit fractional frame periods (72–179 BPM). Score the full excerpt on a regular grid.
        for bpm in 72...179 {
            let step=1800/Double(bpm)
            for origin in 0..<Int(ceil(step)) {
                var t=Double(origin), score=0.0, count=0
                while Int(t.rounded())<signal.count {
                    let i=Int(t.rounded())
                    score += max(signal[i],0.65*max(signal[max(0,i-1)],signal[min(signal.count-1,i+1)]))
                    count+=1;t+=step
                }
                let mean=score/Double(max(1,count))
                if mean>best {best=mean;phase=Double(origin);period=step}
            }
        }
        var grid=[Int](), t=phase
        let radius=max(2,Int(period/5))
        while t<Double(signal.count) {
            let beat=Int(t.rounded()), lo=max(0,beat-radius), hi=min(signal.count-1,beat+radius)
            if lo<=hi {
                func weight(_ i:Int)->Double { signal[i]/(1+0.20*abs(Double(i)-t)) }
                let peak=(lo...hi).max(by:{weight($0)<weight($1)}) ?? beat
                grid.append(weight(peak)>0.12 ? peak:beat)
            }
            t+=period
        }
        return grid
    }
}
