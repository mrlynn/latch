import AVFoundation
import Foundation

/// When to take a photo.
enum PhotoMode: String, CaseIterable {
    case off
    case afterFailures
    /// Whenever someone opens a locked app, and after failures too.
    case everyAccess

    private static let key = "photoMode"
    /// The on/off setting this replaced.
    private static let oldKey = "intruderPhotoEnabled"

    var title: String {
        switch self {
        case .off: return "Never"
        case .afterFailures: return "After 2 failed attempts"
        case .everyAccess: return "Every time a locked app is opened"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> PhotoMode {
        if let mode = defaults.string(forKey: key).flatMap(PhotoMode.init) { return mode }
        return defaults.object(forKey: oldKey) as? Bool == false ? .off : .afterFailures
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }
}

/// Where intruder photos go: ~/.latch/photos, readable only by this user.
enum IntruderPhotos {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".latch/photos", isDirectory: true)

    static func fileName(date: Date, context: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
        let safe = String(context.map { allowed.contains($0) ? $0 : "-" })
        return "\(formatter.string(from: date))_\(safe).jpg"
    }

    @discardableResult
    static func save(_ data: Data, context: String, date: Date = Date(), in directory: URL = directory) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        // Attributes above are ignored if the folder already exists.
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let url = directory.appendingPathComponent(fileName(date: date, context: context))
        try data.write(to: url, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }
}

/// Takes one photo with no window, sound or notification. macOS still lights
/// the camera indicator; apps cannot turn that off.
final class IntruderCamera: NSObject, AVCapturePhotoCaptureDelegate {
    static let shared = IntruderCamera()

    /// Cameras start dark; give exposure time to settle.
    private static let warmUp: TimeInterval = 1.2
    /// Never leave the camera on if a photo does not arrive.
    private static let timeout: TimeInterval = 6

    private let queue = DispatchQueue(label: "com.mlynn.latch.camera")
    // Touched only on `queue`.
    private var session: AVCaptureSession?
    private var context = ""
    private var onSaved: (URL) -> Void = { _ in }

    /// macOS kills a process that uses the camera without a usage description,
    /// which the bare binary from `swift run` or Package.swift does not have.
    static var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }

    static var isEnabled: Bool { PhotoMode.load() != .off }

    /// Asks ahead of time. Asking at the first failure would show the person
    /// at the keyboard a camera prompt.
    static func requestAccessIfNeeded(completion: @escaping () -> Void = {}) {
        guard isSupported, isEnabled,
              AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined else { return }
        AVCaptureDevice.requestAccess(for: .video) { _ in DispatchQueue.main.async(execute: completion) }
    }

    /// Someone opened a locked app, whether or not they go on to unlock it.
    func captureAccess(context: String, onSaved: @escaping (URL) -> Void) {
        guard PhotoMode.load() == .everyAccess else { return }
        capture(context: "opened-\(context)", onSaved: onSaved)
    }

    func captureFailure(context: String, onSaved: @escaping (URL) -> Void) {
        capture(context: "failed-\(context)", onSaved: onSaved)
    }

    /// `onSaved` runs on the main queue, if a photo was saved.
    private func capture(context: String, onSaved: @escaping (URL) -> Void) {
        guard Self.isEnabled else { return }
        guard Self.isSupported else { return Self.notTaken(context, "this build cannot use the camera") }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            return Self.notTaken(context, "no camera permission")
        }
        queue.async { self.start(context: context, onSaved: onSaved) }
    }

    /// Built-in first, then USB. Skips iPhones, which light up and chime, and
    /// virtual cameras, which do not show who is there.
    static func camera() -> AVCaptureDevice? {
        let external: AVCaptureDevice.DeviceType
        if #available(macOS 14, *) { external = .external } else { external = .externalUnknown }
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, external], mediaType: .video, position: .unspecified
        ).devices.filter { !$0.isContinuityCamera && !$0.isSuspended }
        // IOAudio transport types: 'bltn' and 'usb '.
        let builtIn: Int32 = 0x626C_746E, usb: Int32 = 0x7573_6220
        return devices.first { $0.transportType == builtIn } ?? devices.first { $0.transportType == usb }
    }

    private func start(context: String, onSaved: @escaping (URL) -> Void) {
        // A capture already under way shows the same person.
        guard session == nil else { return Self.notTaken(context, "another photo was being taken") }
        guard let camera = Self.camera() else { return Self.notTaken(context, "no usable camera") }
        guard let input = try? AVCaptureDeviceInput(device: camera) else {
            return Self.notTaken(context, "the camera could not be opened")
        }
        let session = AVCaptureSession()
        let output = AVCapturePhotoOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            return Self.notTaken(context, "the camera could not be opened")
        }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        session.addInput(input)
        session.addOutput(output)
        self.session = session
        self.context = context
        self.onSaved = onSaved
        session.startRunning()
        queue.asyncAfter(deadline: .now() + Self.warmUp) {
            guard self.session === session, output.connection(with: .video) != nil else { return }
            output.capturePhoto(
                with: AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg]), delegate: self
            )
        }
        queue.asyncAfter(deadline: .now() + Self.timeout) {
            if self.session === session { Self.notTaken(context, "the camera did not respond") }
            self.stop(session)
        }
    }

    private static func notTaken(_ context: String, _ reason: String) {
        log(.photoFailed, context, ["reason": reason])
    }

    /// `context` is "opened-" or "failed-" and what was being unlocked.
    private static func log(_ kind: LogKind, _ context: String, _ detail: [String: String]) {
        let parts = context.split(separator: "-", maxSplits: 1).map(String.init)
        let subject = parts.count == 2 ? parts[1] : context
        let because = parts.first == "opened" ? "someone opened the app" : "failed attempts"
        ActivityLog.record(
            kind, subject: subject, name: SecurityEvents.name(for: subject),
            detail.merging(["because": because]) { old, _ in old }
        )
    }

    private func stop(_ session: AVCaptureSession) {
        guard self.session === session else { return }
        session.stopRunning()
        self.session = nil
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        queue.async {
            guard let session = self.session, session.outputs.contains(output) else { return }
            if let data {
                do {
                    let url = try IntruderPhotos.save(data, context: self.context)
                    Self.log(.photoTaken, self.context, ["photo": url.path])
                    let onSaved = self.onSaved
                    DispatchQueue.main.async { onSaved(url) }
                } catch { Self.notTaken(self.context, "could not be saved: \(error.localizedDescription)") }
            }
            self.stop(session)
        }
    }
}
