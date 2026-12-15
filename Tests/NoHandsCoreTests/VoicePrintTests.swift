import Testing
import Foundation
@testable import NoHandsCore

// NH-220: the voice print is untrusted when read back: anything off is no print (verification off), never a lockout.

private func axis(_ i: Int, _ length: Float = 1) -> [Float] {
    var v = [Float](repeating: 0, count: VoicePrint.dimension)
    v[i] = length
    return v
}

@Test func voicePrintIsTheMeanAndScoresByCosine() throws {
    let print = try #require(VoicePrint(embeddings: [axis(0, 3), axis(1, 0.5)]))   // each scaled to unit length first
    #expect(abs(print.vector[0] - print.vector[1]) < 1e-6 && abs(print.vector[0] - 0.7071) < 1e-3)
    #expect(abs(print.score(axis(0))! - 0.7071) < 1e-3 && abs(print.score(axis(2))!) < 1e-6)
    #expect(print.score([1, 2]) == nil && VoicePrint(embeddings: []) == nil && VoicePrint(embeddings: [axis(0, 0)]) == nil)
    let back = try #require(VoicePrint.decode(print.encoded()))
    #expect(back.phrases == 2 && back.score(print.vector)! > 0.99999)
}

@Test func voicePrintDecodeTable() {
    func json(version: Int = 1, model: String = "campplus-v2", phrases: Int = 5, vector: [String]? = nil) -> Data {
        let v = vector ?? axis(3).map { "\($0)" }
        return Data(#"{"version":\#(version),"model":"\#(model)","phrases":\#(phrases),"vector":[\#(v.joined(separator: ","))]}"#.utf8)
    }
    var long = axis(3).map { "\($0)" }; long[3] = "1.5"
    let table: [(String, Data?, Bool)] = [
        ("valid", json(), true), ("missing", nil, false), ("junk", Data("{".utf8), false),
        ("version", json(version: 2), false), ("model", json(model: "other"), false),
        ("no phrases", json(phrases: 0), false), ("too many phrases", json(phrases: 101), false),
        ("short vector", json(vector: ["1"]), false), ("not unit length", json(vector: long), false),
        ("huge", Data(repeating: 32, count: 70_000) + json(), false),
    ]
    for (name, data, valid) in table {
        #expect((VoicePrint.decode(data) != nil) == valid, "\(name)")
    }
}

@Test func speechSpanMeasuresLoudAudio() {
    let clip = [Float](repeating: 0, count: 8_000) + [Float](repeating: 0.2, count: 16_000) + [Float](repeating: 0, count: 8_000)
    #expect(abs(SpeechSpan.voicedSeconds(clip) - 1.0) < 0.03)
    #expect(SpeechSpan.trimmed(clip).count == 16_000 + 3_200)
    #expect(SpeechSpan.trimmed([Float](repeating: 0.001, count: 16_000)).isEmpty)
}
