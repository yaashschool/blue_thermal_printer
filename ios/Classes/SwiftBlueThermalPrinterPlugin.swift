// Yaash change (2027-01): was an empty stub; now prints over Bluetooth LE.
import Flutter
import UIKit

public class SwiftBlueThermalPrinterPlugin: NSObject, FlutterPlugin {
  private let link = BlePrinterLink()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = SwiftBlueThermalPrinterPlugin()
    let messenger = registrar.messenger()
    let channel = FlutterMethodChannel(name: "blue_thermal_printer/methods", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: channel)
    FlutterEventChannel(name: "blue_thermal_printer/read", binaryMessenger: messenger)
      .setStreamHandler(instance.link.replies)
    FlutterEventChannel(name: "blue_thermal_printer/state", binaryMessenger: messenger)
      .setStreamHandler(instance.link.states)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    let address = arguments["address"] as? String ?? ""

    switch call.method {
    case "state":
      link.state(result)
    case "isAvailable":
      link.isAvailable(result)
    case "isOn":
      link.isOn(result)
    case "isConnected":
      link.isConnected(result)
    case "isDeviceConnected":
      link.isDeviceConnected(address, result)
    case "openSettings":
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
      result(true)
    case "getBondedDevices":
      link.nearbyDevices(result)
    case "connect":
      link.connect(address, result)
    case "disconnect":
      link.disconnect(result)
    case "abort":
      link.abort(result)
    case "write":
      let message = arguments["message"] as? String ?? ""
      link.send(Data(message.utf8), result)
    case "writeBytes":
      guard let bytes = arguments["message"] as? FlutterStandardTypedData else {
        result(FlutterError(code: "invalid_argument", message: "argument 'message' not found", details: nil))
        return
      }
      link.send(bytes.data, result)
    case "printCustom":
      link.send(Self.line(arguments), result)
    case "printNewLine":
      link.send(Data([0x0A]), result)
    case "paperCut":
      link.send(Data([0x1D, 0x56, 66, 0x00]), result)
    case "drawerPin2":
      link.send(Data([0x1B, 0x70, 0x30]), result)
    case "drawerPin5":
      link.send(Data([0x1B, 0x70, 0x31]), result)
    default:
      // The picture, QR and column calls of the Android code aren't used by
      // the app, which sends pictures as bytes.
      result(FlutterMethodNotImplemented)
    }
  }

  /// The same bytes Android's printCustom sends: size, alignment, text, feed.
  private static func line(_ arguments: [String: Any]) -> Data {
    let modes: [UInt8] = [0x03, 0x08, 0x20, 0x10, 0x30, 0x50]
    var data = Data()
    if let size = arguments["size"] as? Int, modes.indices.contains(size) {
      data.append(contentsOf: [0x1B, 0x21, modes[size]])
    }
    if let align = arguments["align"] as? Int, (0...2).contains(align) {
      data.append(contentsOf: [0x1B, 0x61, UInt8(align)])
    }
    let message = arguments["message"] as? String ?? ""
    var encoded: Data?
    if let charset = arguments["charset"] as? String {
      let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
      if encoding != kCFStringEncodingInvalidId {
        encoded = message.data(
          using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)),
          allowLossyConversion: true)
      }
    }
    data.append(encoded ?? Data(message.utf8))
    data.append(0x0A)
    return data
  }
}
