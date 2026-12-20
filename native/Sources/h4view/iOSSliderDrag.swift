#if os(iOS)
import Foundation
import CoreGraphics
import H4Engine

/// A finger on a quantity bar's track (the recruit dialogs, the marketplace, the split dialog,
/// the volume bars of the options) drags the thumb: the bars take only clicks, and a touch that
/// moves becomes a drag, which the dialogs ignore. A press on the track between the arrows grabs
/// the bar; each move is then a click on the track at the finger's x (its y held on the bar), so
/// the count follows the finger. The arrows stay taps.
struct SliderGrab {
    /// The track between the arrows (canvas pixels) and the bar's middle line.
    let left: Float, right: Float, midY: Float
    let click: (Float, Float) -> Void
    /// The finger moved with the bar held (a press that stays put is the bar's own click).
    var moved = false
    func drag(to x: Float) { click(max(left, min(right - 1, x)), midY) }
}

extension Renderer {
    /// The track between a horizontal scrollbar's arrows.
    private func hTrack(_ r: UIRect) -> (Float, Float) {
        let f = kit?.file("control.horizontal_scroll")
        let lw = f.flatMap { MenuKit.find($0, "Up_Released")?.width } ?? 52, rw = f.flatMap { MenuKit.find($0, "Down_Released")?.width } ?? 56
        return (Float(r.x + lw), Float(r.x + r.w - rw))
    }
    private func grab(_ r: UIRect, _ x: Float, _ y: Float, click: @escaping (Float, Float) -> Void) -> SliderGrab? {
        guard r.contains(x, y) else { return nil }
        let (l, rt) = hTrack(r)
        guard x >= l, x < rt else { return nil }
        return SliderGrab(left: l, right: rt, midY: Float(r.y) + Float(r.h) / 2, click: click)
    }
    /// The recruit dialog's bar (town, map dwelling and caravan share t_recruit_dialog's place).
    private func recruitGrab(_ x: Float, _ y: Float, click: @escaping (Float, Float) -> Void) -> SliderGrab? {
        guard let d = ui?.dialog("recruit"), let bar = dLayer(d, "Scrollbar") else { return nil }
        let (ox, oy) = recruitOrigin
        return grab(UIRect(ox + bar.x, oy + bar.y, bar.width, bar.height), x, y, click: click)
    }

    /// The bar a press at (x, y) takes hold of, in the order the release's click looks at the dialogs.
    func sliderGrab(x: Float, y: Float) -> SliderGrab? {
        if let s = splitDialog {
            guard let d = splitLayout, let sc = splitScroll(s, d), DRect(sc.track.x, sc.bar.y, sc.track.w, sc.bar.h).contains(x, y) else { return nil }
            return SliderGrab(left: Float(sc.track.x), right: Float(sc.track.x + sc.track.w), midY: Float(sc.bar.y) + Float(sc.bar.h) / 2) { [weak self] x, y in
                self?.splitClick(x: x, y: y, drag: true)
            }
        }
        if mapRecruit != nil { return recruitGrab(x, y) { [weak self] x, y in self?.mapRecruitClick(x: x, y: y) } }
        if optionsOpen != nil, let kit = kit, let d = kit.file("dialog.options") {
            let (ox, oy) = optionsOrigin
            for k in 3..<OptionsView.sliders.count {   // the volumes (the speeds step by one: taps)
                guard let l = MenuKit.find(d, OptionsView.sliders[k].slot) else { continue }
                if let g = grab(UIRect(ox + l.x, oy + l.y, l.width, 41), x, y, click: { [weak self] x, y in self?.optionsClick(x: x, y: y) }) { return g }
            }
            return nil
        }
        if inCombat {
            guard !combatQuitOpen, combatOptions != nil, let kit = kit, let d = kit.file("dialog.combat.options") else { return nil }
            let (ox, oy) = combatOptionsOrigin
            for k in 0..<2 {   // the volumes (the combat speed steps by one)
                guard let l = MenuKit.find(d, CombatOptionsView.sliders[k].slot) else { continue }
                if let g = grab(UIRect(ox + l.x, oy + l.y, l.width, 41), x, y, click: { [weak self] x, y in _ = self?.combatOptionsClick(x: x, y: y) }) { return g }
            }
            return nil
        }
        if case .buy? = caravanUI { return recruitGrab(x, y) { [weak self] x, y in self?.caravanClick(x: x, y: y) } }
        if market != nil {
            guard let d = ui?.dialog("Marketplace"), let bar = d["Scrollbar"] else { return nil }
            let (ox, oy) = marketOrigin
            return grab(UIRect(ox + bar.x, oy + bar.y, bar.width, bar.height), x, y) { [weak self] x, y in self?.marketClick(x: x, y: y) }
        }
        if townOpen != nil, caravanUI == nil, case .recruit? = townDialog {
            return recruitGrab(x, y) { [weak self] x, y in _ = self?.townDialogClick(x: x, y: y) }
        }
        return nil
    }
}
#endif
