#if canImport(Flutter)
  import Flutter
#elseif canImport(FlutterMacOS)
  import FlutterMacOS
#endif

public class LibmpvXplayerVideoPlugin: NSObject, FlutterPlugin {
  private static let CHANNEL_NAME = "com.alexmercerind/media_kit_video"

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if canImport(Flutter)
      let binaryMessenger = registrar.messenger()
      let registry = registrar.textures()
      let utils: UtilsProtocol? = nil
    #elseif canImport(FlutterMacOS)
      let binaryMessenger = registrar.messenger
      let registry = registrar.textures
      let utils: UtilsProtocol? = Utils(registrar)
    #endif

    let channel = FlutterMethodChannel(
      name: CHANNEL_NAME,
      binaryMessenger: binaryMessenger
    )
    let instance = LibmpvXplayerVideoPlugin(
      registry: registry,
      channel: channel,
      utils: utils
    )
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  private let channel: FlutterMethodChannel
  private let videoOutputManager: VideoOutputManager
  private let utils: UtilsProtocol?

  init(
    registry: FlutterTextureRegistry,
    channel: FlutterMethodChannel,
    utils: UtilsProtocol?
  ) {
    self.channel = channel
    videoOutputManager = VideoOutputManager(
      registry: registry
    )
    self.utils = utils
  }

  public func handle(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    switch call.method {
    case "VideoOutputManager.Create":
      handleCreateMethodCall(call.arguments, result)
    case "VideoOutputManager.SetSize":
      handleSetSizeMethodCall(call.arguments, result)
    case "VideoOutputManager.Dispose":
      handleDisposeMethodCall(call.arguments, result)
    case "Utils.EnterNativeFullscreen":
      handleEnterNativeFullscreenMethodCall(call.arguments, result)
    case "Utils.ExitNativeFullscreen":
      handleExitNativeFullscreenMethodCall(call.arguments, result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleCreateMethodCall(
    _ arguments: Any?,
    _ result: @escaping FlutterResult
  ) {
    guard let args = arguments as? [String: Any],
          let handleStr = args["handle"] as? String,
          let handle = Int64(handleStr),
          let configDict = args["configuration"] as? [String: Any] else {
      result(FlutterError(code: "invalid_args", message: "Invalid VideoOutputManager.Create arguments", details: nil))
      return
    }
    let configuration = VideoOutputConfiguration.fromDict(configDict)

    videoOutputManager.create(
      handle: handle,
      configuration: configuration,
      textureUpdateCallback: { [weak self] (_ textureId: Int64, _ size: CGSize) in
        self?.channel.invokeMethod(
          "VideoOutput.Resize",
          arguments: [
            "handle": handle,
            "id": textureId,
            "rect": [
              "top": 0,
              "left": 0,
              "width": size.width,
              "height": size.height,
            ],
          ] as [String: Any]
        )
      }
    )

    result(nil)
  }

  private func handleSetSizeMethodCall(
    _ arguments: Any?,
    _ result: @escaping FlutterResult
  ) {
    guard let args = arguments as? [String: Any],
          let handleStr = args["handle"] as? String,
          let handle = Int64(handleStr) else {
      result(FlutterError(code: "invalid_args", message: "Invalid VideoOutputManager.SetSize arguments", details: nil))
      return
    }
    let width = (args["width"] as? String).flatMap(Int64.init)
    let height = (args["height"] as? String).flatMap(Int64.init)

    self.videoOutputManager.setSize(
      handle: handle,
      width: width,
      height: height
    )

    result(nil)
  }

  private func handleDisposeMethodCall(
    _ arguments: Any?,
    _ result: @escaping FlutterResult
  ) {
    guard let args = arguments as? [String: Any],
          let handleStr = args["handle"] as? String,
          let handle = Int64(handleStr) else {
      result(FlutterError(code: "invalid_args", message: "Invalid VideoOutputManager.Dispose arguments", details: nil))
      return
    }

    videoOutputManager.destroy(handle: handle) {
      result(nil)
    }
  }

  private func handleEnterNativeFullscreenMethodCall(
    _: Any?,
    _ result: FlutterResult
  ) {
    guard let utils = utils else {
      return result(FlutterMethodNotImplemented)
    }

    utils.enterNativeFullscreen()
    result(nil)
  }

  private func handleExitNativeFullscreenMethodCall(
    _: Any?,
    _ result: FlutterResult
  ) {
    guard let utils = utils else {
      return result(FlutterMethodNotImplemented)
    }

    utils.exitNativeFullscreen()
    result(nil)
  }
}
