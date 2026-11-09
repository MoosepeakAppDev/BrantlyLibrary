import SwiftUI
import PDFKit
import Observation
@preconcurrency import AVFAudio
#if canImport(FoundationModels)
import FoundationModels
#endif

struct PDFTextPage: Sendable, Equatable {
    let number: Int
    let text: String
}

enum PDFGrounding {
    static func relevantPages(for question: String, in pages: [PDFTextPage], limit: Int = 5) -> [PDFTextPage] {
        let terms = tokens(in: question)
        guard !terms.isEmpty else { return Array(pages.prefix(limit)) }
        var scored: [(page: PDFTextPage, score: Int)] = []
        for page in pages {
            var counts: [String: Int] = [:]
            for word in tokens(in: page.text) { counts[word, default: 0] += 1 }
            var score = 0
            for term in terms { score += counts[term, default: 0] }
            if score > 0 { scored.append((page, score)) }
        }
        scored.sort {
            $0.score == $1.score ? $0.page.number < $1.page.number : $0.score > $1.score
        }
        return scored.prefix(limit).map(\.page)
    }

    static func chunks(from pages: [PDFTextPage], maximumCharacters: Int = 6_000) -> [String] {
        var result: [String] = []
        var current = ""
        for page in pages {
            let pageText = "[Page \(page.number)]\n\(page.text)"
            if !current.isEmpty && current.count + pageText.count > maximumCharacters {
                result.append(current)
                current = ""
            }
            if pageText.count > maximumCharacters {
                let pieces = pageText.splitEvery(maximumCharacters)
                result.append(contentsOf: pieces.dropLast())
                current = pieces.last ?? ""
            } else {
                current += current.isEmpty ? pageText : "\n\n\(pageText)"
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func tokens(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }
    }
}

private extension String {
    func splitEvery(_ length: Int) -> [String] {
        var pieces: [String] = []
        var start = startIndex
        while start < endIndex {
            let end = index(start, offsetBy: length, limitedBy: endIndex) ?? endIndex
            pieces.append(String(self[start..<end]))
            start = end
        }
        return pieces
    }
}

@MainActor @Observable
final class SpeechReader: NSObject, @preconcurrency AVSpeechSynthesizerDelegate {
    struct VoiceOption: Identifiable, Equatable {
        let id: String
        let name: String
        let language: String
        let quality: AVSpeechSynthesisVoiceQuality

        var qualityName: String {
            switch quality {
            case .premium: "Premium"
            case .enhanced: "Enhanced"
            default: "Standard"
            }
        }

        var label: String { "\(name) — \(language) (\(qualityName))" }
    }

    private enum DefaultsKey {
        static let voice = "readerSpeechVoice"
        static let rate = "readerSpeechRate"
        static let pitch = "readerSpeechPitch"
        static let volume = "readerSpeechVolume"
    }

    private let synthesizer = AVSpeechSynthesizer()
    let voices: [VoiceOption]
    var isSpeaking = false
    var isPaused = false
    var selectedVoiceIdentifier: String {
        didSet { UserDefaults.standard.set(selectedVoiceIdentifier, forKey: DefaultsKey.voice) }
    }
    var rate: Double {
        didSet { UserDefaults.standard.set(rate, forKey: DefaultsKey.rate) }
    }
    var pitch: Double {
        didSet { UserDefaults.standard.set(pitch, forKey: DefaultsKey.pitch) }
    }
    var volume: Double {
        didSet { UserDefaults.standard.set(volume, forKey: DefaultsKey.volume) }
    }

    override init() {
        let englishVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("en") }
        let sortedVoices = englishVoices.sorted {
            if $0.quality.rawValue != $1.quality.rawValue {
                return $0.quality.rawValue > $1.quality.rawValue
            }
            if $0.language != $1.language {
                return $0.language.localizedStandardCompare($1.language) == .orderedAscending
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        voices = sortedVoices.map {
            VoiceOption(
                id: $0.identifier,
                name: $0.name,
                language: Locale.current.localizedString(forIdentifier: $0.language) ?? $0.language,
                quality: $0.quality
            )
        }

        let defaults = UserDefaults.standard
        let savedVoice = defaults.string(forKey: DefaultsKey.voice)
            .flatMap { identifier in englishVoices.first { $0.identifier == identifier } }
        let bestQuality = sortedVoices.first?.quality.rawValue ?? AVSpeechSynthesisVoiceQuality.default.rawValue
        let preferredVoice = savedVoice.flatMap { voice in
            voice.quality.rawValue >= bestQuality ? voice : nil
        }
        selectedVoiceIdentifier = preferredVoice?.identifier
            ?? sortedVoices.first?.identifier
            ?? ""
        rate = defaults.object(forKey: DefaultsKey.rate) == nil ? 0.5 : defaults.double(forKey: DefaultsKey.rate)
        pitch = defaults.object(forKey: DefaultsKey.pitch) == nil ? 1.0 : defaults.double(forKey: DefaultsKey.pitch)
        volume = defaults.object(forKey: DefaultsKey.volume) == nil ? 1.0 : defaults.double(forKey: DefaultsKey.volume)
        super.init()
        synthesizer.delegate = self
    }

    var selectedVoiceDescription: String {
        voices.first { $0.id == selectedVoiceIdentifier }?.label ?? "System voice"
    }

    var hasHighQualityVoices: Bool {
        voices.contains { $0.quality == .enhanced || $0.quality == .premium }
    }

    func speak(_ text: String) {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = Float(rate)
        utterance.pitchMultiplier = Float(pitch)
        utterance.volume = Float(volume)
        utterance.voice = AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier)
            ?? AVSpeechSynthesisVoice(language: Locale.current.language.languageCode?.identifier)
        synthesizer.speak(utterance)
        isSpeaking = true
        isPaused = false
    }

    func togglePause() {
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
            isPaused = false
        } else if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
            isPaused = true
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
        isPaused = false
    }

    func previewVoice() {
        speak("This is a preview of your reading voice. You can adjust its speed, pitch, and volume.")
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        isSpeaking = false
        isPaused = false
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        isSpeaking = false
        isPaused = false
    }
}

@MainActor @Observable
final class AIReadingModel {
    let speech = SpeechReader()
    var summary = ""
    var answer = ""
    var question = ""
    var isWorking = false
    var errorMessage: String?

    var availabilityMessage: String? {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(let reason):
                return "Local AI is unavailable: \(String(describing: reason).readableIdentifier)."
            }
        }
#endif
        return "Summaries and questions require macOS 26 and an Apple Intelligence-capable Mac. Read aloud is still available."
    }

    func summarize(_ text: String, label: String) async {
        await perform {
            self.summary = try await LocalLanguageModel.respond(
                instructions: "Summarize source text accurately and concisely. Do not add facts that are absent from it.",
                prompt: "Create a useful summary of this \(label):\n\n\(String(text.prefix(12_000)))"
            )
        }
    }

    func summarizeDocument(_ pages: [PDFTextPage]) async {
        await perform {
            let chunks = Array(PDFGrounding.chunks(from: pages).prefix(20))
            guard !chunks.isEmpty else { throw AIReadingError.noText }
            var partials: [String] = []
            for (index, chunk) in chunks.enumerated() {
                let partial = try await LocalLanguageModel.respond(
                    instructions: "Summarize only the supplied source. Preserve important arguments and page references.",
                    prompt: "Summarize section \(index + 1) of \(chunks.count):\n\n\(chunk)"
                )
                partials.append(partial)
            }
            self.summary = try await LocalLanguageModel.respond(
                instructions: "Combine section summaries into one accurate, organized document overview. Retain page references.",
                prompt: partials.joined(separator: "\n\n")
            )
            if PDFGrounding.chunks(from: pages).count > chunks.count {
                self.summary += "\n\nNote: This overview covers the first \(chunks.count) text sections of this unusually long document."
            }
        }
    }

    func ask(_ pages: [PDFTextPage]) async {
        let askedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !askedQuestion.isEmpty else { return }
        await perform {
            let sources = PDFGrounding.relevantPages(for: askedQuestion, in: pages)
            guard !sources.isEmpty else { throw AIReadingError.noRelevantPages }
            let context = sources.map { "[Page \($0.number)]\n\($0.text.prefix(5_000))" }.joined(separator: "\n\n")
            self.answer = try await LocalLanguageModel.respond(
                instructions: "Answer only from the supplied PDF excerpts. Cite supporting pages as (p. N). If the excerpts do not answer the question, say so.",
                prompt: "Question: \(askedQuestion)\n\nPDF excerpts:\n\(context)"
            )
        }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard availabilityMessage == nil else {
            errorMessage = availabilityMessage
            return
        }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do { try await operation() } catch { errorMessage = error.localizedDescription }
    }
}

private enum AIReadingError: LocalizedError {
    case noText, noRelevantPages, modelUnavailable
    var errorDescription: String? {
        switch self {
        case .noText: "No readable text was found in this PDF."
        case .noRelevantPages: "No pages matching that question were found. Try broader wording."
        case .modelUnavailable: "The on-device language model is unavailable."
        }
    }
}

private enum LocalLanguageModel {
    static func respond(instructions: String, prompt: String) async throws -> String {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.isAvailable else { throw AIReadingError.modelUnavailable }
            let session = LanguageModelSession(instructions: instructions)
            return try await session.respond(to: prompt).content
        }
#endif
        throw AIReadingError.modelUnavailable
    }
}

private extension String {
    var readableIdentifier: String {
        replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
    }
}

struct AIReadingPanel: View {
    @Bindable var session: PDFReaderSession
    let title: String
    @State private var model = AIReadingModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("AI Reading and Review", systemImage: "sparkles").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Close", systemImage: "xmark") { session.showAIReading = false }.labelStyle(.iconOnly)
                }
                Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                ReadAloudSection(session: session, speech: model.speech)
                Divider()
                SummarySection(session: session, model: model)
                Divider()
                QuestionSection(session: session, model: model)
                if let message = model.errorMessage ?? model.availabilityMessage {
                    Label(message, systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .background(.background)
        .onDisappear { model.speech.stop() }
    }
}

private struct ReadAloudSection: View {
    @Bindable var session: PDFReaderSession
    @Bindable var speech: SpeechReader
    @State private var showVoiceSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Read aloud").font(.headline)
            Text(session.hasSelection ? "Ready to read the selected text." : "Select text, or read the current page.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(speech.isSpeaking ? "Restart" : "Read", systemImage: "speaker.wave.2") {
                    if let text = session.selectedText ?? session.currentPageText, !text.isEmpty { speech.speak(text) }
                }
                .disabled(session.selectedText == nil && (session.currentPageText?.isEmpty ?? true))
                Button(speech.isPaused ? "Resume" : "Pause", systemImage: speech.isPaused ? "play.fill" : "pause.fill") { speech.togglePause() }
                    .disabled(!speech.isSpeaking)
                Button("Stop", systemImage: "stop.fill") { speech.stop() }.disabled(!speech.isSpeaking)
            }
            Button {
                showVoiceSettings.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: showVoiceSettings ? "chevron.down" : "chevron.right")
                        .font(.body.weight(.bold))
                        .frame(width: 14)
                    Label("Voice settings", systemImage: "waveform")
                        .font(.callout.weight(.semibold))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

            if showVoiceSettings {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Voice", selection: $speech.selectedVoiceIdentifier) {
                        ForEach(speech.voices) { voice in
                            Text(voice.label).tag(voice.id)
                        }
                    }
                    .pickerStyle(.menu)

                    if !speech.hasHighQualityVoices {
                        VoiceDownloadHelpView()
                    }

                    SpeechSettingSlider(title: "Speed", value: $speech.rate, range: 0.35...0.65, displayValue: String(format: "%.1fx", speech.rate / 0.5))
                    SpeechSettingSlider(title: "Pitch", value: $speech.pitch, range: 0.7...1.3, displayValue: String(format: "%.1f", speech.pitch))
                    SpeechSettingSlider(title: "Volume", value: $speech.volume, range: 0.2...1.0, displayValue: speech.volume.formatted(.percent.precision(.fractionLength(0))))

                    HStack {
                        Button("Preview voice", systemImage: "play.circle") { speech.previewVoice() }
                        Spacer()
                        Text("Enhanced and Premium voices sound most natural.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 10)
            }
        }
    }
}

private struct VoiceDownloadHelpView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("More natural voices are available", systemImage: "arrow.down.circle")
                .font(.callout.weight(.semibold))
            #if os(macOS)
            Text("Open System Settings, then choose Accessibility → Read & Speak → System Voice → Manage Voices. Download an English Enhanced or Premium voice, then reopen this app.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open System Settings", systemImage: "gear") {
                PlatformWorkspace.open(
                    URL(fileURLWithPath: "/System/Applications/System Settings.app")
                )
            }
            #else
            // iPadOS cannot link directly into Accessibility settings.
            Text("Open the Settings app, then choose Accessibility → Read & Speak (Spoken Content on earlier versions) → Voices. Download an English Enhanced or Premium voice, then reopen this app.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct SpeechSettingSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let displayValue: String

    var body: some View {
        HStack {
            Text(title).frame(width: 46, alignment: .leading)
            Slider(value: $value, in: range)
            Text(displayValue).monospacedDigit().frame(width: 38, alignment: .trailing)
        }
    }
}

private struct SummarySection: View {
    @Bindable var session: PDFReaderSession
    @Bindable var model: AIReadingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Summarize").font(.headline)
            HStack {
                Button("Selection") { Task { await model.summarize(session.selectedText ?? "", label: "selected passage") } }
                    .disabled(session.selectedText == nil || model.isWorking)
                Button("Page \(session.currentPageNumber ?? 0)") { Task { await model.summarize(session.currentPageText ?? "", label: "PDF page") } }
                    .disabled(session.currentPageText?.isEmpty ?? true || model.isWorking)
                Button("Document") { Task { await model.summarizeDocument(session.documentPages()) } }
                    .disabled(session.documentPages().isEmpty || model.isWorking)
            }
            if model.isWorking { ProgressView().controlSize(.small) }
            if !model.summary.isEmpty { Text(model.summary).textSelection(.enabled).font(.callout) }
        }
    }
}

private struct QuestionSection: View {
    @Bindable var session: PDFReaderSession
    @Bindable var model: AIReadingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask this PDF").font(.headline)
            TextField("Ask about an argument, person, or topic", text: $model.question, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.ask(session.documentPages()) } }
            Button("Ask", systemImage: "arrow.up.circle.fill") { Task { await model.ask(session.documentPages()) } }
                .disabled(model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isWorking)
            if !model.answer.isEmpty { Text(model.answer).textSelection(.enabled).font(.callout) }
        }
    }
}
