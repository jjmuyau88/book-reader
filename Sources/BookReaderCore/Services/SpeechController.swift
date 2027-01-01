import AVFoundation
import Foundation
import PDFKit
#if os(iOS)
import MediaPlayer
#endif

public enum SpeechPlaybackState: Equatable, Sendable {
    case stopped
    case playing
    case paused
}

public struct SpeechRateMapper: Sendable {
    public static let minMultiplier: Double = 0.5
    public static let maxMultiplier: Double = 2.5
    public static let defaultMultiplier: Double = 1.0
    public static let presets: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5]

    public static func clampMultiplier(_ multiplier: Double) -> Double {
        min(max(multiplier, minMultiplier), maxMultiplier)
    }

    /// Maps a user-facing reading speed multiplier (0.5x–2.5x) onto AVSpeechUtterance's
    /// non-linear rate scale where 0.5 is normal speaking speed and 1.0 is maximum speed.
    public static func utteranceRate(
        forMultiplier multiplier: Double,
        defaultRate: Float = AVSpeechUtteranceDefaultSpeechRate,
        minRate: Float = AVSpeechUtteranceMinimumSpeechRate,
        maxRate: Float = AVSpeechUtteranceMaximumSpeechRate
    ) -> Float {
        let clamped = clampMultiplier(multiplier)
        let target: Double
        if clamped <= 1.0 {
            let lowRate = max(Double(minRate), Double(defaultRate) * 0.5)
            let progress = (clamped - minMultiplier) / (1.0 - minMultiplier)
            target = lowRate + (Double(defaultRate) - lowRate) * progress
        } else {
            let highRate = Double(defaultRate) + (Double(maxRate) - Double(defaultRate)) * 0.72
            let progress = (clamped - 1.0) / (maxMultiplier - 1.0)
            target = Double(defaultRate) + (highRate - Double(defaultRate)) * progress
        }
        return Float(min(max(target, Double(minRate)), Double(maxRate)))
    }

    public static func formattedMultiplier(_ multiplier: Double) -> String {
        let clamped = clampMultiplier(multiplier)
        let hundredths = Int((clamped * 100).rounded())
        if hundredths % 10 == 0 {
            return String(format: "%.1fx", clamped)
        }
        return String(format: "%.2fx", clamped)
    }
}

public struct VoiceOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let displayName: String
    public let language: String
    public let languageDisplayName: String
    public let qualityRank: Int
    public let qualityLabel: String?
    public let isNaturalOrNeural: Bool
    public let isNovelty: Bool

    public init(voice: AVSpeechSynthesisVoice, locale: Locale = .current) {
        self.id = voice.identifier
        self.name = voice.name
        self.language = voice.language
        self.languageDisplayName = locale.localizedString(forIdentifier: voice.language) ?? voice.language

        let lowerID = voice.identifier.lowercased()
        let isPersonal = voice.voiceTraits.contains(.isPersonalVoice)
        let isNoveltyVoice = voice.voiceTraits.contains(.isNoveltyVoice)
            || lowerID.contains(".eloquence.")
            || lowerID.contains("speech.synthesis.voice.")
        let isSiriNatural = lowerID.contains("siri") && lowerID.contains("natural")
        let isSiri = lowerID.contains("siri")
        let isCompact = lowerID.contains("compact")

        self.isNovelty = isNoveltyVoice

        // Provide a clear human-friendly label for Siri Natural voices whose system name is "Voice 1".
        if isSiri {
            let suffix = voice.identifier.split(separator: ".").last.map(String.init)
            if let suffix, !suffix.isEmpty, suffix.lowercased() != voice.name.lowercased(),
               voice.name.lowercased().hasPrefix("voice") {
                self.displayName = isSiriNatural ? "Siri Natural (\(suffix))" : "Siri (\(suffix))"
            } else if !voice.name.lowercased().contains("siri") {
                self.displayName = isSiriNatural ? "Siri Natural — \(voice.name)" : "Siri — \(voice.name)"
            } else {
                self.displayName = voice.name
            }
        } else {
            self.displayName = voice.name
        }

        if isPersonal {
            self.qualityRank = 6
            self.qualityLabel = "Personal"
            self.isNaturalOrNeural = true
        } else if isSiriNatural {
            self.qualityRank = 5
            self.qualityLabel = "Neural"
            self.isNaturalOrNeural = true
        } else if voice.quality == .premium {
            self.qualityRank = 4
            self.qualityLabel = "Premium"
            self.isNaturalOrNeural = true
        } else if isSiri || voice.quality == .enhanced {
            self.qualityRank = 3
            self.qualityLabel = isSiri ? "Siri" : "Enhanced"
            self.isNaturalOrNeural = true
        } else if isNoveltyVoice {
            self.qualityRank = 0
            self.qualityLabel = nil
            self.isNaturalOrNeural = false
        } else if !isCompact {
            self.qualityRank = 2
            self.qualityLabel = nil
            self.isNaturalOrNeural = false
        } else {
            self.qualityRank = 1
            self.qualityLabel = nil
            self.isNaturalOrNeural = false
        }
    }

    public var isCurrentLanguage: Bool {
        let preferredLang = Locale.current.language.languageCode?.identifier ?? "en"
        return language.lowercased().hasPrefix(preferredLang.lowercased())
    }
}

@MainActor
public final class SpeechController: NSObject, ObservableObject {
    @Published public private(set) var playbackState: SpeechPlaybackState = .stopped
    @Published public private(set) var currentSentence: SpeechSentence?
    @Published public private(set) var currentWordRangeInSentence: NSRange?
    @Published public private(set) var currentWordRangeInPage: NSRange?
    @Published public private(set) var currentPageIndex: Int = 0
    @Published public private(set) var currentSentenceIndexInPage: Int = 0
    @Published public private(set) var totalSentencesInCurrentPage: Int = 0
    @Published public private(set) var availableVoices: [VoiceOption] = []
    @Published public private(set) var previewingVoiceIdentifier: String?
    @Published public var statusMessage: String?

    @Published public var rateMultiplier: Double {
        didSet {
            let clamped = SpeechRateMapper.clampMultiplier(rateMultiplier)
            if clamped != rateMultiplier {
                rateMultiplier = clamped
                return
            }
            userDefaults.set(clamped, forKey: Keys.rateMultiplier)
        }
    }

    @Published public var selectedVoiceIdentifier: String? {
        didSet {
            userDefaults.set(selectedVoiceIdentifier, forKey: Keys.voiceIdentifier)
        }
    }

    public var onPageChangeRequested: ((Int) -> Void)?
    public var onPositionChanged: ((Int, Int) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private let previewSynthesizer = AVSpeechSynthesizer()
    private let userDefaults: UserDefaults
    private var document: PDFDocument?
    private var currentBookTitle: String = "Book Reader"
    private var pageSentenceCache: [Int: [SpeechSentence]] = [:]
    private var generation: UInt64 = 0
    private var activeUtteranceGeneration: UInt64 = 0
    private var utteranceGenerations: [ObjectIdentifier: UInt64] = [:]
    #if os(iOS)
    private var wasPlayingBeforeInterruption = false
    #endif

    private enum Keys {
        static let rateMultiplier = "BookReader.speechRateMultiplier"
        static let voiceIdentifier = "BookReader.selectedVoiceIdentifier"
    }

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        let savedRate = userDefaults.double(forKey: Keys.rateMultiplier)
        self.rateMultiplier = savedRate > 0
            ? SpeechRateMapper.clampMultiplier(savedRate)
            : SpeechRateMapper.defaultMultiplier

        self.selectedVoiceIdentifier = userDefaults.string(forKey: Keys.voiceIdentifier)

        super.init()
        synthesizer.delegate = self
        previewSynthesizer.delegate = self
        reloadVoices()
        #if os(iOS)
        configureRemoteCommands()
        observeAudioInterruptions()
        #endif
    }

    public var isPlaying: Bool {
        playbackState == .playing
    }

    public var isActive: Bool {
        playbackState != .stopped
    }

    public var selectedVoiceOption: VoiceOption? {
        guard let selectedVoiceIdentifier else { return nil }
        return availableVoices.first { $0.id == selectedVoiceIdentifier }
    }

    public func reloadVoices() {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .map { VoiceOption(voice: $0) }
            .sorted { lhs, rhs in
                if lhs.isCurrentLanguage != rhs.isCurrentLanguage {
                    return lhs.isCurrentLanguage && !rhs.isCurrentLanguage
                }
                if lhs.qualityRank != rhs.qualityRank {
                    return lhs.qualityRank > rhs.qualityRank
                }
                if lhs.languageDisplayName != rhs.languageDisplayName {
                    return lhs.languageDisplayName < rhs.languageDisplayName
                }
                return lhs.name < rhs.name
            }

        availableVoices = voices

        if let saved = selectedVoiceIdentifier,
           !voices.contains(where: { $0.id == saved }) {
            selectedVoiceIdentifier = nil
        }

        if selectedVoiceIdentifier == nil {
            selectedVoiceIdentifier = voices.first(where: { $0.isCurrentLanguage && !$0.isNovelty })?.id
                ?? voices.first(where: { !$0.isNovelty })?.id
                ?? voices.first?.id
        }
    }

    public func previewVoice(identifier: String) {
        if previewingVoiceIdentifier == identifier && previewSynthesizer.isSpeaking {
            stopPreview()
            return
        }

        stopPreview()
        configureAudioSessionIfNeeded()

        let sample = "Reading books aloud feels calm and effortless when the voice sounds natural."
        let utterance = AVSpeechUtterance(string: sample)
        utterance.rate = SpeechRateMapper.utteranceRate(forMultiplier: rateMultiplier)
        utterance.prefersAssistiveTechnologySettings = false
        if let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            utterance.voice = voice
        }

        previewingVoiceIdentifier = identifier
        previewSynthesizer.speak(utterance)
    }

    public func stopPreview() {
        if previewSynthesizer.isSpeaking || previewSynthesizer.isPaused {
            previewSynthesizer.stopSpeaking(at: .immediate)
        }
        previewingVoiceIdentifier = nil
    }

    public func sentencesForPage(_ pageIndex: Int) -> [SpeechSentence] {
        sentences(forPage: pageIndex)
    }

    public func play(fromPage pageIndex: Int, utf16Offset: Int) {
        guard let document, document.pageCount > 0 else { return }
        let clampedPage = max(0, min(pageIndex, document.pageCount - 1))
        let pageSentences = sentences(forPage: clampedPage)
        let targetSentenceIndex = PDFTextExtractor.sentenceIndex(in: pageSentences, forUTF16Offset: utf16Offset) ?? 0
        play(fromPage: clampedPage, startingSentenceIndex: targetSentenceIndex)
    }

    public func loadDocument(
        _ document: PDFDocument?,
        bookTitle: String? = nil,
        initialPageIndex: Int = 0,
        initialSentenceIndex: Int = 0
    ) {
        stop()
        self.document = document
        if let bookTitle, !bookTitle.isEmpty {
            self.currentBookTitle = bookTitle
        } else {
            self.currentBookTitle = "Book Reader"
        }
        self.pageSentenceCache.removeAll()
        self.statusMessage = nil
        self.currentPageIndex = max(0, initialPageIndex)
        self.currentSentenceIndexInPage = max(0, initialSentenceIndex)
        if let document, initialPageIndex >= 0, initialPageIndex < document.pageCount {
            self.totalSentencesInCurrentPage = sentences(forPage: initialPageIndex).count
        } else {
            self.totalSentencesInCurrentPage = 0
        }
    }

    public func togglePlayPause(currentPageIndex pageIndex: Int) {
        switch playbackState {
        case .playing:
            pause()
        case .paused:
            resume()
        case .stopped:
            let startSentence = (pageIndex == currentPageIndex) ? currentSentenceIndexInPage : 0
            play(fromPage: pageIndex, startingSentenceIndex: startSentence)
        }
    }

    public func play(fromPage pageIndex: Int, startingSentenceIndex: Int = 0) {
        guard let document, document.pageCount > 0 else { return }
        statusMessage = nil
        configureAudioSessionIfNeeded()

        let clampedPage = max(0, min(pageIndex, document.pageCount - 1))
        guard let target = findNextSpeakablePosition(startingAtPage: clampedPage, sentenceIndex: max(0, startingSentenceIndex)) else {
            stop()
            statusMessage = "No selectable text found from page \(clampedPage + 1) onward."
            return
        }

        speakSentence(atPage: target.pageIndex, sentenceIndex: target.sentenceIndex)
    }

    public func pause() {
        guard playbackState == .playing else { return }
        if synthesizer.pauseSpeaking(at: .immediate) {
            playbackState = .paused
        } else {
            // Fallback for environments where pauseSpeaking returns false: stop and preserve position.
            cancelActiveUtterance()
            playbackState = .paused
        }
        updateNowPlayingInfo()
    }

    public func resume() {
        guard playbackState == .paused else { return }
        configureAudioSessionIfNeeded()
        if synthesizer.isPaused, synthesizer.continueSpeaking() {
            playbackState = .playing
            updateNowPlayingInfo()
        } else {
            speakSentence(atPage: currentPageIndex, sentenceIndex: currentSentenceIndexInPage)
        }
    }

    public func stop() {
        cancelActiveUtterance()
        stopPreview()
        playbackState = .stopped
        currentSentence = nil
        currentWordRangeInSentence = nil
        currentWordRangeInPage = nil
        updateNowPlayingInfo()
    }

    public func nextSentence() {
        guard let document, document.pageCount > 0 else { return }
        let pageSentences = sentences(forPage: currentPageIndex)
        if currentSentenceIndexInPage + 1 < pageSentences.count {
            speakSentence(atPage: currentPageIndex, sentenceIndex: currentSentenceIndexInPage + 1)
        } else if let next = findNextSpeakablePosition(startingAtPage: currentPageIndex + 1, sentenceIndex: 0) {
            speakSentence(atPage: next.pageIndex, sentenceIndex: next.sentenceIndex)
        } else {
            stop()
        }
    }

    public func previousSentence() {
        guard let document, document.pageCount > 0 else { return }
        if currentSentenceIndexInPage > 0 {
            speakSentence(atPage: currentPageIndex, sentenceIndex: currentSentenceIndexInPage - 1)
            return
        }

        var page = currentPageIndex - 1
        while page >= 0 {
            let pageSentences = sentences(forPage: page)
            if !pageSentences.isEmpty {
                speakSentence(atPage: page, sentenceIndex: pageSentences.count - 1)
                return
            }
            page -= 1
        }
    }

    public func setRateMultiplier(_ newMultiplier: Double) {
        let clamped = SpeechRateMapper.clampMultiplier(newMultiplier)
        guard abs(clamped - rateMultiplier) > 0.001 else { return }
        rateMultiplier = clamped

        // Restart the current sentence immediately so speed changes take effect in real time.
        if playbackState == .playing {
            speakSentence(atPage: currentPageIndex, sentenceIndex: currentSentenceIndexInPage)
        }
    }

    public func setVoice(identifier: String?) {
        guard selectedVoiceIdentifier != identifier else { return }
        selectedVoiceIdentifier = identifier

        if playbackState == .playing {
            speakSentence(atPage: currentPageIndex, sentenceIndex: currentSentenceIndexInPage)
        }
    }

    public func syncToManualPageChange(_ pageIndex: Int) {
        guard playbackState == .stopped else { return }
        currentPageIndex = max(0, pageIndex)
        currentSentenceIndexInPage = 0
        totalSentencesInCurrentPage = sentences(forPage: currentPageIndex).count
    }

    private func sentences(forPage pageIndex: Int) -> [SpeechSentence] {
        if let cached = pageSentenceCache[pageIndex] {
            return cached
        }
        guard let page = document?.page(at: pageIndex) else { return [] }
        let extracted = PDFTextExtractor.extractSentences(from: page, pageIndex: pageIndex)
        pageSentenceCache[pageIndex] = extracted
        return extracted
    }

    private func findNextSpeakablePosition(startingAtPage startPage: Int, sentenceIndex: Int) -> (pageIndex: Int, sentenceIndex: Int)? {
        guard let document else { return nil }
        var page = max(0, startPage)
        var index = max(0, sentenceIndex)

        while page < document.pageCount {
            let pageSentences = sentences(forPage: page)
            if index < pageSentences.count {
                return (page, index)
            }
            page += 1
            index = 0
        }
        return nil
    }

    private func speakSentence(atPage pageIndex: Int, sentenceIndex: Int) {
        let pageSentences = sentences(forPage: pageIndex)
        guard sentenceIndex >= 0, sentenceIndex < pageSentences.count else {
            if let next = findNextSpeakablePosition(startingAtPage: pageIndex + 1, sentenceIndex: 0) {
                speakSentence(atPage: next.pageIndex, sentenceIndex: next.sentenceIndex)
            } else {
                stop()
            }
            return
        }

        cancelActiveUtterance()
        stopPreview()

        let sentence = pageSentences[sentenceIndex]
        let pageChanged = (currentPageIndex != pageIndex)

        currentPageIndex = pageIndex
        currentSentenceIndexInPage = sentenceIndex
        totalSentencesInCurrentPage = pageSentences.count
        currentSentence = sentence
        currentWordRangeInSentence = nil
        currentWordRangeInPage = nil
        playbackState = .playing
        statusMessage = nil

        if pageChanged {
            onPageChangeRequested?(pageIndex)
        }
        onPositionChanged?(pageIndex, sentenceIndex)

        generation &+= 1
        activeUtteranceGeneration = generation

        let utterance = AVSpeechUtterance(string: sentence.spokenText)
        utterance.rate = SpeechRateMapper.utteranceRate(forMultiplier: rateMultiplier)
        utterance.postUtteranceDelay = sentence.isParagraphEnd ? 0.22 : 0.05
        utterance.prefersAssistiveTechnologySettings = false
        if let voiceID = selectedVoiceIdentifier,
           let voice = AVSpeechSynthesisVoice(identifier: voiceID) {
            utterance.voice = voice
        }

        utteranceGenerations[ObjectIdentifier(utterance)] = activeUtteranceGeneration
        synthesizer.speak(utterance)
        updateNowPlayingInfo()
    }

    private func cancelActiveUtterance() {
        generation &+= 1
        activeUtteranceGeneration = generation
        utteranceGenerations.removeAll()
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func configureAudioSessionIfNeeded() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            // Avoid .duckOthers/.mixWithOthers so iOS registers Book Reader as the Lock Screen Now Playing app.
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            try session.setActive(true)
        } catch {
            statusMessage = "Audio session warning: \(error.localizedDescription)"
        }
        #endif
    }

    private func updateNowPlayingInfo() {
        #if os(iOS)
        let center = MPNowPlayingInfoCenter.default()
        if playbackState == .stopped {
            center.nowPlayingInfo = nil
            return
        }
        let pageCount = document?.pageCount ?? 0
        let pageText = pageCount > 0 ? "Page \(currentPageIndex + 1) of \(pageCount)" : "Page \(currentPageIndex + 1)"
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: currentBookTitle,
            MPMediaItemPropertyArtist: "\(pageText) · Book Reader",
            MPNowPlayingInfoPropertyPlaybackRate: playbackState == .playing ? rateMultiplier : 0.0
        ]
        #endif
    }

    #if os(iOS)
    private func configureRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.playbackState == .paused {
                    self.resume()
                } else if self.playbackState == .stopped {
                    self.play(fromPage: self.currentPageIndex, startingSentenceIndex: self.currentSentenceIndexInPage)
                }
            }
            return .success
        }
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pause()
            }
            return .success
        }
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.togglePlayPause(currentPageIndex: self.currentPageIndex)
            }
            return .success
        }
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.nextSentence()
            }
            return .success
        }
        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.previousSentence()
            }
            return .success
        }
    }

    private func observeAudioInterruptions() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
                return
            }
            let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = (self.playbackState == .playing)
                    if self.wasPlayingBeforeInterruption {
                        self.pause()
                    }
                case .ended:
                    if self.wasPlayingBeforeInterruption, options.contains(.shouldResume) {
                        self.resume()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        }
    }
    #endif

    private func handleWillSpeak(range: NSRange, utteranceID: ObjectIdentifier) {
        guard utteranceGenerations[utteranceID] == activeUtteranceGeneration,
              let sentence = currentSentence else {
            return
        }
        currentWordRangeInSentence = range
        currentWordRangeInPage = sentence.pageRange(forSpokenRange: range)
    }

    private func handleDidFinish(utteranceID: ObjectIdentifier) {
        guard utteranceGenerations.removeValue(forKey: utteranceID) == activeUtteranceGeneration,
              playbackState == .playing else {
            return
        }

        let pageSentences = sentences(forPage: currentPageIndex)
        if currentSentenceIndexInPage + 1 < pageSentences.count {
            speakSentence(atPage: currentPageIndex, sentenceIndex: currentSentenceIndexInPage + 1)
        } else if let next = findNextSpeakablePosition(startingAtPage: currentPageIndex + 1, sentenceIndex: 0) {
            speakSentence(atPage: next.pageIndex, sentenceIndex: next.sentenceIndex)
        } else {
            stop()
        }
    }

    private func handleDidCancel(utteranceID: ObjectIdentifier) {
        utteranceGenerations.removeValue(forKey: utteranceID)
    }
}

extension SpeechController: AVSpeechSynthesizerDelegate {
    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        let synthID = ObjectIdentifier(synthesizer)
        Task { @MainActor [weak self] in
            guard let self, ObjectIdentifier(self.synthesizer) == synthID else { return }
            self.handleWillSpeak(range: characterRange, utteranceID: utteranceID)
        }
    }

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        let synthID = ObjectIdentifier(synthesizer)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if ObjectIdentifier(self.previewSynthesizer) == synthID {
                self.previewingVoiceIdentifier = nil
                return
            }
            self.handleDidFinish(utteranceID: utteranceID)
        }
    }

    nonisolated public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        let synthID = ObjectIdentifier(synthesizer)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if ObjectIdentifier(self.previewSynthesizer) == synthID {
                self.previewingVoiceIdentifier = nil
                return
            }
            self.handleDidCancel(utteranceID: utteranceID)
        }
    }
}
