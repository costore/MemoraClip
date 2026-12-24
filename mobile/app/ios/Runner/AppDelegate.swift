import Flutter
import UIKit
import Security

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let authorizationScanner = ClipAuthorizationScanner()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let tokens = FlutterMethodChannel(
      name: "cc.seeed.voice/tokens",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    tokens.setMethodCallHandler { call, result in
      guard let args = call.arguments as? [String: String],
            let key = args["key"], !key.isEmpty, key.count <= 128 else {
        result(FlutterError(code: "invalid", message: "Invalid Keychain key", details: nil))
        return
      }
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "cc.costore.memora.clip.auth.v1",
        kSecAttrAccount as String: key,
        kSecAttrSynchronizable as String: false
      ]
      var status: OSStatus
      switch call.method {
      case "read":
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound {
          result(nil)
          return
        }
        if status == errSecSuccess, let bytes = item as? Data {
          result(String(data: bytes, encoding: .utf8))
          return
        }
      case "write":
        guard let value = args["value"], !value.isEmpty else {
          result(FlutterError(code: "invalid", message: "Invalid credential", details: nil))
          return
        }
        let fields: [String: Any] = [
          kSecValueData as String: Data(value.utf8),
          kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
          status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
      case "delete":
        status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { status = errSecSuccess }
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      if status == errSecSuccess {
        result(nil)
      } else {
        result(FlutterError(code: "keychain", message: "Keychain unavailable", details: nil))
      }
    }

    let channel = FlutterMethodChannel(
      name: "cc.seeed.voice/settings",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [authorizationScanner] call, result in
      switch call.method {
      case "clipOwnerPhotoDirectory":
        do {
          let files = FileManager.default
          let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: true)
          var folder = support.appendingPathComponent("ClipOwnerPhotos", isDirectory: true)
          try files.createDirectory(at: folder, withIntermediateDirectories: true)
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try folder.setResourceValues(values)
          result(folder.path)
        } catch {
          result(FlutterError(code: "photo_storage", message: nil, details: nil))
        }
      case "scanClipAuthorization":
        guard let args = call.arguments as? [String: Any],
          let photo = args["photo"] as? Bool,
          let title = args["title"] as? String,
          let hint = args["hint"] as? String
        else { result(FlutterError(code: "invalid", message: nil, details: nil)); return }
        authorizationScanner.scan(photo: photo, title: title, hint: hint) { value, error in
          if let code = error {
            result(FlutterError(code: code, message: nil, details: nil))
          } else {
            result(value)
          }
        }
      case "openSystemBluetoothSettings":
        Self.openSystemBluetoothSettings(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Opens system Bluetooth settings when possible; otherwise the Settings app
  /// root. Never opens this app's settings page (users cannot Forget devices there).
  private static func openSystemBluetoothSettings(result: @escaping FlutterResult) {
    let candidates = [
      "App-Prefs:root=Bluetooth",
      "App-Prefs:Bluetooth",
      "prefs:root=Bluetooth",
      "App-Prefs:",
      "prefs:root=",
    ]
    openFirstAvailableUrl(candidates, index: 0, result: result)
  }

  private static func openFirstAvailableUrl(
    _ urls: [String],
    index: Int,
    result: @escaping FlutterResult
  ) {
    guard index < urls.count else {
      result(
        FlutterError(
          code: "unavailable",
          message: "Unable to open system Settings",
          details: nil
        )
      )
      return
    }
    guard let url = URL(string: urls[index]) else {
      openFirstAvailableUrl(urls, index: index + 1, result: result)
      return
    }
    UIApplication.shared.open(url, options: [:]) { success in
      if success {
        result(nil)
      } else {
        openFirstAvailableUrl(urls, index: index + 1, result: result)
      }
    }
  }
}
