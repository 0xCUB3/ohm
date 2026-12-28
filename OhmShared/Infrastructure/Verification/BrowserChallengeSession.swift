import CoreGraphics
import Foundation

/// Answers a page's challenge bridge: clicks the checkbox it points at, solves
/// the image grid or audio challenge it sends, and hands the answer back to the
/// document that asked.
@MainActor
final class BrowserChallengeSession {
    // MARK: - Types

    typealias Evaluate =
        @MainActor (_ body: String, _ arguments: [String: Any], _ frame: BrowserContentFrame) async throws -> Any?
    typealias Press = @MainActor (_ point: CGPoint) async -> Bool

    private enum Message {
        case detected(String)
        case click(x: Double, y: Double, challenge: String)
        case solveGrid(id: Int, prompt: String, images: [String], challenge: String)
        case readText(id: Int, url: String)
        case transcribeAudio(id: Int, url: String)

        init?(_ body: Any) {
            guard let body = body as? [String: Any], let kind = body["kind"] as? String else { return nil }
            switch kind {
            case "detected":
                guard let challenge = body["challenge"] as? String else { return nil }
                self = .detected(challenge)
            case "click":
                guard let x = Self.number(body["x"]), let y = Self.number(body["y"]),
                    let challenge = body["challenge"] as? String
                else { return nil }
                self = .click(x: x, y: y, challenge: challenge)
            case "solveGrid":
                guard let id = Self.integer(body["id"]), let prompt = body["prompt"] as? String,
                    let images = body["images"] as? [String], !images.isEmpty,
                    let challenge = body["challenge"] as? String
                else { return nil }
                self = .solveGrid(id: id, prompt: prompt, images: images, challenge: challenge)
            case "readText":
                guard let id = Self.integer(body["id"]), let url = body["url"] as? String, !url.isEmpty else {
                    return nil
                }
                self = .readText(id: id, url: url)
            case "transcribeAudio":
                guard let id = Self.integer(body["id"]), let url = body["url"] as? String, !url.isEmpty else {
                    return nil
                }
                self = .transcribeAudio(id: id, url: url)
            default:
                return nil
            }
        }

        private static func number(_ value: Any?) -> Double? {
            if let number = value as? NSNumber { return number.doubleValue }
            if let value = value as? Double { return value }
            if let value = value as? Int { return Double(value) }
            return nil
        }

        private static func integer(_ value: Any?) -> Int? {
            guard let number = number(value), number.isFinite else { return nil }
            return Int(number)
        }
    }

    // MARK: - Variables

    private static let maximumMediaBytes = 8_388_608
    private static let maximumEncodedDataURLBytes = 12_000_000

    private let evaluate: Evaluate
    private let press: Press
    private let solver: VerificationSolver
    private let network: URLSession

    // MARK: - Initializers

    init(evaluate: @escaping Evaluate, press: @escaping Press, solver: VerificationSolver = .live) {
        self.evaluate = evaluate
        self.press = press
        self.solver = solver
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        network = URLSession(configuration: configuration)
    }

    // MARK: - Actions - Messages

    func receive(_ body: Any, from frame: BrowserContentFrame) {
        guard let message = Message(body) else { return }
        switch message {
        case .detected:
            break
        case .click(let x, let y, _):
            guard x.isFinite, y.isFinite, x >= 0, y >= 0 else { return }
            Task { @MainActor [press] in
                _ = await press(CGPoint(x: x, y: y))
            }
        case .solveGrid(let id, let prompt, let images, _):
            solveGrid(id: id, prompt: prompt, images: images, in: frame)
        case .readText(let id, let url):
            readText(id: id, url: url, in: frame)
        case .transcribeAudio(let id, let url):
            transcribeAudio(id: id, url: url, in: frame)
        }
    }

    // MARK: - Actions - Solving

    private func solveGrid(id: Int, prompt: String, images: [String], in frame: BrowserContentFrame) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            var data: [Data] = []
            for value in images.prefix(16) {
                guard let image = await self.load(value) else {
                    await self.answer(id: id, value: ["indices": [Int]()], in: frame)
                    return
                }
                data.append(image)
            }
            let indices = await self.solver.tiles(matching: prompt, images: data)
            await self.answer(id: id, value: ["indices": indices], in: frame)
        }
    }

    private func readText(id: Int, url: String, in frame: BrowserContentFrame) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            var text = ""
            if let data = await self.load(url), let answer = await self.solver.text(in: data) {
                text = answer
            }
            await self.answer(id: id, value: ["text": text], in: frame)
        }
    }

    private func transcribeAudio(id: Int, url: String, in frame: BrowserContentFrame) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            var text = ""
            if let data = await self.load(url), let answer = await self.solver.words(in: data) {
                text = answer
            }
            await self.answer(id: id, value: ["text": text], in: frame)
        }
    }

    private func answer(id: Int, value: [String: Any], in frame: BrowserContentFrame) async {
        _ = try? await evaluate(BrowserChallengeContentBridge.answerBody, ["id": id, "value": value], frame)
    }

    private func load(_ value: String) async -> Data? {
        if value.hasPrefix("data:") {
            guard value.utf8.count <= Self.maximumEncodedDataURLBytes, let comma = value.firstIndex(of: ",") else {
                return nil
            }
            let encoded = String(value[value.index(after: comma)...])
            guard encoded.utf8.count <= Self.maximumEncodedDataURLBytes,
                let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                data.count <= Self.maximumMediaBytes
            else { return nil }
            return data
        }
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (bytes, response) = try? await network.bytes(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        var data = Data()
        let expected = (response as? HTTPURLResponse)?.expectedContentLength ?? 0
        data.reserveCapacity(Int(min(max(expected, 0), Int64(Self.maximumMediaBytes))))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.maximumMediaBytes { return nil }
            }
        } catch {
            return nil
        }
        return data
    }
}
