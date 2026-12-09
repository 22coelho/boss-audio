import Foundation

func expect(_ condition: Bool, _ message: String) {
    if !condition {
        FileHandle.standardError.write("FAIL: \(message)\n".data(using: .utf8)!)
        exit(1)
    }
    print("PASS: \(message)")
}

func close(_ a: Float, _ b: Float) -> Bool {
    abs(a - b) < 1e-6
}

func render(_ input: [Float], gain: Float) -> [Float] {
    var output = [Float](repeating: 0, count: input.count)
    input.withUnsafeBufferPointer { inputBuffer in
        output.withUnsafeMutableBufferPointer { outputBuffer in
            SpikeDSP.applyGain(
                inputBuffer.baseAddress!,
                outputBuffer.baseAddress!,
                frameCount: input.count,
                gain: gain
            )
        }
    }
    return output
}

let signal: [Float] = [0.5, -0.25, 1.5, -1.5]

let unity = render(signal, gain: 1.0)
expect(
    close(unity[0], 0.5) && close(unity[1], -0.25) && close(unity[2], 1.0) && close(unity[3], -1.0),
    "unity gain passes the signal through and clips to full scale"
)

let half = render(signal, gain: 0.5)
expect(
    close(half[0], 0.25) && close(half[1], -0.125) && close(half[2], 0.75) && close(half[3], -0.75),
    "half gain scales every sample and still clips"
)

let muted = render(signal, gain: 0.0)
expect(muted.allSatisfy { $0 == 0 }, "zero gain produces silence")

let louder = render([1.5, -1.5], gain: 1.0)
expect(louder == [1.0, -1.0], "out-of-range samples clamp instead of wrapping")

print("DSP tests passed")
