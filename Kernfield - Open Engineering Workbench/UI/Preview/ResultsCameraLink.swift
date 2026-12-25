//
//  ResultsCameraLink.swift
//  Kernfield - Open Engineering Workbench
//

import SceneKit
import simd

/// Keeps the cameras of several result windows together: whichever window is
/// turned, the others follow in the same frame.
final class ResultsCameraLink: NSObject, SCNSceneRendererDelegate {
    private struct Pose {
        var transform: simd_float4x4
        var isOrthographic: Bool
        var scale: Double
        var fieldOfView: CGFloat

        init?(_ node: SCNNode?) {
            guard let node, let camera = node.camera else { return nil }
            transform = node.simdWorldTransform
            isOrthographic = camera.usesOrthographicProjection
            scale = camera.orthographicScale
            fieldOfView = camera.fieldOfView
        }

        /// Storing a transform in a node and reading it back changes the last digits.
        func isClose(to other: Pose) -> Bool {
            guard isOrthographic == other.isOrthographic, abs(scale - other.scale) <= 1e-5 * max(abs(scale), 1e-12),
                  abs(fieldOfView - other.fieldOfView) < 1e-3 else { return false }
            let (a, b) = (transform.columns, other.transform.columns)
            let turn = max(simd_length(a.0 - b.0), simd_length(a.1 - b.1), simd_length(a.2 - b.2))
            let distance = max(simd_length(a.3 - b.3), 0), size = max(simd_length(SIMD3(a.3.x, a.3.y, a.3.z)), 1e-6)
            return turn < 1e-5 && distance < 1e-5 * size
        }
    }

    private final class Entry {
        weak var view: SCNView?
        var last: Pose?
        init(_ view: SCNView) { self.view = view }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    /// Off: every window keeps its own camera.
    var isOn = true

    func add(_ view: SCNView) {
        lock.lock()
        entries.removeAll { $0.view == nil || $0.view === view }
        let leader = entries.first?.view
        entries.append(Entry(view))
        lock.unlock()
        view.delegate = self
        if leader != nil { DispatchQueue.main.async { [weak self] in self?.align() } }
    }

    /// Runs on the render thread of each window.
    func renderer(_ renderer: any SCNSceneRenderer, updateAtTime time: TimeInterval) {
        guard let pose = Pose(renderer.pointOfView) else { return }
        lock.lock()
        let entry = entries.first { $0.view === renderer }
        let changed = entry.map { $0.last?.isClose(to: pose) != true } ?? false
        entry?.last = pose
        lock.unlock()
        guard changed, isOn, let view = renderer as? SCNView else { return }
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view else { return }
            self.follow(view)
        }
    }

    /// A closed window must not hand its camera to the next result.
    func remove(_ view: SCNView) {
        lock.lock()
        entries.removeAll { $0.view == nil || $0.view === view }
        lock.unlock()
    }

    /// All windows take the camera of the first one on screen.
    func align() {
        lock.lock()
        let views = entries.compactMap(\.view)
        lock.unlock()
        let first = views.first { $0.window != nil }
        if let first { follow(first) }
    }

    private func follow(_ leader: SCNView) {
        guard isOn, let pose = Pose(leader.pointOfView) else { return }
        lock.lock()
        let others = entries.filter { $0.view != nil && $0.view !== leader && $0.last?.isClose(to: pose) != true }
        for entry in others { entry.last = pose }
        lock.unlock()
        for entry in others {
            guard let view = entry.view, let node = view.pointOfView, let camera = node.camera else { continue }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            node.simdWorldTransform = pose.transform
            camera.usesOrthographicProjection = pose.isOrthographic
            camera.orthographicScale = pose.scale
            camera.fieldOfView = pose.fieldOfView
            view.defaultCameraController.target = leader.defaultCameraController.target
            SCNTransaction.commit()
        }
    }
}
