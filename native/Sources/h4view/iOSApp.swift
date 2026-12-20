#if os(iOS)
import UIKit
import AVFoundation
import UniformTypeIdentifiers
import MetalKit
import H4Engine

/// Where the iPhone app keeps the game data: the app's Documents folder, which the Files app shows
/// (UIFileSharingEnabled). The user copies the game's Data folder there (and, if wanted, its maps
/// folder beside it: the scenario list reads Documents/maps), or imports it with the picker below.
enum IOSData {
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    /// Documents/Data when the user put one there, else the copy a personal device build carries
    /// in the app bundle (GameData/Data, H4_BUNDLE_DATA=1 in make_ios.sh device), else Documents/Data.
    static var dataDirectory: URL {
        let own = documents.appendingPathComponent("Data")
        if FileManager.default.fileExists(atPath: own.appendingPathComponent("heroes4.h4r").path) { return own }
        if let b = Bundle.main.resourceURL?.appendingPathComponent("GameData/Data"),
           FileManager.default.fileExists(atPath: b.appendingPathComponent("heroes4.h4r").path) { return b }
        return own
    }
    static var archivePath: String { dataDirectory.appendingPathComponent("heroes4.h4r").path }
    static var isPresent: Bool { FileManager.default.fileExists(atPath: archivePath) }
}

final class IOSAppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        try? AVAudioSession.sharedInstance().setActive(true)
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        c.delegateClass = IOSSceneDelegate.self
        return c
    }
}

/// The one window, in the scene lifecycle (iOS 27 SDK apps must adopt it: the app-delegate
/// window alone traps at launch).
final class IOSSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        w.rootViewController = AppController.shared.controller
        w.makeKeyAndVisible()
        window = w
    }
}

/// The iPhone's counterpart of the mac's window controller (AppController.swift): the main menu
/// and a scenario take turns as the content of the one view controller.
final class AppController {
    static let shared = AppController()
    var initialArgs: [String] = []
    var initialCentre: (Int, Int)?
    let controller = GameViewController()
    private var pendingOpen: [String]?
    private var started = false

    static func isMenu(_ all: [String]) -> Bool { all.count == 2 || (all.count >= 3 && all[2] == "--menu") }

    /// The view controller is on screen: the first screen, or the data import screen.
    func start() {
        guard !started else { return }
        if !IOSData.isPresent { controller.showImport(); return }
        started = true
        show(initialArgs, first: true)
        if let spec = ProcessInfo.processInfo.environment["H4TOUCHBATTLE"], let m = controller.content as? MapView { m.startTouchTestBattle(spec) }
        if let script = ProcessInfo.processInfo.environment["H4TOUCHES"] { controller.runTouchScript(script) }
    }

    /// As on the mac: the screen changes on the next turn of the run loop.
    func open(_ all: [String]) {
        let first = pendingOpen == nil
        pendingOpen = [CommandLine.arguments[0]] + all
        guard first else { return }
        DispatchQueue.main.async { [self] in
            guard let a = pendingOpen else { return }
            pendingOpen = nil
            show(a)
        }
    }

    /// Quit: an iOS app does not end itself; from a game it goes back to the main menu.
    func quitRequested() {
        if controller.content is MapView { open([initialArgs[1], "--menu"]) }
    }

    private func show(_ all: [String], first: Bool = false) {
        leaveCurrent()
        if AppController.isMenu(all) {
            guard let v = try? MenuView(args: all, sound: gameSound) else { print("menu: cannot open the game data"); controller.showImport(); return }
            controller.install(v, aspect: CGSize(width: 1024, height: 768))
        } else {
            do {
                // the whole screen: the canvas is as wide as the screen (iOSWide.swift)
                controller.updateSafeInsets()
                let g = try makeGameView(all, size: controller.view.bounds.size, centre: first ? initialCentre : nil)
                controller.install(g.view, aspect: .zero)
            } catch {
                print("cannot start \(all.dropFirst()): \(error)")
                show([all[0], all[1], "--menu"]); return
            }
        }
        lap("screen up")
    }

    private func leaveCurrent() {
        if let m = controller.content as? MapView { m.teardown() }
        else if let m = controller.content as? MenuView { m.teardown() }
        controller.install(nil, aspect: .zero)
    }
}

/// One touch read as the mouse (the game's handlers stay the mac's):
/// - a tap is a left click at the point (move, press, release; two quick taps a double click);
/// - a press held still for 0.4 s is the right button, held until the finger lifts (the
///   right-click information boxes show while it is held);
/// - a drag is a left drag: what the press picked up is carried, else (on the map) the view pans.
/// The pointer (hover: highlights, status line) follows the finger.
/// A screen may instead take a touch for itself (touchDown true: the combat battlefield and its
/// sidebar, iOSCombatTouch.swift): its end comes to it at the point where it came down (a slide
/// changes nothing); a press held still is still the right button.
protocol TouchTarget: UIView {
    func touchMoved(_ p: CGPoint)
    func touchPressed(_ p: CGPoint)
    func touchDragged(_ p: CGPoint, by d: CGPoint)
    func touchReleased(_ p: CGPoint, clicks: Int)
    func touchHeld(_ p: CGPoint)
    func touchHoldEnded(_ p: CGPoint)
    func touchDown(_ p: CGPoint) -> Bool
    func touchLifted(_ p: CGPoint, slid: Bool)
    func touchAimCancelled()
    /// A finger resting on a press that drags (a quantity bar): the hold stays a left press.
    func touchHoldDrags(_ p: CGPoint) -> Bool
}
extension TouchTarget {
    func touchDown(_ p: CGPoint) -> Bool { false }
    func touchLifted(_ p: CGPoint, slid: Bool) {}
    func touchAimCancelled() {}
    func touchHoldDrags(_ p: CGPoint) -> Bool { false }
}

extension MapView: TouchTarget {
    /// A point of the view on the 1024x768 frame's own points (the frame sits `pointerShift`
    /// canvas pixels right on a wide screen, iOSWide.swift).
    func framePoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - CGFloat(renderer.pointerShift) * bounds.height / CGFloat(AdventureUI.height), y: p.y)
    }
    func event(_ p: CGPoint, _ d: CGPoint = .zero, clicks: Int = 1) -> PointerEvent {
        // the handlers take AppKit's bottom-left origin; a drag's distance in pixels, so the
        // map follows the finger (the mac's is in points: the trackpad's gearing)
        let f = framePoint(p)
        return PointerEvent(location: CGPoint(x: f.x, y: bounds.height - f.y), deltaX: d.x * contentScaleFactor, deltaY: d.y * contentScaleFactor, clickCount: clicks)
    }
    func touchMoved(_ p: CGPoint) { pointerMoved(event(p)) }
    func touchPressed(_ p: CGPoint) {
        let c = holdCanvas(p)
        sliderGrab = renderer.sliderGrab(x: c.0, y: c.1)
        pointerDown(event(p))
    }
    func touchDragged(_ p: CGPoint, by d: CGPoint) {
        pointerMoved(event(p))
        if sliderGrab != nil { sliderGrab?.moved = true; sliderGrab?.drag(to: holdCanvas(p).0); return }   // the bar's thumb follows the finger
        if renderer.inCombat, splitDialog == nil { return }   // the battlefield does not pan
        pointerDragged(event(p, d))
    }
    func touchReleased(_ p: CGPoint, clicks: Int) {
        if let g = sliderGrab {
            sliderGrab = nil
            if g.moved { return }   // the drag set the count already
        }
        pointerUp(event(p, clicks: clicks))
    }
    func touchHeld(_ p: CGPoint) {
        if renderer.inCombat { renderer.clearTouchPreview() }   // the creature window opens
        let c = holdCanvas(p)
        if renderer.holdSplit(x: c.0, y: c.1) { return }   // a stack splits (iOSSplitHold.swift)
        rightPointerDown(event(p))
    }
    func touchDown(_ p: CGPoint) -> Bool { combatTouchDown(p) }
    func touchLifted(_ p: CGPoint, slid: Bool) { combatTouchLifted(p, slid: slid) }
    func touchAimCancelled() { combatTouchCancelled() }
    func touchHoldEnded(_ p: CGPoint) { rightPointerUp(event(p)) }
    func touchHoldDrags(_ p: CGPoint) -> Bool {
        let c = holdCanvas(p)
        return renderer.sliderGrab(x: c.0, y: c.1) != nil
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { startTicking() }
    }
}

extension MenuView: TouchTarget {
    func touchMoved(_ p: CGPoint) { pointerMoved(canvasPoint(p)) }
    func touchPressed(_ p: CGPoint) { pointerDown(canvasPoint(p)) }
    func touchDragged(_ p: CGPoint, by d: CGPoint) { pointerMoved(canvasPoint(p)) }
    func touchReleased(_ p: CGPoint, clicks: Int) { pointerUp(canvasPoint(p), clickCount: clicks) }
    func touchHeld(_ p: CGPoint) { rightPointerDown(canvasPoint(p)) }
    func touchHoldEnded(_ p: CGPoint) { rightPointerUp() }
}

/// Full screen, landscape: the menu's 4:3 screen scaled to fit (dark at the sides); a scenario
/// fills the screen (its canvas widens, iOSWide.swift).
final class GameViewController: UIViewController, UIDocumentPickerDelegate {
    private(set) var content: TouchTarget?
    private var aspect = CGSize.zero
    private var importView: UIView?
    private var statusLabel: UILabel?

    override func loadView() {
        view = UIView()
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = false
    }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        AppController.shared.start()
    }

    func fitRect(_ aspect: CGSize) -> CGRect {
        let b = view.bounds
        guard aspect.width > 0, aspect.height > 0, b.width > 0, b.height > 0 else { return b }
        let s = min(b.width / aspect.width, b.height / aspect.height)
        let w = (aspect.width * s).rounded(.down), h = (aspect.height * s).rounded(.down)
        return CGRect(x: ((b.width - w) / 2).rounded(), y: ((b.height - h) / 2).rounded(), width: w, height: h)
    }
    func install(_ v: TouchTarget?, aspect: CGSize) {
        endTouch(cancelled: true)
        content?.removeFromSuperview()
        content = v
        self.aspect = aspect
        guard let v = v else { return }
        importView?.removeFromSuperview(); importView = nil
        v.frame = fitRect(aspect)
        v.isUserInteractionEnabled = false   // the touches come here (and go to the screen as the mouse)
        view.addSubview(v)
    }
    /// The unsafe insets in canvas pixels (768 to the screen's height).
    func updateSafeInsets() {
        let h = view.bounds.height
        guard h > 0 else { return }
        IOSWide.safeLeft = Float(view.safeAreaInsets.left * CGFloat(AdventureUI.height) / h)
        IOSWide.safeRight = Float(view.safeAreaInsets.right * CGFloat(AdventureUI.height) / h)
    }
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateSafeInsets()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSafeInsets()
        if let v = content { v.frame = fitRect(aspect) }
        importView?.frame = view.bounds
    }

    // MARK: touches -> mouse

    private enum Phase { case pending, dragging, holding }
    /// The screen takes this touch for itself (TouchTarget.touchDown).
    private var aiming = false
    private var touch: UITouch?
    private var phase = Phase.pending
    private var start = CGPoint.zero, last = CGPoint.zero
    private var holdTimer: Timer?
    private var lastTap: (time: Date, at: CGPoint)?
    /// How far a finger may wander before a press becomes a drag (points).
    private let slop: CGFloat = 10

    private func point(_ t: UITouch) -> CGPoint {
        guard let v = content else { return .zero }
        let p = t.location(in: v)
        return CGPoint(x: min(max(p.x, 0), v.bounds.width - 1), y: min(max(p.y, 0), v.bounds.height - 1))
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, let t = touches.first, content != nil else { return }
        touch = t
        began(point(t))
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        moved(point(t))
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        last = point(t)
        endTouch(cancelled: false)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        endTouch(cancelled: true)
    }
    private var active: Bool { touch != nil || scripted }
    private func began(_ p: CGPoint) {
        guard let v = content else { return }
        phase = .pending
        start = p; last = p
        aiming = v.touchDown(p)
        if !aiming { v.touchMoved(p) }
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            guard let self = self, self.phase == .pending, let v = self.content else { return }
            if !self.aiming, v.touchHoldDrags(self.start) {   // a resting finger on a bar: it drags from here
                self.phase = .dragging
                v.touchPressed(self.start)
                return
            }
            self.phase = .holding
            v.touchHeld(self.start)
        }
    }
    private func moved(_ p: CGPoint) {
        guard let v = content else { return }
        switch phase {
        case .pending:
            guard hypot(p.x - start.x, p.y - start.y) > slop else { return }
            holdTimer?.invalidate(); holdTimer = nil
            phase = .dragging
            if aiming { break }
            v.touchPressed(start)
            v.touchDragged(p, by: CGPoint(x: p.x - start.x, y: p.y - start.y))
        case .dragging:
            if !aiming { v.touchDragged(p, by: CGPoint(x: p.x - last.x, y: p.y - last.y)) }
        case .holding:
            break
        }
        last = p
    }

    /// H4TOUCHES (simctl launch with SIMCTL_CHILD_H4TOUCHES): scripted touches for checking the
    /// mapping without a finger, in canvas pixels (768 high; as wide as the screen): "wait 2;tap
    /// 512,384;dtap 512,384;hold 100,200 1.5;drag 300,300 500,400 [seconds]" (steps 1 s apart unless a wait says
    /// otherwise); "@512,384" is on the 1024x768 frame's pixels instead (wherever it sits now), "#3"
    /// the battle unit 3's body.
    private var scripted = false
    func runTouchScript(_ script: String) {
        var steps = script.split(separator: ";").map { $0.split(separator: " ").map(String.init) }
        func pt(_ s: String) -> CGPoint {
            // "#3": the centre of battle unit 3 (on the frame)
            if s.hasPrefix("#"), let id = Int(s.dropFirst()), let m = content as? MapView, let u = m.renderer.combat?.battle?.units.first(where: { $0.id == id }) {
                let (x, y) = CombatScreen.point(u.centre.0, u.centre.1)
                return pt("@\(x),\(y - 20)")
            }
            let framed = s.hasPrefix("@")
            let c = s.drop { $0 == "@" }.split(separator: ",").compactMap { Double($0) }
            let k = (content?.bounds.height ?? 768) / 768
            let dx = framed ? Double((content as? MapView)?.renderer.pointerShift ?? 0) : 0
            return CGPoint(x: ((c.first ?? 0) + dx) * k, y: (c.count > 1 ? c[1] : 0) * k)
        }
        func next() {
            guard !steps.isEmpty else { return }
            let s = steps.removeFirst()
            var after = 1.0
            switch s.first {
            case "wait": after = Double(s.count > 1 ? s[1] : "1") ?? 1
            case "tap" where s.count > 1:
                scripted = true; began(pt(s[1])); last = pt(s[1]); endTouch(cancelled: false); scripted = false
            case "dtap" where s.count > 1:   // a double tap
                scripted = true; began(pt(s[1])); last = pt(s[1]); endTouch(cancelled: false); scripted = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
                    scripted = true; began(pt(s[1])); last = pt(s[1]); endTouch(cancelled: false); scripted = false
                }
            case "hold" where s.count > 1:
                let held = Double(s.count > 2 ? s[2] : "1") ?? 1
                scripted = true; began(pt(s[1]))
                DispatchQueue.main.asyncAfter(deadline: .now() + held) { [self] in endTouch(cancelled: false); scripted = false }
                after = held + 1
            case "drag" where s.count > 2:
                let a = pt(s[1]), b = pt(s[2]), secs = Double(s.count > 3 ? s[3] : "0.3") ?? 0.3
                scripted = true; began(a)
                for k in 1...10 {
                    let t = CGFloat(k) / 10
                    DispatchQueue.main.asyncAfter(deadline: .now() + secs / 10 * Double(k)) { [self] in moved(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + secs + 0.1) { [self] in endTouch(cancelled: false); scripted = false }
                after = max(1, secs + 0.6)
            default: break
            }
            print("touch script: \(s.joined(separator: " "))")
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { next() }
        }
        next()
    }
    private func endTouch(cancelled: Bool) {
        holdTimer?.invalidate(); holdTimer = nil
        defer { touch = nil; phase = .pending; aiming = false }
        guard active, let v = content else { return }
        if aiming, phase != .holding {
            if cancelled { v.touchAimCancelled() } else { v.touchLifted(start, slid: phase == .dragging) }
            return
        }
        switch phase {
        case .pending:
            guard !cancelled else { return }
            let now = Date()
            let double = lastTap.map { now.timeIntervalSince($0.time) < 0.35 && hypot($0.at.x - start.x, $0.at.y - start.y) < 24 } ?? false
            lastTap = double ? nil : (now, start)
            v.touchMoved(start)
            v.touchPressed(start)
            v.touchReleased(start, clicks: double ? 2 : 1)
        case .dragging:
            v.touchReleased(last, clicks: 1)
        case .holding:
            v.touchHoldEnded(last)
        }
    }

    // MARK: no data yet: the import screen

    func showImport() {
        importView?.removeFromSuperview()
        let box = UIView(frame: view.bounds)
        box.backgroundColor = .black
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .body)
        label.text = """
            H4 Remake needs the original game's data.

            Copy the game's "Data" folder (with heroes4.h4r) into this app's folder \
            ("On My iPhone > H4 Remake") with the Files app, or import it here. \
            The game's "maps" folder may go beside it for the single scenarios.
            """
        let status = UILabel()
        status.textAlignment = .center
        status.textColor = .lightGray
        status.font = .preferredFont(forTextStyle: .footnote)
        status.numberOfLines = 0
        statusLabel = status
        var pick = UIButton.Configuration.filled(); pick.title = "Import Data Folder…"
        let pickButton = UIButton(configuration: pick, primaryAction: UIAction { [weak self] _ in self?.pickFolder() })
        var again = UIButton.Configuration.gray(); again.title = "Check Again"
        let againButton = UIButton(configuration: again, primaryAction: UIAction { [weak self] _ in
            if IOSData.isPresent { AppController.shared.start() } else { self?.statusLabel?.text = "No Data/heroes4.h4r in the app's Documents folder yet." }
        })
        let buttons = UIStackView(arrangedSubviews: [pickButton, againButton])
        buttons.spacing = 16
        let stack = UIStackView(arrangedSubviews: [label, buttons, status])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: box.centerXAnchor), stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: box.safeAreaLayoutGuide.widthAnchor, constant: -40),
        ])
        view.addSubview(box)
        importView = box
    }
    private func pickFolder() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let picked = urls.first else { return }
        statusLabel?.text = "Copying…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = GameViewController.importData(from: picked)
            DispatchQueue.main.async { [weak self] in
                if let error = result { self?.statusLabel?.text = error }
                else { self?.statusLabel?.text = "Imported."; AppController.shared.start() }
            }
        }
    }
    /// Copy the picked folder in: the Data folder itself, or the game folder holding Data (and maps).
    /// Nil when it worked, else what went wrong.
    static func importData(from picked: URL) -> String? {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        var copies: [(URL, URL)] = []
        if fm.fileExists(atPath: picked.appendingPathComponent("heroes4.h4r").path) {
            copies.append((picked, IOSData.dataDirectory))
        } else if fm.fileExists(atPath: picked.appendingPathComponent("Data/heroes4.h4r").path) {
            copies.append((picked.appendingPathComponent("Data"), IOSData.dataDirectory))
            let maps = picked.appendingPathComponent("maps")
            if fm.fileExists(atPath: maps.path) { copies.append((maps, IOSData.documents.appendingPathComponent("maps"))) }
        } else {
            return "That folder has no heroes4.h4r (pick the game's Data folder or the folder holding it)."
        }
        do {
            for (from, to) in copies {
                if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
                try fm.copyItem(at: from, to: to)
            }
        } catch { return "Copying failed: \(error.localizedDescription)" }
        return nil
    }
}
#endif
