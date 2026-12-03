import AppKit
import SceneKit
import simd
import Darwin

/// Optional runtime connection to the installed 3DxWare driver. No vendor SDK
/// binary or header is bundled with the app; absent drivers leave mouse control intact.
final class SpaceMouseNavigation {
    static let shared = SpaceMouseNavigation()
    private typealias Message = @convention(c) (UInt32, UInt32, UnsafeMutableRawPointer?) -> Void
    private typealias Device = @convention(c) (UInt32) -> Void
    private typealias Install = @convention(c) (Message?, Device?, Device?, Bool) -> Int16
    private typealias Register = @convention(c) (UInt32, UnsafeMutablePointer<UInt8>?, UInt16, UInt32) -> UInt16
    private typealias Control = @convention(c) (UInt16, UInt32, Int32, UnsafeMutablePointer<Int32>?) -> Int16
    private typealias Unregister = @convention(c) (UInt16) -> Void
    private typealias Cleanup = @convention(c) () -> Void
    private var library: UnsafeMutableRawPointer?
    private var client: UInt16 = 0
    private var control: Control?
    private var unregister: Unregister?
    private var cleanup: Cleanup?
    private var timer: Timer?
    private var axes = [Float](repeating: 0, count: 6)
    private var lastInput = Date.distantPast
    private var lastTick = Date()
    private weak var target: PreviewSCNView?
    private var observers: [NSObjectProtocol] = []
    private var attempted = false

    func focus(_ view: PreviewSCNView) {
        guard NSApp.isActive, view.window?.isKeyWindow == true else { return }
        start()
        if target !== view { axes = Array(repeating: 0, count: 6) }
        target = view
        if client != 0 { var result: Int32 = 0; _ = control?(client, 0x33646163, 0, &result) }
    }

    func release(_ view: PreviewSCNView) {
        if target === view { deactivate(); target = nil }
    }

    private func deactivate() {
        axes = Array(repeating: 0, count: 6)
        if client != 0 { var result: Int32 = 0; _ = control?(client, 0x33646463, 0, &result) }
    }

    private func start() {
        guard !attempted else { return }; attempted = true
        guard let library = dlopen("/Library/Frameworks/3DconnexionClient.framework/3DconnexionClient", RTLD_NOW | RTLD_LOCAL) else { return }
        self.library = library
        guard let i = dlsym(library, "SetConnexionHandlers"),
              let r = dlsym(library, "RegisterConnexionClient"),
              let c = dlsym(library, "ConnexionClientControl"),
              let u = dlsym(library, "UnregisterConnexionClient"),
              let e = dlsym(library, "CleanupConnexionHandlers") else { dlclose(library); self.library = nil; return }
        control = unsafeBitCast(c, to: Control.self)
        unregister = unsafeBitCast(u, to: Unregister.self)
        cleanup = unsafeBitCast(e, to: Cleanup.self)
        let callback: Message = { _, type, pointer in
            guard type == 0x33645352, let pointer else { return } // device state, packed ABI (2-byte alignment)
            let clientID = pointer.loadUnaligned(fromByteOffset: 2, as: UInt16.self)
            let command = pointer.loadUnaligned(fromByteOffset: 4, as: UInt16.self)
            guard command == 3 else { return }
            let values = (0..<6).map { pointer.loadUnaligned(fromByteOffset: 30 + $0 * 2, as: Int16.self) }
            DispatchQueue.main.async {
                let navigation = SpaceMouseNavigation.shared
                guard clientID == navigation.client else { return }
                navigation.axes = values.map { SpaceMouseNavigation.normalized($0) }
                navigation.lastInput = Date()
            }
        }
        guard unsafeBitCast(i, to: Install.self)(callback, nil, nil, false) == 0 else { return }
        var name = [UInt8]("Kernfield".utf8)
        name.insert(UInt8(name.count), at: 0)
        // Manual activation confines takeover to an active Kernfield viewer.
        client = name.withUnsafeMutableBufferPointer { unsafeBitCast(r, to: Register.self)(0x2B2B2B2B, $0.baseAddress, 1, 0x3F00) }
        guard client != 0 else { cleanup?(); return }
        timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.deactivate() })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.stop() })
    }

    static func normalized(_ value: Int16) -> Float {
        let magnitude = abs(Float(value))
        guard magnitude > 12 else { return 0 }
        return (value < 0 ? -1 : 1) * min(1, (magnitude - 12) / 338)
    }

    private func tick() {
        let now = Date()
        let dt = Float(min(0.05, max(0, now.timeIntervalSince(lastTick))))
        lastTick = now
        guard NSApp.isActive, let view = target, view.window?.isKeyWindow == true,
              !view.isHiddenOrHasHiddenAncestor,
              now.timeIntervalSince(lastInput) < 0.2, let camera = view.pointOfView,
              axes.contains(where: { $0 != 0 }) else { return }
        view.defaultCameraController.stopInertia()
        let pivot = view.defaultCameraController.target
        var center = SIMD3<Float>(Float(pivot.x), Float(pivot.y), Float(pivot.z))
        let q = camera.simdWorldOrientation
        let distance = max(0.001, simd_length(camera.simdWorldPosition - center))
        let speed = Float(UserDefaults.standard.double(forKey: "spaceMouse.speed"))
        let gain = speed > 0 ? min(5, speed) : 1
        // Device axes: X right, Y forward/back, Z up/down.
        let pan = q.act(SIMD3(-axes[0], axes[2], 0)) * distance * dt * gain
        center += pan
        let rotation = q * simd_quatf(angle: -axes[3] * dt * gain, axis: SIMD3(1, 0, 0))
            * simd_quatf(angle: axes[5] * dt * gain, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: -axes[4] * dt * gain, axis: SIMD3(0, 0, 1))
        let zoom = exp(-axes[1] * dt * gain)
        SCNTransaction.begin(); SCNTransaction.animationDuration = 0
        camera.simdWorldOrientation = simd_normalize(rotation)
        camera.simdWorldPosition = center + rotation.act(SIMD3(0, 0, distance * zoom))
        if camera.camera?.usesOrthographicProjection == true {
            camera.camera?.orthographicScale = max(0.0001, (camera.camera?.orthographicScale ?? 1) * Double(zoom))
        }
        view.defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
        SCNTransaction.commit()
    }

    func stop() {
        deactivate(); timer?.invalidate(); timer = nil
        if client != 0 { unregister?(client); client = 0; cleanup?() }
        // Keep the library mapped until process exit: queued native callbacks may still return through it.
    }
}
