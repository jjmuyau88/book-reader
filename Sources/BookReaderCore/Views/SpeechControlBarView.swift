import SwiftUI
#if os(macOS)
import AppKit
#endif

public struct SpeechControlBarView: View {
    @ObservedObject public var speechController: SpeechController
    public let currentPageIndex: Int
    public let theme: ReadingTheme
    @Binding public var isPickingStartPoint: Bool
    public let selectedTextLocation: PDFTextSelectionLocation?

    @ViewState private var showingSpeedPopover = false
    @ViewState private var showingVoicePopover = false
    @ViewState private var showingStartPickerPopover = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var isCompactWidth: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    public init(
        speechController: SpeechController,
        currentPageIndex: Int,
        theme: ReadingTheme,
        isPickingStartPoint: Binding<Bool> = .constant(false),
        selectedTextLocation: PDFTextSelectionLocation? = nil
    ) {
        self.speechController = speechController
        self.currentPageIndex = currentPageIndex
        self.theme = theme
        self._isPickingStartPoint = isPickingStartPoint
        self.selectedTextLocation = selectedTextLocation
    }

    public var body: some View {
        VStack(spacing: 0) {
            if isPickingStartPoint {
                HStack(spacing: 10) {
                    Image(systemName: "hand.tap.fill")
                        .foregroundStyle(theme.accentColor)
                    #if os(macOS)
                    Text("Click any sentence on the PDF to start reading aloud from there (tip: you can also Option-Click or right-click anytime).")
                        .font(.caption)
                        .foregroundStyle(theme.primaryTextColor)
                    #else
                    Text("Tap any sentence on the PDF to start reading aloud from there.")
                        .font(.caption)
                        .foregroundStyle(theme.primaryTextColor)
                    #endif
                    Spacer()
                    Button("Cancel") {
                        isPickingStartPoint = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(theme.accentColor.opacity(0.12))
                Divider()
            } else if let sentence = speechController.currentSentence {
                liveCaptionStrip(sentence: sentence)
                Divider()
            } else if let status = speechController.statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(theme.accentColor)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(theme.secondaryTextColor)
                    Spacer()
                    Button {
                        speechController.statusMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }

            if isCompactWidth {
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        playbackControls
                        Spacer(minLength: 6)
                        if let selection = selectedTextLocation {
                            readSelectionButton(selection: selection)
                        }
                        startFromButton
                    }

                    HStack(spacing: 10) {
                        speedControls
                        Spacer(minLength: 6)
                        voiceButton
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 12) {
                    playbackControls

                    Divider()
                        .frame(height: 24)

                    startFromButton

                    if let selection = selectedTextLocation {
                        readSelectionButton(selection: selection)
                    }

                    Divider()
                        .frame(height: 24)

                    speedControls

                    Spacer(minLength: 8)

                    voiceButton
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .background(theme.chromeBackgroundColor)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func readSelectionButton(selection: PDFTextSelectionLocation) -> some View {
        Button {
            isPickingStartPoint = false
            speechController.play(fromPage: selection.pageIndex, utf16Offset: selection.utf16Offset)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "play.fill")
                    .font(.caption2)
                Text("Read Selection")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(theme.accentColor, in: Capsule())
            .foregroundStyle(Color.white)
        }
        .buttonStyle(.plain)
        .help("Start reading from: \"\(selection.previewText)\"")
    }

    private func liveCaptionStrip(sentence: SpeechSentence) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: speechController.isPlaying ? "waveform" : "pause.circle")
                .foregroundStyle(theme.accentColor)
                .font(.subheadline)

            Text(highlightedAttributedSentence(
                text: sentence.spokenText,
                wordRange: speechController.currentWordRangeInSentence
            ))
            .font(.subheadline)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)

            if speechController.totalSentencesInCurrentPage > 0 {
                Text("p.\(sentence.pageIndex + 1) · \(speechController.currentSentenceIndexInPage + 1)/\(speechController.totalSentencesInCurrentPage)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(theme.secondaryTextColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.secondaryTextColor.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var playbackControls: some View {
        HStack(spacing: 10) {
            Button {
                speechController.previousSentence()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.body)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.primaryTextColor)
            .disabled(!speechController.isActive)
            .help("Previous Sentence")

            Button {
                speechController.togglePlayPause(currentPageIndex: currentPageIndex)
            } label: {
                Image(systemName: speechController.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(theme.accentColor)
            }
            .buttonStyle(.plain)
            .help(speechController.isPlaying ? "Pause Reading Aloud" : "Read Aloud")

            Button {
                speechController.nextSentence()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.body)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.primaryTextColor)
            .disabled(!speechController.isActive)
            .help("Next Sentence")

            if speechController.isActive {
                Button {
                    speechController.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption)
                        .frame(width: 26, height: 26)
                        .background(theme.secondaryTextColor.opacity(0.15), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.primaryTextColor)
                .help("Stop Reading Aloud")
            }
        }
    }

    private var speedControls: some View {
        HStack(spacing: 8) {
            Button {
                speechController.setRateMultiplier(speechController.rateMultiplier - 0.1)
            } label: {
                Image(systemName: "minus.circle")
                    .font(.body)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.secondaryTextColor)
            .disabled(speechController.rateMultiplier <= SpeechRateMapper.minMultiplier + 0.001)
            .help("Decrease Reading Speed")

            Button {
                showingSpeedPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gauge.with.needle")
                        .font(.caption)
                    Text(SpeechRateMapper.formattedMultiplier(speechController.rateMultiplier))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(theme.accentColor.opacity(0.14), in: Capsule())
                .foregroundStyle(theme.accentColor)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingSpeedPopover, arrowEdge: .bottom) {
                SpeedPopoverView(
                    rateMultiplier: Binding(
                        get: { speechController.rateMultiplier },
                        set: { speechController.setRateMultiplier($0) }
                    )
                )
            }
            .help("Adjust Reading Speed")

            Button {
                speechController.setRateMultiplier(speechController.rateMultiplier + 0.1)
            } label: {
                Image(systemName: "plus.circle")
                    .font(.body)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.secondaryTextColor)
            .disabled(speechController.rateMultiplier >= SpeechRateMapper.maxMultiplier - 0.001)
            .help("Increase Reading Speed")
        }
    }

    private var startFromButton: some View {
        Button {
            showingStartPickerPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isPickingStartPoint ? "hand.tap.fill" : "text.cursor")
                    .font(.caption)
                Text("Start From")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isPickingStartPoint ? theme.accentColor.opacity(0.20) : theme.secondaryTextColor.opacity(0.12),
                in: Capsule()
            )
            .foregroundStyle(isPickingStartPoint ? theme.accentColor : theme.primaryTextColor)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingStartPickerPopover, arrowEdge: .bottom) {
            StartFromPopoverView(
                pageIndex: currentPageIndex,
                sentences: speechController.sentencesForPage(currentPageIndex),
                activeSentenceID: speechController.currentSentence?.id,
                selectedTextLocation: selectedTextLocation,
                isPickingStartPoint: $isPickingStartPoint,
                onSelectSentence: { sentence in
                    showingStartPickerPopover = false
                    isPickingStartPoint = false
                    speechController.play(fromPage: sentence.pageIndex, startingSentenceIndex: sentence.sentenceIndexInPage)
                },
                onReadFromTopOfPage: {
                    showingStartPickerPopover = false
                    isPickingStartPoint = false
                    speechController.play(fromPage: currentPageIndex, startingSentenceIndex: 0)
                },
                onReadFromSelection: { selection in
                    showingStartPickerPopover = false
                    isPickingStartPoint = false
                    speechController.play(fromPage: selection.pageIndex, utf16Offset: selection.utf16Offset)
                },
                onPickOnPage: {
                    showingStartPickerPopover = false
                    isPickingStartPoint = true
                }
            )
        }
        .help("Choose where to start reading aloud")
    }

    private var voiceButton: some View {
        Button {
            showingVoicePopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.wave.2.fill")
                    .font(.caption)
                Text(speechController.selectedVoiceOption?.displayName ?? "Voice")
                    .font(.subheadline)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.secondaryTextColor.opacity(0.12), in: Capsule())
            .foregroundStyle(theme.primaryTextColor)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingVoicePopover, arrowEdge: .bottom) {
            VoicePickerPopoverView(
                voices: speechController.availableVoices,
                selectedVoiceIdentifier: speechController.selectedVoiceIdentifier,
                previewingVoiceIdentifier: speechController.previewingVoiceIdentifier,
                onSelect: { voiceID in
                    speechController.stopPreview()
                    speechController.setVoice(identifier: voiceID)
                    showingVoicePopover = false
                },
                onPreview: { voiceID in
                    speechController.previewVoice(identifier: voiceID)
                },
                onRefreshVoices: {
                    speechController.reloadVoices()
                }
            )
        }
        .help("Choose Reading Voice")
    }

    private func highlightedAttributedSentence(text: String, wordRange: NSRange?) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.foregroundColor = theme.primaryTextColor

        guard let wordRange,
              wordRange.location >= 0,
              wordRange.length > 0,
              let swiftRange = Range(wordRange, in: text),
              let attrStart = AttributedString.Index(swiftRange.lowerBound, within: attributed),
              let attrEnd = AttributedString.Index(swiftRange.upperBound, within: attributed) else {
            return attributed
        }

        let range = attrStart..<attrEnd
        attributed[range].backgroundColor = theme.accentColor.opacity(0.28)
        attributed[range].foregroundColor = theme.primaryTextColor
        attributed[range].font = .subheadline.weight(.semibold)
        return attributed
    }
}

private struct SpeedPopoverView: View {
    @Binding var rateMultiplier: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Reading Speed")
                    .font(.headline)
                Spacer()
                Text(SpeechRateMapper.formattedMultiplier(rateMultiplier))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 4) {
                Slider(
                    value: $rateMultiplier,
                    in: SpeechRateMapper.minMultiplier...SpeechRateMapper.maxMultiplier,
                    step: 0.05
                )

                HStack {
                    Text("0.5x")
                    Spacer()
                    Text("1.0x")
                    Spacer()
                    Text("1.75x")
                    Spacer()
                    Text("2.5x")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(SpeechRateMapper.presets, id: \.self) { preset in
                    let isSelected = abs(rateMultiplier - preset) < 0.025
                    Button {
                        rateMultiplier = preset
                    } label: {
                        Text(SpeechRateMapper.formattedMultiplier(preset))
                            .font(.caption.monospacedDigit().weight(isSelected ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        #if os(macOS)
        .frame(width: 280)
        #else
        .frame(minWidth: 260, idealWidth: 300, maxWidth: .infinity)
        .presentationDetents([.fraction(0.35), .medium])
        #endif
    }
}

private struct StartFromPopoverView: View {
    let pageIndex: Int
    let sentences: [SpeechSentence]
    let activeSentenceID: String?
    let selectedTextLocation: PDFTextSelectionLocation?
    @Binding var isPickingStartPoint: Bool
    let onSelectSentence: (SpeechSentence) -> Void
    let onReadFromTopOfPage: () -> Void
    let onReadFromSelection: (PDFTextSelectionLocation) -> Void
    let onPickOnPage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start Reading From")
                .font(.headline)

            VStack(spacing: 6) {
                Button {
                    onPickOnPage()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.tap.fill")
                            .foregroundStyle(Color.accentColor)
                        #if os(macOS)
                        Text("Click a Sentence on the PDF")
                        #else
                        Text("Tap a Sentence on the PDF")
                        #endif
                        Spacer()
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let selection = selectedTextLocation {
                    Button {
                        onReadFromSelection(selection)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "text.quote")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Selected Text (Page \(selection.pageIndex + 1))")
                                    .font(.subheadline.weight(.medium))
                                Text("“\(selection.previewText)”")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    onReadFromTopOfPage()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.to.line")
                            .foregroundStyle(.secondary)
                        Text("Top of Page \(pageIndex + 1)")
                            .font(.subheadline)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider()

            Text("Sentences on Page \(pageIndex + 1)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if sentences.isEmpty {
                Text("No selectable text found on this page.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(sentences) { sentence in
                            let isCurrent = (sentence.id == activeSentenceID)
                            Button {
                                onSelectSentence(sentence)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(sentence.sentenceIndexInPage + 1).")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                                        .frame(width: 24, alignment: .trailing)

                                    Text(sentence.spokenText)
                                        .font(.caption)
                                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    Spacer(minLength: 4)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    isCurrent ? Color.accentColor.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 220)
            }
        }
        .padding(14)
        #if os(macOS)
        .frame(width: 340)
        #else
        .frame(minWidth: 280, idealWidth: 340, maxWidth: .infinity)
        .presentationDetents([.medium, .large])
        #endif
    }
}

private struct VoicePickerPopoverView: View {
    let voices: [VoiceOption]
    let selectedVoiceIdentifier: String?
    let previewingVoiceIdentifier: String?
    let onSelect: (String) -> Void
    let onPreview: (String) -> Void
    let onRefreshVoices: () -> Void

    @ViewState private var searchText = ""
    @ViewState private var showAllLanguages = false
    @ViewState private var showNoveltyVoices = false

    private var filteredVoices: [VoiceOption] {
        let langFiltered = showAllLanguages ? voices : voices.filter { $0.isCurrentLanguage }
        let langPool = langFiltered.isEmpty ? voices : langFiltered
        let humanPool = showNoveltyVoices ? langPool : langPool.filter { !$0.isNovelty }
        let pool = humanPool.isEmpty ? langPool : humanPool

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return pool }
        return pool.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
                || $0.name.localizedCaseInsensitiveContains(query)
                || $0.languageDisplayName.localizedCaseInsensitiveContains(query)
                || $0.language.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Reading Voice")
                    .font(.headline)
                Spacer()
                Button {
                    onRefreshVoices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Refresh Installed Voices")
            }

            HStack(spacing: 12) {
                Toggle("All Languages", isOn: $showAllLanguages)
                    .toggleStyle(.checkboxOrSwitch)
                    .font(.caption)
                Spacer()
                Toggle("Novelty", isOn: $showNoveltyVoices)
                    .toggleStyle(.checkboxOrSwitch)
                    .font(.caption)
            }

            TextField("Search voices…", text: $searchText)
                .textFieldStyle(.roundedBorder)

            if filteredVoices.isEmpty {
                ContentUnavailableView(
                    "No Matching Voices",
                    systemImage: "waveform.slash",
                    description: Text("Try enabling All Languages or clearing your search.")
                )
                .frame(height: 190)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filteredVoices) { voice in
                            let isSelected = (voice.id == selectedVoiceIdentifier)
                            let isPreviewing = (voice.id == previewingVoiceIdentifier)

                            HStack(spacing: 8) {
                                Button {
                                    onSelect(voice.id)
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(voice.displayName)
                                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)

                                                if let quality = voice.qualityLabel {
                                                    Text(quality)
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 1)
                                                        .background(
                                                            voice.isNaturalOrNeural
                                                                ? Color.accentColor.opacity(0.18)
                                                                : Color.secondary.opacity(0.15),
                                                            in: Capsule()
                                                        )
                                                        .foregroundStyle(voice.isNaturalOrNeural ? Color.accentColor : .secondary)
                                                }
                                            }
                                            Text(voice.languageDisplayName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }

                                        Spacer()

                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onPreview(voice.id)
                                } label: {
                                    Image(systemName: isPreviewing ? "stop.circle.fill" : "speaker.wave.2")
                                        .font(.caption)
                                        .foregroundStyle(isPreviewing ? Color.accentColor : .secondary)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .help(isPreviewing ? "Stop Preview" : "Preview Voice")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                    }
                }
                .frame(height: 240)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Label("Want more lifelike voices?", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                #if os(macOS)
                Text("Download free Apple Siri, Premium & Enhanced neural voices (e.g. Zoe, Ava, Siri Voices) in System Settings, then click Refresh.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Open Spoken Content Settings", systemImage: "gearshape")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                #else
                Text("Download free Apple Premium, Enhanced & Siri voices in Settings → Accessibility → Read & Speak (or Spoken Content) → Voices → [Language], tap a voice and tap the download icon, then tap Refresh.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                #endif
            }
        }
        .padding(14)
        #if os(macOS)
        .frame(width: 330)
        #else
        .frame(minWidth: 280, idealWidth: 340, maxWidth: .infinity)
        .presentationDetents([.medium, .large])
        #endif
    }
}

private extension ToggleStyle where Self == SwitchToggleStyle {
    static var checkboxOrSwitch: SwitchToggleStyle { .switch }
}
