import Foundation
import SoundAnalysis
import AVFoundation

enum MusicDucking {
    private static let attack = 0.18
    private static let release = 0.4

    static func speech(in audio:URL) throws -> [Range<Double>] {
        let request=try SNClassifySoundRequest(classifierIdentifier:.version1)
        request.windowDuration=CMTime(value:9,timescale:10)
        let labels=Set(request.knownClassifications.filter {
            $0 == "speech" || $0.hasSuffix("_speech") || $0 == "conversation" || $0 == "narration"
        })
        guard !labels.isEmpty else {throw Failure("Системный анализатор речи недоступен")}
        let observer=SpeechObserver(labels:labels)
        let analyzer=try SNAudioFileAnalyzer(url:audio)
        try analyzer.add(request,withObserver:observer)
        analyzer.analyze()
        try Task.checkCancellation()
        return try observer.results()
    }

    static func volumeFilter(musicVolume:Double,speech:[Range<Double>]) -> String {
        guard !speech.isEmpty else{return "volume=\(musicVolume)"}
        var regions:[Range<Double>]=[]
        for span in speech.sorted(by:{$0.lowerBound<$1.lowerBound}) {
            if let last=regions.last, span.lowerBound-last.upperBound <= attack+release {
                regions[regions.count-1]=last.lowerBound..<max(last.upperBound,span.upperBound)
            } else {
                regions.append(span)
            }
        }
        let ramps=regions.map { span in
            let start=span.lowerBound-attack
            let end=span.upperBound+release
            return "max(0,min(1,min((t-(\(start)))/\(attack),(\(end)-t)/\(release))))"
        }
        return "volume='\(musicVolume)*(1-0.74*(\(ramps.joined(separator:"+"))))':eval=frame"
    }
}

private final class SpeechObserver: NSObject, SNResultsObserving {
    private let labels: Set<String>
    private let lock=NSLock()
    private var spans:[Range<Double>]=[]
    private var failure: Error?

    init(labels:Set<String>) {self.labels=labels}

    func request(_ request:SNRequest,didProduce result:SNResult) {
        guard let result=result as? SNClassificationResult,
              result.classifications.contains(where:{labels.contains($0.identifier) && $0.confidence>=0.4})
        else{return}
        let start=result.timeRange.start.seconds, end=result.timeRange.end.seconds
        guard start.isFinite,end.isFinite,end>start else{return}
        lock.lock()
        spans.append(start..<end)
        lock.unlock()
    }

    func request(_ request:SNRequest,didFailWithError error:Error) {
        lock.lock()
        failure=error
        lock.unlock()
    }

    func requestDidComplete(_ request:SNRequest) {}

    func results() throws -> [Range<Double>] {
        lock.lock()
        defer {lock.unlock()}
        if let failure {throw failure}
        return spans
    }
}
