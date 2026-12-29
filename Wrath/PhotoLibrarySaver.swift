@preconcurrency import Photos
import WrathCore

/// Adds saved videos and photos to the Photos library with add-only access.
enum PhotoLibrarySaver {
    enum Failure: LocalizedError {
        case denied, nothingToSave, unsupported
        var errorDescription: String? {
            switch self {
            case .denied: "Wrath can’t add to Photos. Allow it in Settings › Privacy & Security › Photos."
            case .nothingToSave: "Photos can’t import this file type. Use Share › Save to Files instead."
            case .unsupported: "Photos doesn’t support its format. Downloading it as H.264, usually up to 1080p, works."
            }
        }
    }

    /// Asks for permission to add to Photos if Wrath hasn't yet. Returns whether it has it.
    static func requestPermission() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// Whether Wrath can add to Photos without asking.
    static var isAllowed: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// Whether adding to Photos is turned off in iOS Settings.
    static var isDenied: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .denied || status == .restricted
    }

    /// Saves every file Photos accepts, skipping the rest, and returns how many were saved.
    static func save(_ urls: [URL]) async throws -> Int {
        let files = urls.compactMap { url in
            PhotoLibraryCompatibility.resource(forFilename: url.lastPathComponent).map { (url, $0) }
        }
        guard !files.isEmpty else { throw Failure.nothingToSave }
        guard await requestPermission() else { throw Failure.denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for (url, resource) in files {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    PHAssetCreationRequest.forAsset().addResource(
                        with: resource == .video ? .video : .photo, fileURL: url, options: options)
                }
            }
        } catch let error as PHPhotosError where error.code == .invalidResource {
            throw Failure.unsupported
        }
        return files.count
    }
}
