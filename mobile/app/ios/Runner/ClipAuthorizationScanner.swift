import AVFoundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import Vision

/// Deliver only Clip pairing tickets to Flutter. A scanned URL is never opened,
/// and selected images and camera frames never leave this device.
final class ClipAuthorizationScanner: NSObject, PHPickerViewControllerDelegate {
  typealias Reply = (String?, String?) -> Void
  private var reply: Reply?

  func scan(photo: Bool, title: String, hint: String, reply: @escaping Reply) {
    guard self.reply == nil else { reply(nil, "busy"); return }
    self.reply = reply
    if photo {
      var config = PHPickerConfiguration()
      config.filter = .images
      config.selectionLimit = 1
      let picker = PHPickerViewController(configuration: config)
      picker.delegate = self
      present(picker)
      return
    }
    AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard allowed else { self.finish(nil, "camera_denied"); return }
        let camera = ClipCamera()
        camera.title = title
        camera.hint = hint
        camera.done = { [weak self] value, code in self?.finish(value, code) }
        let nav = UINavigationController(rootViewController: camera)
        nav.navigationBar.barStyle = .black
        nav.navigationBar.tintColor = .white
        self.present(nav)
      }
    }
  }

  private func present(_ view: UIViewController) {
    guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow),
      let root = window.rootViewController, root.presentedViewController == nil
    else { finish(nil, "unavailable"); return }
    view.modalPresentationStyle = .fullScreen
    root.present(view, animated: true)
  }

  fileprivate static func valid(_ value: String) -> Bool {
    value.utf8.count == 76 &&
      value.range(of: "^clip-mcp:v1:[0-9a-f]{64}$", options: .regularExpression) != nil
  }

  private func finish(_ value: String?, _ error: String?) {
    let callback = reply
    reply = nil
    callback?(value, error)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true) { [weak self] in
      guard let self = self else { return }
      guard let selected = results.first else { self.finish(nil, nil); return }
      selected.itemProvider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) {
        [weak self] url, _ in
        // PHPicker provides a temporary URL valid during this callback only.
        var matches: [String] = []
        if let url = url {
          let request = VNDetectBarcodesRequest()
          request.symbologies = [.qr]
          let handler = VNImageRequestHandler(url: url, options: [:])
          if (try? handler.perform([request])) != nil {
            matches = (request.results ?? []).compactMap(\.payloadStringValue)
              .filter(ClipAuthorizationScanner.valid)
          }
        }
        let value = matches.count == 1 ? matches.first : nil
        DispatchQueue.main.async { self?.finish(value, value == nil ? "invalid_qr" : nil) }
      }
    }
  }
}

private final class ClipCamera: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  var done: ClipAuthorizationScanner.Reply?
  var hint = ""
  private let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "cc.costore.memora.clip.scan")
  private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
  private let frame = UIView()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
    preview.videoGravity = .resizeAspectFill
    view.layer.addSublayer(preview)
    frame.translatesAutoresizingMaskIntoConstraints = false
    frame.layer.cornerRadius = 20
    frame.layer.borderWidth = 2
    frame.layer.borderColor = UIColor.white.cgColor
    view.addSubview(frame)
    let label = UILabel()
    label.translatesAutoresizingMaskIntoConstraints = false
    label.textColor = .white
    label.font = .preferredFont(forTextStyle: .subheadline)
    label.adjustsFontForContentSizeCategory = true
    label.textAlignment = .center
    label.numberOfLines = 0
    label.text = hint
    label.backgroundColor = UIColor.black.withAlphaComponent(0.55)
    label.layer.cornerRadius = 10
    label.clipsToBounds = true
    view.addSubview(label)
    let width = frame.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.7)
    width.priority = .defaultHigh
    NSLayoutConstraint.activate([
      frame.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      frame.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -16),
      frame.widthAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.48),
      frame.heightAnchor.constraint(equalTo: frame.widthAnchor), width,
      label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22),
      label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -22),
      label.topAnchor.constraint(equalTo: frame.bottomAnchor, constant: 18),
      label.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    ])
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    preview.frame = view.bounds
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    queue.async { [weak self] in
      guard let self = self else { return }
      if self.session.inputs.isEmpty {
        let output = AVCaptureMetadataOutput()
        guard let device = AVCaptureDevice.default(for: .video),
          let input = try? AVCaptureDeviceInput(device: device),
          self.session.canAddInput(input)
        else { self.unavailable(); return }
        self.session.addInput(input)
        guard self.session.canAddOutput(output) else { self.unavailable(); return }
        self.session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else {
          self.unavailable()
          return
        }
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
      }
      self.session.startRunning()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    queue.async { [session] in
      if session.isRunning { session.stopRunning() }
    }
  }

  private func unavailable() {
    DispatchQueue.main.async { [weak self] in self?.complete(nil, "unavailable") }
  }

  @objc private func cancel() { complete(nil, nil) }

  private func complete(_ value: String?, _ code: String?) {
    guard let callback = done else { return }
    done = nil
    dismiss(animated: true) { callback(value, code) }
  }

  func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                      from connection: AVCaptureConnection) {
    let values = metadataObjects.compactMap {
      ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue
    }.filter(ClipAuthorizationScanner.valid)
    if values.count == 1 { complete(values[0], nil) }
  }
}
