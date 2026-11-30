import AVFoundation
import Foundation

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
    static let enabledKey = "intruderPhotoEnabled"

    /// Cameras start dark; give exposure time to settle.
    private static let warmUp: TimeInterval = 1.2
    /// Never leave the camera on if a photo does not arrive.
    private static let timeout: TimeInterval = 6

    private let queue = DispatchQueue(label: "com.mlynn.latch.camera")
    // Touched only on `queue`.
    private var session: AVCaptureSession?
    private var context = ""

    /// macOS kills a process that uses the camera without a usage description,
    /// which the bare binary from `swift run` or Package.swift does not have.
    static var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Asks ahead of time. Asking at the first failure would show the person
    /// at the keyboard a camera prompt.
    static func requestAccessIfNeeded(completion: @escaping () -> Void = {}) {
        guard isSupported, isEnabled,
              AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined else { return }
        AVCaptureDevice.requestAccess(for: .video) { _ in DispatchQueue.main.async(execute: completion) }
    }

    func capture(context: String) {
        guard Self.isSupported, Self.isEnabled,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        queue.async { self.start(context: context) }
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

    private func start(context: String) {
        // A capture already under way shows the same person.
        guard session == nil, let camera = Self.camera(),
              let input = try? AVCaptureDeviceInput(device: camera) else { return }
        let session = AVCaptureSession()
        let output = AVCapturePhotoOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { return }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        session.addInput(input)
        session.addOutput(output)
        self.session = session
        self.context = context
        session.startRunning()
        queue.asyncAfter(deadline: .now() + Self.warmUp) {
            guard self.session === session, output.connection(with: .video) != nil else { return }
            output.capturePhoto(
                with: AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg]), delegate: self
            )
        }
        queue.asyncAfter(deadline: .now() + Self.timeout) { self.stop(session) }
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
                do { try IntruderPhotos.save(data, context: self.context) }
                catch { NSLog("Latch: could not save photo: %@", error.localizedDescription) }
            }
            self.stop(session)
        }
    }
}
