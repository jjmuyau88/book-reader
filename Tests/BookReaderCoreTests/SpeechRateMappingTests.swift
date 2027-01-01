import AVFoundation
import Testing
@testable import BookReaderCore

@Suite("Speech Rate Mapping")
struct SpeechRateMappingTests {

    @Test("1.0x multiplier maps to AVSpeechUtteranceDefaultSpeechRate")
    func defaultMultiplierMapsToDefaultRate() {
        let rate = SpeechRateMapper.utteranceRate(forMultiplier: 1.0)
        #expect(abs(rate - AVSpeechUtteranceDefaultSpeechRate) < 0.001)
    }

    @Test("Utterance rate increases monotonically across 0.5x to 2.5x")
    func rateIncreasesMonotonically() {
        let multipliers = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5]
        let rates = multipliers.map { SpeechRateMapper.utteranceRate(forMultiplier: $0) }

        for index in 1..<rates.count {
            #expect(rates[index] > rates[index - 1])
        }

        #expect(rates.first! >= AVSpeechUtteranceMinimumSpeechRate)
        #expect(rates.last! <= AVSpeechUtteranceMaximumSpeechRate)
    }

    @Test("Out-of-bounds multipliers are clamped safely")
    func clampingProtectsOutOfBounds() {
        #expect(SpeechRateMapper.clampMultiplier(0.1) == SpeechRateMapper.minMultiplier)
        #expect(SpeechRateMapper.clampMultiplier(5.0) == SpeechRateMapper.maxMultiplier)

        let low = SpeechRateMapper.utteranceRate(forMultiplier: 0.1)
        let minExpected = SpeechRateMapper.utteranceRate(forMultiplier: SpeechRateMapper.minMultiplier)
        #expect(abs(low - minExpected) < 0.0001)

        let high = SpeechRateMapper.utteranceRate(forMultiplier: 5.0)
        let maxExpected = SpeechRateMapper.utteranceRate(forMultiplier: SpeechRateMapper.maxMultiplier)
        #expect(abs(high - maxExpected) < 0.0001)
    }

    @Test("Formats speed labels clearly")
    func formattedMultiplierLabels() {
        #expect(SpeechRateMapper.formattedMultiplier(1.0) == "1.0x")
        #expect(SpeechRateMapper.formattedMultiplier(1.25) == "1.25x")
        #expect(SpeechRateMapper.formattedMultiplier(0.75) == "0.75x")
        #expect(SpeechRateMapper.formattedMultiplier(1.5) == "1.5x")
        #expect(SpeechRateMapper.formattedMultiplier(2.0) == "2.0x")
    }
}
