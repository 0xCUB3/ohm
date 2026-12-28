import AVFoundation
import Foundation
import Speech
import Vision

/// Solves the image and audio parts of common verification challenges. The live
/// closures use Apple's Vision and Speech frameworks on device; tests replace
/// them with fakes so the prompt matching and tile selection stay deterministic.
struct VerificationSolver: Sendable {
    // MARK: - Static Variables

    static let live = VerificationSolver(
        classify: { data in await VerificationSolver.classify(data) },
        recognizeText: { data in await VerificationSolver.recognizeText(data) },
        transcribe: { data in await VerificationSolver.transcribe(data) }
    )

    private static let synonyms: [String: [String]] = [
        "traffic light": ["traffic light", "traffic signal", "stoplight", "signal"],
        "crosswalk": ["crosswalk", "pedestrian crossing", "zebra crossing", "crossing"],
        "bicycle": ["bicycle", "bike", "cyclist"],
        "bus": ["bus", "minibus", "school bus"],
        "car": ["car", "automobile", "sedan", "hatchback", "suv", "vehicle"],
        "motorcycle": ["motorcycle", "motorbike"],
        "fire hydrant": ["fire hydrant", "hydrant"],
        "parking meter": ["parking meter", "meter"],
        "stair": ["stair", "stairs", "staircase", "steps"],
        "chimney": ["chimney"],
        "tree": ["tree", "palm tree", "palm"],
        "bridge": ["bridge", "overpass", "viaduct"],
        "boat": ["boat", "ship", "sailboat", "vessel"],
        "flag": ["flag", "banner"],
        "taxi": ["taxi", "cab"],
        "mountain": ["mountain", "hill"],
        "river": ["river", "stream"],
        "street sign": ["street sign", "sign"],
        "traffic cone": ["traffic cone", "cone"],
        "umbrella": ["umbrella"],
        "bench": ["bench"],
        "bicycle rack": ["bicycle rack", "bike rack"],
        "parking garage": ["parking garage", "garage"],
        "traffic jam": ["traffic jam", "traffic"],
        "fire truck": ["fire truck", "fire engine"],
        "police car": ["police car", "police vehicle"],
        "tractor": ["tractor"],
        "truck": ["truck", "pickup"],
        "van": ["van"],
        "airplane": ["airplane", "aeroplane", "plane"],
        "bird": ["bird"],
        "cat": ["cat"],
        "dog": ["dog"],
        "duck": ["duck"],
        "fish": ["fish"],
        "horse": ["horse"],
        "sheep": ["sheep"],
        "cow": ["cow"],
        "bear": ["bear"],
        "elephant": ["elephant"],
        "giraffe": ["giraffe"],
        "zebra": ["zebra"],
        "lion": ["lion"],
        "tiger": ["tiger"],
        "monkey": ["monkey"],
        "rabbit": ["rabbit"],
        "squirrel": ["squirrel"],
        "pizza": ["pizza"],
        "sandwich": ["sandwich"],
        "burger": ["burger", "hamburger"],
        "cake": ["cake"],
        "coffee": ["coffee", "cup"],
        "bottle": ["bottle"],
        "chair": ["chair"],
        "table": ["table", "desk"],
        "lamp": ["lamp", "light"],
        "book": ["book"],
        "phone": ["phone", "telephone", "smartphone"],
        "computer": ["computer", "laptop"],
        "clock": ["clock"],
        "door": ["door"],
        "window": ["window"],
        "house": ["house", "building"],
        "fence": ["fence"],
        "wall": ["wall"],
        "road": ["road", "street", "highway"],
        "path": ["path", "sidewalk"],
        "flower": ["flower"],
        "leaf": ["leaf"],
        "fruit": ["fruit"],
        "hand": ["hand"],
        "person": ["person", "people", "human", "man", "woman"],
        "bicycle helmet": ["helmet"],
        "vehicle": ["vehicle", "car", "truck", "bus", "van", "motorcycle", "bicycle", "automobile"],
        "public transport": ["public transport", "bus", "train", "tram", "subway"],
        "traffic": ["traffic", "traffic light", "car", "bus", "truck", "traffic jam"],
        "street": ["street", "road", "sidewalk", "crosswalk", "sign", "traffic light"],
        "building": ["building", "house", "skyscraper", "tower", "church", "bridge"],
        "outdoor": ["outdoor", "sky", "tree", "road", "building", "mountain", "water"],
        "water": ["water", "river", "lake", "ocean", "boat", "ship"],
        "plant": ["plant", "tree", "flower", "leaf", "palm tree"],
        "food": ["food", "pizza", "burger", "sandwich", "cake", "fruit"],
        "animal": ["animal", "cat", "dog", "bird", "horse", "cow", "sheep", "elephant", "bear", "zebra", "giraffe"],
        "sign": ["sign", "street sign", "traffic sign"],
        "light": ["light", "traffic light", "streetlight", "lamp"],
    ]

    // MARK: - Variables

    let classify: @Sendable (Data) async -> [String: Double]
    let recognizeText: @Sendable (Data) async -> String?
    let transcribe: @Sendable (Data) async -> String?

    // MARK: - Actions - Solving

    /// Indices of `images` that show what `prompt` asks for, in ascending order.
    func tiles(matching prompt: String, images: [Data]) async -> [Int] {
        let targets = Self.targets(in: prompt)
        guard !targets.isEmpty, !images.isEmpty else { return [] }
        var variants = Set<String>()
        for target in targets { variants.formUnion(Self.variants(of: target)) }
        var scored: [(index: Int, score: Double)] = []
        for (index, image) in images.enumerated() {
            let labels = await classify(image)
            scored.append((index, Self.score(labels: labels, variants: variants)))
        }
        let best = scored.map(\.score).max() ?? 0
        guard best >= 0.12 else { return [] }
        let threshold = max(0.12, best * 0.45)
        return scored.filter { $0.score >= threshold }.map(\.index).sorted()
    }

    /// The text in an image CAPTCHA, or nil when none was recognized.
    func text(in image: Data) async -> String? {
        guard let text = await recognizeText(image) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The words spoken in an audio CAPTCHA, or nil when transcription failed.
    func words(in audio: Data) async -> String? {
        guard let text = await transcribe(audio) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Actions - Prompts

    static func targets(in prompt: String) -> [String] {
        var text = prompt.lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let patterns = [
            "(?:select|click|choose|pick|find).*?(?:containing|with|showing|that (?:contain|show|have)|of)\\s+(.+)",
            "which of these.*?(?:contains|has|shows)\\s+(.+)",
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
                let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                let range = Range(match.range(at: 1), in: text)
            {
                text = String(text[range])
                break
            }
        }
        text = text.replacingOccurrences(of: "^(?:a|an|the)\\s+", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "[?!.]+$", with: "", options: .regularExpression)
        let pieces = text.components(separatedBy: ",").flatMap { $0.components(separatedBy: " or ") }
            .flatMap { $0.components(separatedBy: " and ") }
        var seen = Set<String>()
        var targets: [String] = []
        for piece in pieces {
            let target = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "^(?:a|an|the)\\s+", with: "", options: .regularExpression)
            guard !target.isEmpty, seen.insert(target).inserted else { continue }
            targets.append(target)
        }
        return targets
    }

    static func variants(of target: String) -> Set<String> {
        let singular = singularize(target)
        var variants = Set([target, singular, pluralize(singular)])
        if let extra = synonyms[singular] { variants.formUnion(extra) }
        if let extra = synonyms[target] { variants.formUnion(extra) }
        for (key, values) in synonyms where key == singular || key == target || pluralize(key) == singular {
            variants.formUnion(values)
        }
        return variants.filter { $0.count >= 2 }
    }

    private static func singularize(_ word: String) -> String {
        if word.hasSuffix("ies"), word.count > 3 { return String(word.dropLast(3)) + "y" }
        if word.hasSuffix("ches") || word.hasSuffix("shes") || word.hasSuffix("xes") || word.hasSuffix("zes")
            || word.hasSuffix("ses"), word.count > 3
        {
            return String(word.dropLast(2))
        }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), word.count > 2 { return String(word.dropLast()) }
        return word
    }

    private static func pluralize(_ word: String) -> String {
        if word.hasSuffix("y"), word.count > 1, !"aeiou".contains(word.dropLast().last ?? "a") {
            return String(word.dropLast()) + "ies"
        }
        if word.hasSuffix("s") || word.hasSuffix("x") || word.hasSuffix("z") || word.hasSuffix("ch")
            || word.hasSuffix("sh")
        {
            return word + "es"
        }
        return word + "s"
    }

    private static func score(labels: [String: Double], variants: Set<String>) -> Double {
        var best = 0.0
        for (label, confidence) in labels {
            let normalized = label.lowercased()
            for variant in variants {
                if normalized == variant || normalized.contains(variant)
                    || (variant.count >= 4 && variant.contains(normalized))
                {
                    best = max(best, confidence)
                }
            }
        }
        return best
    }

    // MARK: - Actions - Vision and Speech

    private static func classify(_ data: Data) async -> [String: Double] {
        await Task.detached(priority: .userInitiated) {
            let request = VNClassifyImageRequest()
            request.revision = VNClassifyImageRequestRevision2
            let handler = VNImageRequestHandler(data: data, options: [:])
            do { try handler.perform([request]) } catch { return [:] }
            var labels: [String: Double] = [:]
            for observation in request.results ?? [] {
                let identifier = observation.identifier.lowercased()
                labels[identifier] = max(labels[identifier] ?? 0, Double(observation.confidence))
            }
            return labels
        }.value
    }

    private static func recognizeText(_ data: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            let handler = VNImageRequestHandler(data: data, options: [:])
            do { try handler.perform([request]) } catch { return nil }
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let text = lines.joined()
            return text.isEmpty ? nil : text
        }.value
    }

    private static func transcribe(_ data: Data) async -> String? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-captcha-\(UUID().uuidString).mp3")
        do { try data.write(to: url) } catch { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard await speechAuthorized() else { return nil }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else {
            return nil
        }
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let once = Once()
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    once.finish(result.bestTranscription.formattedString, continuation)
                } else if error != nil {
                    once.finish(nil, continuation)
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let format = file.processingFormat
                let chunk: AVAudioFrameCount = 4096
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
                    request.endAudio()
                    return
                }
                while file.framePosition < file.length {
                    do { try file.read(into: buffer, frameCount: chunk) } catch { break }
                    if buffer.frameLength == 0 { break }
                    request.append(buffer)
                }
                request.endAudio()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
                once.finish(nil, continuation)
                task.cancel()
            }
        }
    }

    private static func speechAuthorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }
}

/// Resumes a Speech recognition continuation once, even if the result and the
/// timeout arrive together.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func finish(_ value: String?, _ continuation: CheckedContinuation<String?, Never>) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        continuation.resume(returning: value)
    }
}
