import SwiftUI
import AVFoundation
import Observation

/// Captures a burst of depth-embedded photos from the rear LiDAR camera while
/// the subject rotates in front of the fixed phone. The saved HEICs (with
/// embedded depth + gravity) feed `HeadReconstructor` / PhotogrammetrySession.
@Observable
final class HeadCaptureController: NSObject, AVCapturePhotoCaptureDelegate {
    enum State { case idle, configuring, ready, capturing, failed(String) }

    var state: State = .idle
    var photoCount = 0

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private let queue = DispatchQueue(label: "head.capture.session")

    /// Folder holding this capture's images (under the app's caches dir).
    private(set) var imageFolder: URL?
    private var captureTimer: DispatchSourceTimer?
    private let captureInterval: TimeInterval = 0.6   // ~1.7 photos/sec while moving

    // MARK: - Setup

    func configure() {
        state = .configuring
        queue.async { [weak self] in self?.configureSession() }
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        guard let device = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            setState(.failed("No rear camera available"))
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        self.device = device

        guard session.canAddOutput(photoOutput) else {
            setState(.failed("Cannot add photo output"))
            session.commitConfiguration()
            return
        }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality
        photoOutput.isDepthDataDeliveryEnabled = photoOutput.isDepthDataDeliverySupported

        session.commitConfiguration()
        session.startRunning()
        setState(.ready)
    }

    // MARK: - Capture

    func startCapturing() {
        guard case .ready = state else { if case .capturing = state { return } else { return } }
        // Fresh folder per capture.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("headscan_\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        imageFolder = folder
        photoCount = 0
        setState(.capturing)

        // Lock exposure & white balance so every frame is consistent — this
        // helps photogrammetry match features and keeps texture even.
        lockExposureAndWhiteBalance()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: captureInterval)
        timer.setEventHandler { [weak self] in self?.snap() }
        timer.resume()
        captureTimer = timer
    }

    func stopCapturing() {
        captureTimer?.cancel(); captureTimer = nil
        unlockCamera()
        setState(.ready)
    }

    private func lockExposureAndWhiteBalance() {
        queue.async { [weak self] in
            guard let device = self?.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            device.unlockForConfiguration()
        }
    }

    private func unlockCamera() {
        queue.async { [weak self] in
            guard let device = self?.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
            device.unlockForConfiguration()
        }
    }

    func teardown() {
        captureTimer?.cancel(); captureTimer = nil
        queue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func snap() {
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        if photoOutput.isDepthDataDeliverySupported {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = true
        }
        settings.photoQualityPrioritization = .quality
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    // MARK: - Delegate

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation(), let folder = imageFolder else { return }
        let url = folder.appendingPathComponent(String(format: "img_%04d.heic", photoCount))
        try? data.write(to: url)
        DispatchQueue.main.async { self.photoCount += 1 }
    }

    // MARK: - Helpers

    private func setState(_ s: State) {
        DispatchQueue.main.async { self.state = s }
    }
}
