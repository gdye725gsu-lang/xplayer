#if canImport(Flutter)
  import Flutter
#elseif canImport(FlutterMacOS)
  import FlutterMacOS
#endif

// This class creates and manipulates the different types of FlutterTexture,
// handles resizing, rendering calls, and notify Flutter when a new frame is
// available to render.
//
// To improve the user experience, a worker is used to execute heavy tasks on a
// dedicated thread.
public class VideoOutput: NSObject {
  // Will be called on the main thread
  public typealias TextureUpdateCallback = (Int64, CGSize) -> Void

  private static let isSimulator: Bool = {
    let isSim: Bool
    #if targetEnvironment(simulator)
      isSim = true
    #else
      isSim = false
    #endif
    return isSim
  }()

  private let handle: OpaquePointer
  private let enableHardwareAcceleration: Bool
  private let registry: FlutterTextureRegistry
  private let textureUpdateCallback: TextureUpdateCallback
  private let worker: Worker = .init()
  private var width: Int64?
  private var height: Int64?
  private var texture: ResizableTextureProtocol?
  private var textureId: Int64 = -1
  private var currentSize: CGSize = CGSize.zero
  private var disposed: Bool = false
  private var shuttingDown: Bool = false

  init?(
    handle: Int64,
    configuration: VideoOutputConfiguration,
    registry: FlutterTextureRegistry,
    textureUpdateCallback: @escaping TextureUpdateCallback
  ) {
    guard let ptr = OpaquePointer(bitPattern: Int(handle)) else {
      return nil
    }

    self.handle = ptr
    width = configuration.width
    height = configuration.height
    enableHardwareAcceleration = configuration.enableHardwareAcceleration
    self.registry = registry
    self.textureUpdateCallback = textureUpdateCallback

    super.init()

    worker.enqueue { [weak self] in
      self?._init()
    }
  }

  deinit {
    disposed = true
    if !shuttingDown {
      worker.cancel()
      disposeTextureId()
    }
  }

  /// Tears down `mpv_render_context` and OpenGL resources on the render worker
  /// thread before notifying `completion` on the main thread, preventing
  /// `mpv_terminate_destroy` use-after-free without blocking the UI thread.
  public func dispose(completion: @escaping () -> Void) {
    if shuttingDown {
      DispatchQueue.main.async(execute: completion)
      return
    }
    disposed = true
    shuttingDown = true
    // Keep `self` alive until the worker thread finishes releasing `texture`.
    worker.shutdown {
      self.texture = nil
      DispatchQueue.main.async {
        self.disposeTextureId()
        completion()
      }
    }
  }

  public func setSize(width: Int64?, height: Int64?) {
    worker.enqueue { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.width = width
      self.height = height
    }
  }

  private func _init() {
    if disposed { return }
    let enableHardwareAcceleration =
      VideoOutput.isSimulator ? false : enableHardwareAcceleration

    NSLog(
      "VideoOutput: enableHardwareAcceleration: \(enableHardwareAcceleration)"
    )

    if VideoOutput.isSimulator {
      NSLog(
        "VideoOutput: warning: hardware rendering is disabled in the iOS simulator, due to an incompatibility with OpenGL ES"
      )
    }

    let update: () -> Void = { [weak self] in self?.updateCallback() }
    if enableHardwareAcceleration,
       let hardware = TextureHW(handle: handle, updateCallback: update) {
      texture = SafeResizableTexture(hardware)
    } else {
      if enableHardwareAcceleration {
        NSLog("XPlayer: OpenGL unavailable; falling back to software texture rendering")
      }
      texture = SafeResizableTexture(
        TextureSW(
          handle: handle,
          updateCallback: update
        )
      )
    }

    // Never make the render worker wait on the platform thread: Dart may be
    // calling the normal mpv API there. libmpv forbids that lock dependency.
    DispatchQueue.main.async { [weak self] in
      self?.registerTextureId()
    }
  }

  // Must be run on the main thread
  private func registerTextureId() {
    guard !disposed, let texture = texture else { return }
    textureId = registry.register(texture)
    textureUpdateCallback(textureId, CGSize(width: 0, height: 0))
  }

  private func disposeTextureId() {
    let registry_ = self.registry
    let textureId_ = self.textureId
    textureId = -1
    guard textureId_ >= 0 else { return }
    if Thread.isMainThread {
      registry_.unregisterTexture(textureId_)
    } else {
      DispatchQueue.main.async {
        registry_.unregisterTexture(textureId_)
      }
    }
  }

  public func updateCallback() {
    if disposed { return }
    worker.enqueue { [weak self] in
      self?._updateCallback()
    }
  }

  private func _updateCallback() {
    guard !disposed, let texture = texture else {
      return
    }
    let size = videoSize

    if size.width == 0 || size.height == 0 {
      return
    }

    if currentSize != size {
      currentSize = size

      texture.resize(size)
      DispatchQueue.main.async { [weak self] in
        guard let that = self, !that.disposed, that.textureId >= 0 else { return }
        that.textureUpdateCallback(that.textureId, size)
      }
    }

    if disposed {
      return
    }

    texture.render(size)
    DispatchQueue.main.async { [weak self] in
      guard let that = self, !that.disposed, that.textureId >= 0 else { return }
      that.registry.textureFrameAvailable(that.textureId)
    }
  }

  private var videoSize: CGSize {
    if let w = width, let h = height {
      return CGSize(width: Double(w), height: Double(h))
    }

    let params = MPVHelpers.getVideoOutParams(handle)
    return CGSize(
      width: Double(
        width ?? (params.rotate == 0 || params.rotate == 180
          ? params.dw
          : params.dh)
      ),
      height: Double(
        height ?? (params.rotate == 0 || params.rotate == 180
          ? params.dh
          : params.dw)
      )
    )
  }
}
