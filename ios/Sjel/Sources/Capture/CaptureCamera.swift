import AVFoundation
import SwiftUI
import UIKit

/// The camera of the capture screen. It takes photo after photo without a confirmation.
@MainActor @Observable
final class CaptureCamera {
    enum State: Equatable { case starting, running, denied, unavailable(String) }

    private(set) var state = State.starting
    private(set) var isTaking = false
    /// Lazily created on first camera open so app launch does not initialize `AVCaptureSession`.
    @ObservationIgnored private var _device: CameraDevice?
    var device: CameraDevice {
        if let _device { return _device }
        let created = CameraDevice()
        _device = created
        return created
    }
    var hasCreatedDevice: Bool { _device != nil }
    #if DEBUG
    /// Invented photos instead of a camera. The Simulator has none.
    @ObservationIgnored var samples: [Data] = []
    @ObservationIgnored private var nextSample = 0
    var sample: UIImage? { samples.isEmpty ? nil : UIImage(data: samples[min(nextSample, samples.count - 1)]) }
    #endif

    func start() async {
        #if DEBUG
        if !samples.isEmpty { return state = .running }
        #endif
        guard await AVCaptureDevice.requestAccess(for: .video) else { return state = .denied }
        do {
            try await device.start()
            // The screen can close while the permission question is open.
            if Task.isCancelled { return device.stop() }
            state = .running
        } catch {
            state = .unavailable(error.localizedDescription)
        }
    }

    func stop() { _device?.stop() }

    /// One photo as a file, with its orientation. Nil while another one is taken.
    func take() async throws -> Data? {
        guard state == .running, !isTaking else { return nil }
        isTaking = true
        defer { isTaking = false }
        #if DEBUG
        if !samples.isEmpty {
            defer { nextSample += 1 }
            return samples[min(nextSample, samples.count - 1)]
        }
        #endif
        return try await device.take()
    }
}

/// The capture session. Every use of it is on `queue`, because starting it blocks for a moment.
final class CameraDevice: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "io.github.larsboes.sjel.camera", qos: .userInitiated)
    private var input: AVCaptureDeviceInput?
    private var captureAngle: CGFloat = 90
    private var takes: [Int64: PhotoTake] = [:]

    /// The virtual camera changes to the macro lens by itself for a close label.
    private static func camera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera], mediaType: .video, position: .back
        ).devices.first
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async {
                done.resume(with: Result {
                    if self.input == nil { try self.configure() }
                    if !self.session.isRunning { self.session.startRunning() }
                })
            }
        }
    }

    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    private func configure() throws {
        guard let camera = Self.camera() else { throw ScanError("This device has no camera. Add photos from the library.") }
        let input = try AVCaptureDeviceInput(device: camera)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else { throw ScanError("The camera is not available.") }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .balanced
        if output.isResponsiveCaptureSupported { output.isResponsiveCaptureEnabled = true }
        // A virtual camera starts with its widest lens. The owner expects the normal one.
        if let normal = camera.virtualDeviceSwitchOverVideoZoomFactors.first {
            try camera.lockForConfiguration()
            camera.videoZoomFactor = CGFloat(normal.doubleValue)
            camera.unlockForConfiguration()
        }
        self.input = input
    }

    /// `factor` multiplies the zoom that a pinch started with.
    func zoom(from start: CGFloat, by factor: CGFloat) {
        queue.async {
            guard let camera = self.input?.device, (try? camera.lockForConfiguration()) != nil else { return }
            camera.videoZoomFactor = min(max(start * factor, camera.minAvailableVideoZoomFactor), min(camera.maxAvailableVideoZoomFactor, 20))
            camera.unlockForConfiguration()
        }
    }

    var zoomFactor: CGFloat { queue.sync { input?.device.videoZoomFactor ?? 1 } }
    var camera: AVCaptureDevice? { queue.sync { input?.device } }
    func setCaptureAngle(_ angle: CGFloat) { queue.async { self.captureAngle = angle } }

    func take() async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            queue.async {
                guard self.session.isRunning, let connection = self.output.connection(with: .video), connection.isActive else {
                    return done.resume(throwing: ScanError("The camera is not ready. Try again."))
                }
                if connection.isVideoRotationAngleSupported(self.captureAngle) { connection.videoRotationAngle = self.captureAngle }
                let settings = AVCapturePhotoSettings()
                settings.photoQualityPrioritization = .balanced
                if self.output.supportedFlashModes.contains(.auto) { settings.flashMode = .auto }
                let id = settings.uniqueID
                let take = PhotoTake { result in
                    self.queue.async { self.takes[id] = nil }
                    done.resume(with: result)
                }
                self.takes[id] = take
                self.output.capturePhoto(with: settings, delegate: take)
            }
        }
    }
}

/// Waits for one photo. The last callback always comes, so the wait always ends.
private final class PhotoTake: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let finish: (Result<Data, any Error>) -> Void
    private var photo: Result<Data, any Error>?

    init(finish: @escaping (Result<Data, any Error>) -> Void) { self.finish = finish }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?) {
        if let error { self.photo = .failure(error) } else if let data = photo.fileDataRepresentation() { self.photo = .success(data) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: (any Error)?) {
        finish(photo ?? .failure(error ?? ScanError("The camera returned no photo.")))
    }
}

/// The live picture. It also tells the camera how the iPhone is held.
struct CameraPreview: UIViewRepresentable {
    let device: CameraDevice

    func makeUIView(context: Context) -> PreviewView { PreviewView(device: device) }
    func updateUIView(_ view: PreviewView, context: Context) { view.follow() }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var preview: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
        private let device: CameraDevice
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var observations: [NSKeyValueObservation] = []
        private var startZoom: CGFloat = 1

        init(device: CameraDevice) {
            self.device = device
            super.init(frame: .zero)
            preview?.session = device.session
            preview?.videoGravity = .resizeAspectFill
            addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch)))
        }

        required init?(coder: NSCoder) { nil }

        /// The camera is known only after the session started.
        func follow() {
            guard rotation == nil, let camera = device.camera, let preview else { return }
            let rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: preview)
            self.rotation = rotation
            observations = [
                rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] rotation, _ in
                    let angle = rotation.videoRotationAngleForHorizonLevelPreview
                    Task { @MainActor in
                        guard let connection = self?.preview?.connection, connection.isVideoRotationAngleSupported(angle) else { return }
                        connection.videoRotationAngle = angle
                    }
                },
                rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [device] rotation, _ in
                    device.setCaptureAngle(rotation.videoRotationAngleForHorizonLevelCapture)
                },
            ]
        }

        @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began { startZoom = device.zoomFactor }
            device.zoom(from: startZoom, by: gesture.scale)
        }
    }
}
