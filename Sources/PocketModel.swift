import SceneKit
import SwiftUI

/// A tappable area in PocketOS screen pixels (540 x 960), from play.json.
struct HotSpot: Decodable {
    let x: Double, y: Double, w: Double, h: Double
    let to: String
    func contains(_ p: CGPoint) -> Bool { p.x >= x && p.x <= x + w && p.y >= y && p.y <= y + h }
}
struct PlayMap: Decodable {
    let screens: [String: [HotSpot]]
    let `private`: Set<String>
    static let shared: PlayMap = {
        do { return try JSONDecoder().decode(PlayMap.self, from: Shared.data("play")) }
        catch { fatalError("Bad play.json: \(error)") }
    }()
}

enum PocketTap { case screen(CGPoint), homeKey, body }

/// The 3D Pocket. Shows bundled captures only: it never mirrors a real device.
struct PocketModel: UIViewRepresentable {
    let screen: String
    var pins = 0
    var dimPrivate = false
    var dimmed = false
    var handsOn = false
    var onTap: (PocketTap) -> Void = { _ in }
    var onHoldHome: () -> Void = {}

    func makeUIView(context: Context) -> PocketSceneView { PocketSceneView(handsOn: handsOn) }
    func updateUIView(_ view: PocketSceneView, context: Context) {
        view.onTap = onTap
        view.onHoldHome = onHoldHome
        view.show(screen, pins: pins, dimPrivate: dimPrivate, dimmed: dimmed)
    }
    static func dismantleUIView(_ view: PocketSceneView, coordinator: ()) { view.stop() }
}

final class PocketSceneView: SCNView, UIGestureRecognizerDelegate {
    var onTap: (PocketTap) -> Void = { _ in }
    var onHoldHome: () -> Void = {}

    private let handsOn: Bool
    private let pitchNode = SCNNode(), yawNode = SCNNode(), cameraNode = SCNNode(), screenNode = SCNNode()
    private var pitch = 0.0, yaw = 0.0, vPitch = 0.0, vYaw = 0.0
    private var link: CADisplayLink?
    private var shown = ""

    // Scene units are 1/100 of the design's points: body 172 x 316, screen 154 wide.
    private let bodyW = 1.72, bodyH = 3.16, depth = 0.16, screenW = 1.54, screenTop = 1.45
    private var screenH: Double { screenW * 960 / 540 }
    private var keyY: Double { (screenTop - screenH - bodyH / 2) / 2 }

    init(handsOn: Bool) {
        self.handsOn = handsOn
        super.init(frame: .zero, options: nil)
        backgroundColor = .clear
        isOpaque = false
        antialiasingMode = .multisampling4X
        scene = buildScene()
        pitch = restPitch; yaw = handsOn ? 0 : restYaw(near: 0)
        apply()

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.delegate = self
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 1.2
        addGestureRecognizer(pan)
        addGestureRecognizer(hold)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityLabel = "Pocket"
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func stop() { link?.invalidate(); link = nil }

    // MARK: Scene

    private func material(_ white: CGFloat, shine: CGFloat = 0.35) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .blinn
        m.diffuse.contents = UIColor(white: white, alpha: 1)
        m.specular.contents = UIColor(white: shine, alpha: 1)
        m.shininess = 0.35
        return m
    }

    private func light(_ type: SCNLight.LightType, _ intensity: CGFloat, at p: SCNVector3) -> SCNNode {
        let n = SCNNode()
        n.light = SCNLight()
        n.light?.type = type
        n.light?.intensity = intensity
        n.position = p
        n.look(at: SCNVector3Zero)
        return n
    }

    private func buildScene() -> SCNScene {
        let s = SCNScene()
        let rect = CGRect(x: -bodyW / 2, y: -bodyH / 2, width: bodyW, height: bodyH)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 0.15)
        path.flatness = 0.002
        let shape = SCNShape(path: path, extrusionDepth: depth)
        shape.chamferRadius = 0.025
        shape.materials = [material(0.13)]
        yawNode.addChildNode(SCNNode(geometry: shape))

        let plane = SCNPlane(width: screenW, height: screenH)
        let paper = SCNMaterial()
        paper.lightingModel = .constant
        plane.materials = [paper]
        screenNode.geometry = plane
        screenNode.position = SCNVector3(0, screenTop - screenH / 2, depth / 2 + 0.003)
        yawNode.addChildNode(screenNode)

        let ring = SCNTorus(ringRadius: 0.065, pipeRadius: 0.006)
        ring.materials = [material(0.5)]
        let key = SCNNode(geometry: ring)
        key.eulerAngles.x = .pi / 2
        key.position = SCNVector3(0, keyY, depth / 2)
        yawNode.addChildNode(key)

        let text = SCNText(string: "PocketOS", extrusionDepth: 0)
        text.font = .systemFont(ofSize: 11, weight: .semibold)
        text.flatness = 0.1
        text.materials = [material(0.42)]
        let mark = SCNNode(geometry: text)
        let (lo, hi) = mark.boundingBox
        mark.pivot = SCNMatrix4MakeTranslation((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, 0)
        mark.scale = SCNVector3(0.01, 0.01, 0.01)
        mark.eulerAngles.y = .pi
        mark.position = SCNVector3(0, 0, -depth / 2 - 0.003)
        yawNode.addChildNode(mark)

        pitchNode.addChildNode(yawNode)
        s.rootNode.addChildNode(pitchNode)
        s.rootNode.addChildNode(light(.ambient, 420, at: SCNVector3(0, 1, 0)))
        s.rootNode.addChildNode(light(.directional, 900, at: SCNVector3(-3, 4, 5)))
        s.rootNode.addChildNode(light(.directional, 500, at: SCNVector3(4, 1, 1)))
        s.rootNode.addChildNode(light(.directional, 400, at: SCNVector3(-3, 2, -5)))
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 24
        s.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode
        return s
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.height > 0, bounds.width > 0 else { return }
        let visible = max(bodyH * (handsOn ? 1.05 : 1.09), bodyW * 1.12 * bounds.height / bounds.width)
        cameraNode.position = SCNVector3(0, 0, visible / 2 / tan(12 * .pi / 180) + depth / 2)
    }

    func show(_ name: String, pins: Int, dimPrivate: Bool, dimmed: Bool) {
        let id = "\(name)/\(pins)/\(dimPrivate)/\(dimmed)"
        guard id != shown else { return }
        let changedScreen = !shown.isEmpty && !shown.hasPrefix(name + "/")
        shown = id
        accessibilityValue = name
        guard let paper = screenNode.geometry?.firstMaterial else { return }
        let image = Self.render(name, pins: pins, dimPrivate: dimPrivate)
        paper.multiply.contents = UIColor(white: dimmed ? 0.5 : 0.88, alpha: 1)
        guard changedScreen, !UIAccessibility.isReduceMotionEnabled else { paper.diffuse.contents = image; return }
        // E-paper refresh: black, white, then the page.
        paper.diffuse.contents = UIColor(white: 0.07, alpha: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
            if self?.shown == id { paper.diffuse.contents = UIColor(white: 0.9, alpha: 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
            if self?.shown == id { paper.diffuse.contents = image }
        }
    }

    static func render(_ name: String, pins: Int, dimPrivate: Bool) -> UIImage {
        let size = CGSize(width: 540, height: 960)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.9, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            guard name != "off" else { return }
            if let path = Bundle.main.path(forResource: "screen-\(name)", ofType: "png") {
                UIImage(contentsOfFile: path)?.draw(in: CGRect(origin: .zero, size: size))
            }
            if dimPrivate {
                UIColor(white: 0.93, alpha: 0.78).setFill()
                for s in PlayMap.shared.screens[name] ?? [] where PlayMap.shared.private.contains(s.to) {
                    UIBezierPath(rect: CGRect(x: s.x, y: s.y, width: s.w, height: s.h)).fill()
                }
            }
            UIColor(white: 0.09, alpha: 1).setFill()
            for i in 0..<pins { context.fill(CGRect(x: 32 + Double(i) * 41.4, y: 221, width: 20, height: 20)) }
        }
    }

    // MARK: Touch

    private func hit(_ g: UIGestureRecognizer) -> PocketTap? {
        guard let h = hitTest(g.location(in: self), options: nil).first else { return nil }
        let p = yawNode.convertPosition(h.worldCoordinates, from: nil)
        guard Double(p.z) > depth / 2 - 0.02 else { return .body }
        let x = (Double(p.x) + screenW / 2) / screenW * 540, y = (screenTop - Double(p.y)) / screenH * 960
        if (0...540).contains(x), (0...960).contains(y) { return .screen(CGPoint(x: x, y: y)) }
        return abs(Double(p.x)) < 0.25 && Double(p.y) < screenTop - screenH ? .homeKey : .body
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) { if let t = hit(g) { onTap(t) } }
    @objc private func held(_ g: UILongPressGestureRecognizer) {
        if g.state == .began, case .homeKey? = hit(g) { onHoldHome() }
    }

    /// On the home page, vertical swipes belong to the scroll view.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard !handsOn, let pan = g as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: self)
        return abs(v.x) > abs(v.y)
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let limit = handsOn ? 75.0 : 35.0
        switch g.state {
        case .began: stop()
        case .changed:
            let d = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            yaw += Double(d.x) * 0.55
            pitch = min(limit, max(-limit, pitch + Double(d.y) * 0.4))
            apply()
        case .ended, .cancelled:
            vYaw = min(16, max(-16, Double(g.velocity(in: self).x) * 0.55 / 60))
            vPitch = 0
            stop()
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
            l.add(to: .main, forMode: .common)
            link = l
        default: break
        }
    }

    // Momentum, then a spring back to a resting pose. Same constants as simulator/app.js.
    private var restPitch: Double { handsOn ? 0 : 7 }
    private func restYaw(near y: Double) -> Double {
        handsOn ? 180 * (y / 180).rounded() : -24 + 360 * ((y + 24) / 360).rounded()
    }
    @objc private func tick() {
        let target = restYaw(near: yaw), coasting = abs(vYaw) > 2.2
        vYaw = coasting ? vYaw * 0.975 : (vYaw + (target - yaw) * 0.02) * 0.84
        vPitch = (vPitch + (restPitch - pitch) * 0.02) * 0.84
        yaw += vYaw
        pitch += vPitch
        let settled = !coasting && abs(target - yaw) + abs(restPitch - pitch) + abs(vYaw) + abs(vPitch) < 0.05
        if settled || UIAccessibility.isReduceMotionEnabled {
            yaw = target; pitch = restPitch; vYaw = 0; vPitch = 0
            stop()
        }
        apply()
    }
    private func apply() {
        pitchNode.eulerAngles.x = Float(pitch * .pi / 180)
        yawNode.eulerAngles.y = Float(yaw * .pi / 180)
    }
}
