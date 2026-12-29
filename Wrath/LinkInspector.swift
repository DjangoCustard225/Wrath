import Foundation
import WrathCore

struct LinkInspectionRequest: Hashable {
    let url: URL?
    let revision: Int
    let accessRevision: UUID?
}

extension LinkInspector {
    convenience init(timeout: Duration = .seconds(30)) {
        self.init(timeout: timeout) { url in
            try await MediaEngine.shared.inspect(
                url: url, cache: AppDirectories.extractorCache, token: OperationToken())
        }
    }
}
