import Foundation
import WrathCore

struct LinkInspectionRequest: Hashable {
    let url: URL?
    let revision: Int
    let accessRevision: UUID?
}

extension LinkInspector {
    convenience init() {
        self.init { url in
            try await MediaEngine.shared.inspect(
                url: url, cache: AppDirectories.extractorCache, token: OperationToken())
        }
    }
}
