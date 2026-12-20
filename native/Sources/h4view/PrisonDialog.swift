import Foundation
import H4Engine

/// The town's prison window (0x8a68c0, size 0x168; layers dialog.prison, cached at 0xad0200, and
/// the small flags icons.flags.38, 0xac08a0). It works on a copy of the prison taken when it
/// opens (town+0x158 -> window+0x150): on the left a column of up to seven prisoners
/// ("imprisoned_heroes", 0x8a7df0: vertical_top / vertical_middle / vertical_bottom ring pieces of
/// layers.creature_rings, the _highlight one for the chosen hero, each with the hero's portrait),
/// the flag of the player each was taken from beside it ("hero_%i_flag", 0x8a8570), a scrollbar
/// when there are more than seven ("scrollbar", 0x83ac10; scrolling keeps the chosen row, 0x8a8b70);
/// on the right the chosen hero (0x8a8790): "hero_portrait", the big flag "hero_flag", "hero_name",
/// "hero_class" and "hero_level" ("class_level.dialog", %level), centred text windows in the font
/// of their boxes' height (0x875bc0); the title "town_prison_prison_title.misc"; and the
/// "close_button" (button "ok"). A click on a prisoner chooses it (0x8a8b50).
struct PrisonView {
    let town: Int
    let list: [Prisoner]
    var top = 0
    var selected = 0
}

extension Renderer {
    var prisonLayout: LayerFile? { dFile("dialog.Prison") }
    static let prisonRows = 7

    /// The town screen's prison building was clicked (0x8b8680): the viewing player frees what it
    /// can when it owns the town or is on its owner's team (0x897790), then the window opens --
    /// or, with nobody held, only "town_prison_no_prisoners.misc" shows (0x8a6b98).
    func openPrison(_ i: Int) {
        guard let g = game, g.towns.indices.contains(i) else { return }
        let viewer = g.map.humanColour, owner = g.townOwner(g.towns[i])
        var message: String? = nil
        if owner == viewer || (owner != nil && g.team(of: owner!) == g.team(of: viewer)) {
            message = g.freePrisoners(town: i).message
        }
        let open: () -> Void = { [weak self] in
            guard let self = self, let g = self.game else { return }
            let list = g.towns[i].prisoners
            if list.isEmpty { self.prompt = (self.text("town_prison_no_prisoners.misc", "The prison cells are empty."), false, nil); return }
            self.prison = PrisonView(town: i, list: list)
        }
        if let m = message { prompt = (m, false, open) } else { open() }
    }

    var prisonOrigin: (Int, Int) {
        let bg = dLayer(prisonLayout, "Background")
        return ((AdventureUI.width - (bg?.width ?? 565)) / 2, (AdventureUI.height - (bg?.height ?? 566)) / 2)   // [I: centred]
    }

    /// A row's frame origin: the column's top-left moved down by the middle piece's height per row [I].
    func prisonRowOrigin(_ d: LayerFile, _ k: Int) -> (Int, Int)? {
        guard let r = dRect(d, "Imprisoned_Heroes") else { return nil }
        let pitch = dLayer(dFile("creature_rings"), "Vertical_Middle")?.height ?? 59
        return (r.x, r.y + k * pitch)
    }

    func prisonQuads() -> [Quad] {
        guard let v = prison, let g = game, let ui = ui, let d = prisonLayout else { return [] }
        let (ox, oy) = prisonOrigin
        let tag = "prison"
        var out = dImage(d, tag, "Background", ox, oy)
        if let r = dRect(d, "Title") { out += dText(text("town_prison_prison_title.misc", "Prison"), r, font: dFont(r.h), vcentre: true, ox, oy) }
        if let r = dRect(d, "Close_Button") { out += townButton("ok", x: ox + r.x, y: oy + r.y) }
        let rings = dFile("creature_rings"), flags38 = dFile("icons.flags.38"), flags55 = dFile("icons.flags.55")
        func colour(_ p: Int) -> String { AdventureUI.playerColourNames[min(5, max(0, p))] }
        let shown = min(Renderer.prisonRows, v.list.count - v.top)
        for k in 0..<max(0, shown) {
            let n = v.top + k, p = v.list[n]
            guard let (fx, fy) = prisonRowOrigin(d, k) else { break }
            let piece = k == 0 ? "Vertical_Top" : k == shown - 1 ? "Vertical_Bottom" : "Vertical_Middle"
            if let pl = ui.portrait(keyword: p.hero.keyword, alignment: p.hero.alignment), let box = dLayer(rings, "portrait") {
                out.append(Quad(texture: uiTexture("icon|\(pl.name)", { pl.bitmap }), x: ox + fx + box.x + (box.width - pl.width) / 2,
                                y: oy + fy + box.y + (box.height - pl.height) / 2, w: pl.width, h: pl.height))
            }
            out += dImageOffset(dLayer(rings, n == v.selected ? piece + "_Highlight" : piece) ?? dLayer(rings, piece), "prisonring", x: ox + fx, y: oy + fy)
            if let f = dRect(d, "Hero_\(k + 1)_Flag") { out += dImageOffset(dLayer(flags38, colour(p.player)), "flag38", x: ox + f.x, y: oy + f.y) }
        }
        if v.list.count > Renderer.prisonRows, let kit = kit, let s = dRect(d, "Scrollbar") {
            out += quads(kit.vScrollbar(ox + s.x, oy + s.y, s.h, first: v.top, visible: Renderer.prisonRows, total: v.list.count))
        }
        if v.list.indices.contains(v.selected) {
            let p = v.list[v.selected], h = p.hero
            if let r = dRect(d, "Hero_Portrait"), let pl = ui.portrait(keyword: h.keyword, alignment: h.alignment, size: 82) {
                out.append(Quad(texture: uiTexture("icon|\(pl.name)", { pl.bitmap }), x: ox + r.x + (r.w - pl.width) / 2, y: oy + r.y + (r.h - pl.height) / 2, w: pl.width, h: pl.height))
            }
            if let r = dRect(d, "Hero_Flag") { out += dImageOffset(dLayer(flags55, colour(p.player)), "flag55", x: ox + r.x, y: oy + r.y) }
            if let r = dRect(d, "Hero_Name") { out += dText(h.name, r, font: dFont(r.h), vcentre: true, ox, oy) }
            if let r = dRect(d, "Hero_Class") {
                let k = h.classKeyword
                out += dText(g.tables?.strings[k] ?? k.split(separator: "_").map { $0.capitalized }.joined(separator: " "), r, font: dFont(r.h), vcentre: true, ox, oy)
            }
            if let r = dRect(d, "Hero_Level") {
                out += dText(text("class_level.dialog", "Level %level").replacingOccurrences(of: "%level", with: "\(h.level)"), r, font: dFont(r.h), vcentre: true, ox, oy)
            }
        }
        return out
    }

    /// A click in the prison window: close, the scrollbar, or a prisoner.
    func prisonClick(x: Float, y: Float) {
        guard var v = prison, let d = prisonLayout else { return }
        let (ox, oy) = prisonOrigin
        if let r = dRect(d, "Close_Button"), townButtonHit("ok", x: ox + r.x, y: oy + r.y, x, y) { prison = nil; return }
        if v.list.count > Renderer.prisonRows, let kit = kit, let s = dRect(d, "Scrollbar"), let dir = kit.vScrollbarHit(ox + s.x, oy + s.y, s.h, x, y) {
            let row = v.selected - v.top
            v.top = max(0, min(v.list.count - Renderer.prisonRows, v.top + dir))
            v.selected = min(v.list.count - 1, v.top + row)   // 0x8a8b70: the chosen row stays
            prison = v; return
        }
        let pitch = dLayer(dFile("creature_rings"), "Vertical_Middle")?.height ?? 59
        if let r = dRect(d, "Imprisoned_Heroes"), r.offset(ox, oy).contains(x, y) {
            let k = (Int(y) - oy - r.y) / max(1, pitch)
            if k >= 0, k < Renderer.prisonRows, v.top + k < v.list.count { v.selected = v.top + k; prison = v }
        }
    }
}
