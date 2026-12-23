import SwiftUI

/// The turn a visual belongs to, as far as the visual needs it.
struct OrbitAskVisualHost {
    // MARK: - Variables

    /// Whether the turn is still writing, so an open fence is a visual on its way.
    var isStreaming = false
    var turnID: UUID?
    var states: [String: OrbitAskVisualState]?
    var remember: ((String, OrbitAskVisualState) -> Void)?
    /// Puts a follow-up in the message field for the person to read and send.
    var ask: ((String) -> Void)?
    /// Runs the turn again.
    var retry: (() -> Void)?
    /// The video page the turn's times are about.
    var videoPage: () -> URL? = { nil }
}

/// Where a visual saved as a page opens, on a platform that opens files in tabs.
struct OrbitAskVisualTabs {
    var open: ((URL) -> Void)?
}

extension EnvironmentValues {
    @Entry var orbitAskVisualHost = OrbitAskVisualHost()
    @Entry var orbitAskVisualTabs = OrbitAskVisualTabs()
}

/// The controls of a visual as the person left them.
struct OrbitAskVisualState: Codable, Hashable, Sendable {
    /// The visible words, including labels calculated by the program.
    var text: String?
    var program: String?
    let fields: [Field]
    let open: [Bool]
    let shown: [Bool]
    let sorted: [String?]

    enum Field: Codable, Hashable, Sendable {
        case checked(Bool)
        case text(String)

        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            self =
                if let checked = try? value.decode(Bool.self) { .checked(checked) } else {
                    .text(try value.decode(String.self))
                }
        }
        func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .checked(let checked): try value.encode(checked)
            case .text(let text): try value.encode(text)
            }
        }
    }
}
