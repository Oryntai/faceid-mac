import AVFoundation

/// Встроенная камера: включена только на время попытки или открытого окна. iPhone (Continuity) не берём.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let control = DispatchQueue(label: "camera.control")
    private let frames = DispatchQueue(label: "camera.frames", qos: .userInteractive)
    private var handler: ((CVPixelBuffer, Double) -> Void)?
    private var configured = false

    private func configure() -> Bool {
        if configured { return true }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let dev = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices.first,
              let input = try? AVCaptureDeviceInput(device: dev) else { Log.w("камера недоступна"); return false }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: frames)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        guard session.canAddOutput(out) else { session.removeInput(input); return false }
        session.addOutput(out)
        configured = true
        return true
    }

    /// `handler` зовётся на очереди кадров.
    func start(_ handler: @escaping (CVPixelBuffer, Double) -> Void) {
        frames.async { self.handler = handler }
        control.async { if self.configure(), !self.session.isRunning { self.session.startRunning() } }
    }

    func stop() {
        frames.async { self.handler = nil }
        control.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        handler?(pb, CMSampleBufferGetPresentationTimeStamp(sb).seconds)
    }
}
