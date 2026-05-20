import Combine
import Foundation

// MARK: - ImportPhase

enum ImportPhase: Equatable {
    case idle
    case working(label: String, progress: Double)
    case done(summary: ImportSummary)
    case failed(message: String)

    var isActive: Bool {
        if case .working = self { return true }
        return false
    }

    var statusLabel: String {
        switch self {
        case .idle:                       return "Ready to import"
        case .working(let label, _):      return label
        case .done:                       return "Import complete"
        case .failed(let msg):            return msg
        }
    }

    var progress: Double {
        switch self {
        case .working(_, let p):  return p
        case .done:               return 1.0
        default:                  return 0.0
        }
    }
}

// MARK: - ImportSummary

struct ImportSummary: Equatable, Sendable {
    struct TypeResult: Equatable, Identifiable, Sendable {
        var id: String { name }
        let name: String
        let count: Int
        let symbol: String
    }

    var results: [TypeResult] = []
    var total: Int { results.reduce(0) { $0 + $1.count } }

    // Explicit nonisolated init so FitbitParser (non-MainActor) can instantiate freely
    nonisolated init(results: [TypeResult] = []) {
        self.results = results
    }
}

// MARK: - ImportState

@MainActor
final class ImportState: ObservableObject {
    @Published var phase: ImportPhase = .idle

    func update(label: String, progress: Double) {
        phase = .working(label: label, progress: progress)
    }

    func finish(summary: ImportSummary) {
        phase = .done(summary: summary)
    }

    func fail(message: String) {
        phase = .failed(message: message)
    }

    func reset() {
        phase = .idle
    }
}
