import Foundation
import Metal
import H4Engine

/// The combat screen (combat_ui_spec.md): the battlefield clipped to battle_scene (0,0)-(885,768),
/// the grid and movement shading overlays, the units with their ground marks and labels, the
/// floating messages, then the frame (Background, Border), the buttons and the side panel.
extension Renderer {
    typealias RGB = (UInt8, UInt8, UInt8)
    /// The font cache (0x875bc0): table 0xa84798 holds one nominal height per loaded font, in the
    /// order of the 14 font.Prose_Antique files (10, 12, ..., 36); a size picks the font whose value
    /// is the largest no bigger than it (9 -> Prose_Antique.10, 23 -> .24, 30 -> .32).
    static let proseHeights = [9, 11, 12, 14, 16, 18, 20, 23, 25, 27, 29, 30, 33, 34]
    func proseFont(_ n: Int) -> H4Font {
        ui!.font(n)   // 0x875bc0's slot table (AdventureUI.fontSlots)
    }
    /// A text window (t_text_window 0x8859f0): word-wrapped to its width, left or centred
    /// (+0xc4), top-aligned or centred vertically as a block (+0xd4); black unless told, the halo
    /// only when one is given (0x886b10).
    func textWindow(_ s: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, font f: H4Font, centre: Bool = true, vcentre: Bool = false,
                    colour: RGB = (0, 0, 0), halo: RGB? = nil) -> [Quad] {
        guard !s.isEmpty else { return [] }
        let lines = s.components(separatedBy: "\n").flatMap { AdventureUI.wrap($0, font: f, width: w) }
        var top = y
        if vcentre, lines.count * f.lineHeight < h { top = y + (h - lines.count * f.lineHeight) / 2 }
        var out: [Quad] = []
        let hk = halo.map { "\($0.0).\($0.1).\($0.2)" } ?? "-"
        for (k, line) in lines.enumerated() where !line.isEmpty {
            let lw = f.measure(line)
            let lx = centre ? x + max(0, (w - lw) / 2) : x
            out.append(Quad(texture: uiTexture("tw|\(f.size)|\(colour.0).\(colour.1).\(colour.2)|\(hk)|\(line)", { f.render(line, colour: colour, halo: halo) }),
                            x: lx, y: top + k * f.lineHeight, w: lw, h: f.size))
        }
        return out
    }
    func textWindow(_ s: String, in l: UILayer?, _ ox: Int = 0, _ oy: Int = 0, font f: H4Font, centre: Bool = true, vcentre: Bool = false,
                    colour: RGB = (0, 0, 0), halo: RGB? = nil) -> [Quad] {
        guard let l = l else { return [] }
        return textWindow(s, ox + l.x, oy + l.y, l.width, l.height, font: f, centre: centre, vcentre: vcentre, colour: colour, halo: halo)
    }
    /// A layer by name, whatever the case (0x58e950).
    func layer(_ d: LayerFile?, _ name: String) -> UILayer? {
        guard let d = d else { return nil }
        return d[name] ?? d.layers.first { $0.name.lowercased() == name.lowercased() }
    }
    /// A layer drawn at a point, optionally scaled (0x58fa40's scaled layer cache).
    func image(_ l: UILayer, key: String, _ x: Int, _ y: Int, scale s: Float = 1) -> Quad {
        Quad(texture: uiTexture(key, { l.bitmap }), x: x, y: y, w: max(1, Int(Float(l.width) * s)), h: max(1, Int(Float(l.height) * s)))
    }

    /// The sprite of a combat actor's state for a facing, loaded on demand.
    func combatSprite(_ cs: CombatScreen, actor: String, state: String, facing: String) -> (Sprite, String)? {
        guard let a = cs.actor(actor), let r = resolver else { return nil }
        var entry = a.sequenceEntry(state: state, facing: facing)
        if entry == nil || r.entry(entry!) == nil {   // fall back to the standing frame
            entry = a.sequenceEntry(state: "base_frame", facing: facing) ?? a.sequenceEntry(state: "fidget", facing: facing)
        }
        guard let e = entry, let real = r.entry(e) else { return nil }
        if cs.actorSprites[real] == nil { cs.actorSprites[real] = try? Sprite(data: r.archive.payload(real)) }
        guard let s = cs.actorSprites[real] else { return nil }
        return (s, real)
    }

    /// Quads of the combat screen.
    func combatQuads(now: Date) -> [Quad] {
        unitHeads = []
        guard let cs = combat, let b = cs.battle, ui != nil, let f = cs.field else { return [] }
        var out: [Quad] = []
#if os(iOS)
        validateTouchPreview(cs, b)
#endif
        let sc = CombatScreen.sceneScale
        // the ground: a ship's backdrop, or the terrain's tiles
        if let bd = f.backdrop, bd.kind != 4 {
            out.append(Quad(texture: uiTexture("battlefield|\(cs.fieldName)", { bd.bitmap }), x: 0, y: 0, w: Int(Float(bd.width) * sc), h: Int(Float(bd.height) * sc)))
        } else if let patch = cs.groundPatch(terrain: f.terrain, variant: f.variant, alt: 1) {
            // the terrain's 64x32 tiles, each covering 2x2 combat cells, continuous as on the map
            let n = Battlefield.size / 2 + 1
            for ax in 0..<n { for ay in 0..<n {
                let (px, py) = CombatScreen.point(Float(2 * ax + 1), Float(2 * ay + 1))
                if px < -40 || py < -30 || px > 925 || py > 800 { continue }
                let row = ax + ay, colI = (ay - ax - (((ax + ay) % 2) + 2) % 2) / 2
                let ti = ((((row % 6) + 6) % 6) + 2) * 10 + ((((colI % 6) + 6) % 6) + 2)
                let tex = uiTexture("ground|\(f.terrain)|\(f.variant)|\(ti)", { patch.tile(row: row, col: colI) })
                out.append(Quad(texture: tex, x: Int(px - 32 * sc), y: Int(py - 16 * sc), w: Int(64 * sc) + 1, h: Int(32 * sc) + 1))
            } }
        }
        // the decks (images with alpha) in list order, the upper ship first (0x62af00)
        for (k, bd) in [f.backdrop, f.overlay].enumerated() {
            guard let bd = bd, bd.kind == 4 else { continue }
            out.append(Quad(texture: uiTexture("battlefield|\(cs.fieldName)|\(k)", { bd.bitmap }), x: Int(Float(bd.x) * sc), y: Int(Float(bd.y) * sc), w: Int(Float(bd.width) * sc), h: Int(Float(bd.height) * sc)))
        }
        // a citadel's or castle's moat: terrain cells x 50...53 down the whole field (water tiles)
        if !f.moat.isEmpty, let water = cs.groundPatch(terrain: 0, variant: 0, alt: 1) {
            for ax in 25...26 { for ay in 0..<(Battlefield.size / 2 + 1) {
                let (px, py) = CombatScreen.point(Float(2 * ax + 1), Float(2 * ay + 1))
                if px < -40 || py < -30 || px > 925 || py > 800 { continue }
                let ti = 22 + (ay % 5)
                out.append(Quad(texture: uiTexture("moat|\(ti)", { water.tiles[min(ti, water.tiles.count - 1)] }), x: Int(px - 32 * sc), y: Int(py - 16 * sc), w: Int(64 * sc) + 1, h: Int(32 * sc) + 1))
            } }
        }
        // the grid (option show_combat_grid, off by default; 0x588b60): table.combat_grid_colors per terrain, cell (x, y) in
        // colour [(x + y) & 1] (0 the odd entry, 1 the even), cells an obstacle blocks untinted; the
        // overlay's level n of 15
        if showCombatGrid {
            let key = f.backdrop != nil ? "water" : (CombatScreen.terrainKeys[f.terrain] ?? "grass")
            let tint = cs.gridColors?.byTerrain[key] ?? GridColors.Entry(alpha: 4, odd: nil, even: (12, 36, 12))
            let alpha = UInt8(min(255, tint.alpha * 255 / 15))
            var cells: [Int: UInt32] = [:]
            for x in 0..<Battlefield.size { for y in 0..<Battlefield.size where Battlefield.onField(x, y) && b.field.isOpen(x, y) {
                guard let c = (x + y) & 1 == 0 ? tint.odd : tint.even else { continue }
                cells[Battle.key(x, y)] = Renderer.rgba(c.0, c.1, c.2, alpha)
            } }
            out.append(fieldOverlay("grid", cells))
        }
        // the movement shadow (show_combat_movement_shading, 0x57bae0; combat_shading_spec 2): only
        // while the active stack waits for the player's orders (also while a spell is aimed), the
        // cells of every place it can move to this turn, its own cells not, in (50,50,200) at the
        // shader's level 5 of 15; a right-pressed stack's instead while its window is open and 3 s after
        if showMovementShading, let id = cs.shadowedUnit(now: now) {
            let c = Renderer.rgba(50, 50, 200, UInt8(5 * 255 / 15))
            out.append(fieldOverlay("shadow", Dictionary(uniqueKeysWithValues: b.movementShadow(b.unit(id)).map { ($0, c) })))
        }
#if os(iOS)
        out += touchPreviewGround()   // a touch's aimed place (no pointer on a phone)
#endif
        // obstacles and units, back to front
        var drawn: [(Float, [Quad])] = []
        for o in f.obstacles {
            guard let s = cs.obstacleSprite(o.name), let fr = s.frames.first else { continue }
            // the sprite's origin is the footprint's top vertex, as for adventure objects
            let (px, py) = CombatScreen.point(Float(o.x), Float(o.y))
            var q: [Quad] = []
            if let sh = s.shadow(for: fr) { q.append(Quad(texture: texture(for: sh, of: o.name), x: Int(px + Float(s.origin.x + Int32(sh.box.left)) * sc), y: Int(py + Float(s.origin.y + Int32(sh.box.top)) * sc), w: Int(Float(sh.bitmap.width) * sc), h: Int(Float(sh.bitmap.height) * sc))) }
            q.append(Quad(texture: texture(for: fr, of: o.name), x: Int(px + Float(s.origin.x + Int32(fr.box.left)) * sc), y: Int(py + Float(s.origin.y + Int32(fr.box.top)) * sc), w: Int(Float(fr.bitmap.width) * sc), h: Int(Float(fr.bitmap.height) * sc)))
            drawn.append((o.w * o.h > 9 ? CombatScreen.point(Float(o.x) + Float(o.w) / 2, Float(o.y) + Float(o.h) / 2).1 : py - 1, q))
        }
        // the ground spells made: Smoke's cloud (its frames in turn, INFERRED 100 ms each), Rock Growth's
        // rock fading in (alpha 0...15, 75 ms a step)
        for o in cs.spellObstacles {
            guard let s = cs.obstacleSprite(o.name) else { continue }
            let tl = s.timeline
            let fr: SpriteImage?, sh: SpriteImage?
            if tl.isEmpty { fr = s.frames.first; sh = fr.flatMap { s.shadow(for: $0) } }
            else { let e = tl[Int(max(0, now.timeIntervalSince(o.since)) / 0.1) % tl.count]; fr = e.frame; sh = e.shadow }
            guard let fr else { continue }
            let alpha: Float = o.fadeIn ? Float(min(15, max(0, Int(now.timeIntervalSince(o.since) / 0.075)))) / 15 : 1
            let (px, py) = CombatScreen.point(Float(o.x), Float(o.y))
            var q: [Quad] = []
            if let sh { q.append(Quad(texture: texture(for: sh, of: o.name), x: Int(px + Float(s.origin.x + Int32(sh.box.left)) * sc), y: Int(py + Float(s.origin.y + Int32(sh.box.top)) * sc), w: Int(Float(sh.bitmap.width) * sc), h: Int(Float(sh.bitmap.height) * sc), alpha: alpha)) }
            q.append(Quad(texture: texture(for: fr, of: o.name), x: Int(px + Float(s.origin.x + Int32(fr.box.left)) * sc), y: Int(py + Float(s.origin.y + Int32(fr.box.top)) * sc), w: Int(Float(fr.bitmap.width) * sc), h: Int(Float(fr.bitmap.height) * sc), alpha: alpha))
            drawn.append((CombatScreen.point(Float(o.x) + Float(o.w) / 2, Float(o.y) + Float(o.h) / 2).1, q))
        }
        // the castle gate, in its state (intact, light_damage, heavy_damage, destroyed), lowered for a
        // defender walking through, or collapsing once broken
        if let g = gateFrame(cs, b, now: now) {
            var q: [Quad] = []
            if let sh = g.shadow { q.append(Quad(texture: texture(for: sh, of: g.name), x: Int(g.px + Float(g.sprite.origin.x + Int32(sh.box.left)) * sc), y: Int(g.py + Float(g.sprite.origin.y + Int32(sh.box.top)) * sc), w: Int(Float(sh.bitmap.width) * sc), h: Int(Float(sh.bitmap.height) * sc))) }
            if g.frame.bitmap.width > 0 { q.append(Quad(texture: texture(for: g.frame, of: g.name), x: Int(g.px + Float(g.sprite.origin.x + Int32(g.frame.box.left)) * sc), y: Int(g.py + Float(g.sprite.origin.y + Int32(g.frame.box.top)) * sc), w: Int(Float(g.frame.bitmap.width) * sc), h: Int(Float(g.frame.bitmap.height) * sc))) }
            drawn.append((g.depth, q))
        }
        let labels = combatLabels(cs, b, now: now)
        // the area spell being aimed: every stack it would take in gets its target shadow (0x717b40)
        var targetedSet: Set<Int> = combatTarget.map { [$0] } ?? []
        if let area = combatArea { targetedSet.formUnion(area) }
        // every unit, the dead too: a dead stack stays on the field as the last frame of its
        // die sequence (the combat actor has no other corpse state), under the living
        for u in b.units where !cs.hidden.contains(u.id) {
            let pos = cs.unitPos[u.id] ?? cs.shownPos[u.id] ?? (Float(u.x), Float(u.y))
            let shownAlive = cs.shownAlive(u)
            // the actor's origin is the footprint's centre
            let (px, py) = CombatScreen.point(pos.0 + Float(u.size) / 2, pos.1 + Float(u.size) / 2)
            var q: [Quad] = []
            // the ground marks, sized to the footprint (combat_object.<active|target>_shadow.<2...7>):
            // the acting unit's, and the red one under the creature the pointer targets
            let shadowSize = min(7, max(2, u.size))
            let (tx, ty) = CombatScreen.point(pos.0, pos.1)
            let targeted = targetedSet.contains(u.id) && cs.shownAlive(u)
            if targeted, let ring = arrowSprite("target_shadow.\(shadowSize)", prefix: "combat_object"), let fr = ring.frames.first {
                q.append(Quad(texture: texture(for: fr, of: "target_shadow.\(shadowSize)"), x: Int(tx + Float(ring.origin.x + Int32(fr.box.left)) * sc), y: Int(ty + Float(ring.origin.y + Int32(fr.box.top)) * sc), w: Int(Float(fr.bitmap.width) * sc), h: Int(Float(fr.bitmap.height) * sc)))
            }
            if cs.shownCurrent == u.id, cs.result == nil, let ring = arrowSprite("active_shadow.\(shadowSize)", prefix: "combat_object"), let fr = ring.frames.first {
                q.append(Quad(texture: texture(for: fr, of: "active_shadow.\(shadowSize)"), x: Int(tx + Float(ring.origin.x + Int32(fr.box.left)) * sc), y: Int(ty + Float(ring.origin.y + Int32(fr.box.top)) * sc), w: Int(Float(fr.bitmap.width) * sc), h: Int(Float(fr.bitmap.height) * sc)))
            }
            let st = cs.unitState[u.id]
            let state = st?.state ?? (shownAlive ? "wait" : "die")
            let alpha = Float(cs.alpha(u.id, now: now)) / 15
            let adjust = cs.colourAdjust(u.id, now: now)
            if let (s, entry) = combatSprite(cs, actor: u.actor, state: state, facing: u.facing) {
                let tl = s.timeline
                var frame = s.frames.first, shadow = frame.flatMap { s.shadow(for: $0) }
                if !tl.isEmpty {
                    let period = cs.framePeriod(u.actor, state)
                    var index: Int
                    if let st = st, st.once {
                        index = min(tl.count - 1, Int(now.timeIntervalSince(st.since) / period))
                        if st.reverse { index = tl.count - 1 - index }
                        if state == "fidget", now.timeIntervalSince(st.since) >= Double(tl.count) * period { cs.idleDone(u.id, now: now) }
                    } else if state == "walk" {   // loops at its own speed (one loop covers the actor's walk distance)
                        index = Int(now.timeIntervalSince(st?.since ?? now) / period) % tl.count
                    } else {
                        index = Int((now.timeIntervalSince1970 + Double(u.id) * 0.37) / period) % tl.count
                    }
                    let e = tl[index]; frame = e.frame; shadow = e.shadow
                }
                if !shownAlive, st == nil, let last = tl.last { frame = last.frame; shadow = last.shadow }
                // the actor's draw offset (combat_actor trailer) moves every sprite rect
                let off: (x: Int, y: Int) = cs.actor(u.actor)?.drawOffset ?? (0, 0)
                let ox = px + Float(Int(s.origin.x) + off.x) * sc, oy = py + Float(Int(s.origin.y) + off.y) * sc
                if let sh = shadow { q.append(Quad(texture: texture(for: sh, of: entry), x: Int(ox + Float(sh.box.left) * sc), y: Int(oy + Float(sh.box.top) * sc), w: Int(Float(sh.bitmap.width) * sc), h: Int(Float(sh.bitmap.height) * sc), alpha: alpha, adjust: adjust)) }
                if let fr = frame { q.append(Quad(texture: texture(for: fr, of: entry), x: Int(ox + Float(fr.box.left) * sc), y: Int(oy + Float(fr.box.top) * sc), w: Int(Float(fr.bitmap.width) * sc), h: Int(Float(fr.bitmap.height) * sc), alpha: alpha, adjust: adjust)) }
                let c = cs.shownCentre(u)
                unitHeads.append((c.0, c.1, px, frame.map { oy + Float($0.box.top) * sc } ?? (py - 100 * sc)))
            }
            if cs.fades[u.id] == nil { q += labels[u.id] ?? [] }   // no label while it fades in or out
            drawn.append((py + (shownAlive ? 0 : -1000), q))
        }
        // missiles and the actors spells and impacts put on the field, depth-sorted with the units by
        // their ground point; a missile's height lifts it 1 px per world unit before the scale
        for m in cs.missiles {
            let cx = Float(m.pos.0 + m.size * 8) / 16, cy = Float(m.pos.1 + m.size * 8) / 16
            if let q = fieldActorQuads(cs, model: m.model, state: "walk", facing: m.facing, frame: m.frame, at: (cx, cy), z: Float(m.pos.2)) {
                drawn.append((CombatScreen.point(cx, cy).1, q))
            }
        }
        for fa in cs.fieldActors where !fa.ground {
            guard let (state, k) = fa.frame(at: now) else { continue }
            let cx = fa.world.x / 16, cy = fa.world.y / 16
            if let q = fieldActorQuads(cs, model: fa.model, state: state, facing: fa.facing, frame: k, at: (cx, cy), z: fa.world.z) {
                drawn.append((CombatScreen.point(cx, cy).1, q))
            }
        }
        // ground actors (quicksand) under everything standing on the field
        for fa in cs.fieldActors where fa.ground {
            guard let (state, k) = fa.frame(at: now) else { continue }
            if let q = fieldActorQuads(cs, model: fa.model, state: state, facing: fa.facing, frame: k, at: (fa.world.x / 16, fa.world.y / 16), z: fa.world.z) { out += q }
        }
        for (_, q) in drawn.sorted(by: { $0.0 < $1.0 }) { out += q }
        // the spell effect windows: children of the battlefield window, so over every unit (2.5)
        out += effectWindowQuads(cs, b, now: now)
        out += floaterQuads(cs, now: now)
        out += combatPanelQuads(cs, b, now: now)
#if os(iOS)
        out += touchPreviewCursor()
        out += combatSidebarQuads(cs, b)
#endif
        out += combatInfoQuads().modal()   // the windows from here on are modal: what is under one takes no press
        out += hoverQuads()
        if cs.showResults { out += combatResultQuads().modal() }
        out += spellBookQuads().modal()
        out += optionsQuads().modal()
        out += combatOptionsQuads().modal()
        out += saveDialogQuads().modal()
        if prompt != nil { out += messageBoxQuads().modal() }
        return out
    }

    // MARK: stack labels (t_combat_label, B1)

    /// "%i" with thousands separators, or shortened to one decimal and k / M / G when that is
    /// wider than the text rect (0x401660).
    func labelCount(_ n: Int, font f: H4Font, width: Int) -> String {
        let full = Renderer.grouped(n)
        guard n >= 1000, f.measure(full) > width else { return full }
        var v = Double(n), k = 0
        let units = ["", "k", "M", "G"]
        while v >= 1000, k < 3 { v /= 1000; k += 1 }
        let s = String(format: "%.1f", (v * 10).rounded(.down) / 10)
        return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + units[k]
    }

    /// Every living stack's label, keyed by unit: the banner of its owner's colour sheet
    /// (icons.combat_labels.<colour>, scaled by the zoom), the acting stack's bobbing "selected"
    /// frames at 100 ms each; the count in white with a black halo (creatures) or the health and
    /// mana bars (heroes). Anchored at the footprint centre raised by (actor height + 52) x zoom,
    /// offset by half the frame box; a label overlapping one before it moves down below it.
    func combatLabels(_ cs: CombatScreen, _ b: Battle, now: Date) -> [Int: [Quad]] {
        let s = CombatScreen.sceneScale
        func sc(_ v: Int) -> Int { Int(Float(v) * s) }
        var rects: [(x: Int, y: Int, w: Int, h: Int)] = []
        var out: [Int: [Quad]] = [:]
        for u in b.units where cs.shownAlive(u) && cs.unitPos[u.id] == nil {
            let colour = CombatScreen.labelColourNames[cs.sideColour(u.side)]
            guard let sheet = cs.labels(colour), let frame = sheet["frame_1"] else { continue }
            let pos = cs.shownPos[u.id] ?? (Float(u.x), Float(u.y))
            let (px, py) = CombatScreen.point(pos.0 + Float(u.size) / 2, pos.1 + Float(u.size) / 2)
            let ax = Int(px), ay = Int(py - (cs.actorHeight(u.actor) + 52) * s)
            // the frame list's union box at this scale, halved (C truncation)
            let bx0 = sc(frame.x), by0 = sc(frame.y), bw = sc(frame.x + frame.width) - bx0, bh = sc(frame.y + frame.height) - by0
            let offX = -bw / 2, offY = -bh / 2
            var r = (x: ax + offX + bx0, y: ay + offY + by0, w: bw, h: bh)
            // overlap avoidance (0x5673c0): down below any label it overlaps, then scan again
            var moved = true, guardN = 0
            while moved, guardN < 50 {
                moved = false; guardN += 1
                if r.y < 0 { r.y = 0 }
                for o in rects where r.x < o.x + o.w && o.x < r.x + r.w && r.y < o.y + o.h && o.y < r.y + r.h {
                    r.y += o.y + o.h - r.y + 1; moved = true; break
                }
            }
            rects.append(r)
            let dy = r.y - (ay + offY + by0)
            let ox = ax + offX, oy = ay + offY + dy
            var q: [Quad] = []
            let selected = cs.shownCurrent == u.id && cs.result == nil
            let k = Int(now.timeIntervalSince1970 * 10) % 8 + 1
            if let l = selected ? sheet["selected_\(k)"] : frame {
                q.append(image(l, key: "label|\(colour)|\(l.name)", ox + sc(l.x), oy + sc(l.y), scale: s))
            }
            if u.stats.isHero {
                // the bars: `background` at the sheet's health_bar hotspot, each bar cropped to value / max
                if let hs = cs.healthSheet, let bg = hs["background"], let hb = hs["health_bar"], let mb = hs["mana_bar"], let at = sheet["health_bar"] {
                    let bx = ox + sc(at.x), by = oy + sc(at.y)
                    q.append(image(bg, key: "label|health|bg", bx, by, scale: s))
                    let hp = max(1, u.stats.hitPoints), cur = max(0, min(hp, hp - u.stats.wounds))
                    let maxSP = max(1, maxSpellPoints(u)), sp = min(u.caster?.spellPoints ?? 0, maxSP)
                    for (bar, v, m, key) in [(hb, cur, hp, "hb"), (mb, sp, maxSP, "mb")] {
                        let w = bar.width * v / m
                        guard w > 0 else { continue }
                        q.append(Quad(texture: uiTexture("label|health|\(key)|\(w)", { Renderer.crop(bar.bitmap, width: w) }), x: bx + sc(bar.x), y: by + sc(bar.y), w: max(1, sc(w)), h: max(1, sc(bar.height))))
                    }
                }
            } else if let t = sheet["text"] {
                let tx = sc(t.x), ty = sc(t.y), tw = sc(t.x + t.width) - tx, th = sc(t.y + t.height) - ty
                let f = proseFont(th)
                let n = labelCount(cs.shownCount[u.id] ?? u.stats.count, font: f, width: tw)
                let w = f.measure(n)
                q.append(Quad(texture: uiTexture("labelcount|\(f.size)|\(n)", { f.render(n, colour: (255, 255, 255), halo: (0, 0, 0)) }), x: ox + tx + (tw - w) / 2, y: oy + ty, w: w, h: f.size))
            }
            out[u.id] = q
        }
        return out
    }
    static func crop(_ bm: Bitmap, width w: Int) -> Bitmap {
        var out = Bitmap(width: max(1, min(w, bm.width)), height: bm.height)
        for y in 0..<bm.height { for x in 0..<out.width { for c in 0..<4 { out.pixels[(y * out.width + x) * 4 + c] = bm.pixels[(y * bm.width + x) * 4 + c] } } }
        return out
    }

    // MARK: floating messages (B2)

    /// Prose_Antique 40 x zoom (30 at 0.75), the owner's colour with a black halo; the icon right
    /// of the text, top-aligned; a deaths line right-aligned under the damage line; every message
    /// drifting (-1,-1) px per 100 ms; a message overlapping one before it moves down below it.
    func floaterQuads(_ cs: CombatScreen, now: Date) -> [Quad] {
        let f = proseFont(Int(885 * 40 / 1180))
        let icons = iconSheet("combat_messages")
        var rects: [(x: Int, y: Int, w: Int, h: Int)] = []
        var out: [Quad] = []
        for fl in cs.floaters where now >= fl.since {
            let (px, py) = CombatScreen.point(fl.world.0, fl.world.1)
            let step = Int(now.timeIntervalSince(fl.since) * 10)
            // the lines: text window auto-sized to the text, the icon's bitmap window at its top-right
            var parts: [(text: String, w: Int, icon: UILayer?, lx: Int, ly: Int)] = []
            var y = 0
            var w1 = 0
            for (k, line) in fl.lines.enumerated() {
                let tw = f.measure(line.text)
                let ic = line.icon.flatMap { icons[$0.lowercased()] }
                let lx = k == 0 ? 0 : max(0, w1 - tw)
                if k == 0 { w1 = tw }
                parts.append((line.text, tw, ic, lx, y))
                y += f.size
            }
            let bw = parts.map { $0.lx + $0.w + ($0.icon.map { $0.x + $0.width } ?? 0) }.max() ?? 0
            let bh = max(y, parts.map { $0.ly + ($0.icon.map { $0.y + $0.height } ?? 0) }.max() ?? 0)
            var r = (x: Int(px) - step, y: Int(py - fl.height * CombatScreen.sceneScale) - step, w: bw, h: bh)
            r.x = max(0, min(885 - bw, r.x)); r.y = max(0, r.y)
            var moved = true, guardN = 0
            while moved, guardN < 30 {
                moved = false; guardN += 1
                for o in rects where r.x < o.x + o.w && o.x < r.x + r.w && r.y < o.y + o.h && o.y < r.y + r.h { r.y = o.y + o.h; moved = true; break }
            }
            rects.append(r)
            for p in parts {
                let c = fl.colour
                out.append(Quad(texture: uiTexture("floattext|\(f.size)|\(c.0).\(c.1).\(c.2)|\(p.text)", { f.render(p.text, colour: c, halo: (0, 0, 0)) }), x: r.x + p.lx, y: r.y + p.ly, w: p.w, h: f.size))
                if let ic = p.icon { out.append(image(ic, key: "msgicon|\(ic.name)", r.x + p.lx + p.w + ic.x, r.y + p.ly + ic.y)) }
            }
        }
        return out
    }

    static func rgba(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8) -> UInt32 { UInt32(r) | UInt32(g) << 8 | UInt32(b) << 16 | UInt32(a) << 24 }
    /// A cell overlay of the battle scene (t_combat_area_shader 0x5e7ad0): one image the size of the
    /// scene in which every pixel takes the colour of the cell under it, so neighbouring cells meet
    /// edge to edge without seams or double tinting.
    func fieldOverlay(_ slot: String, _ cells: [Int: UInt32]) -> Quad {
        let w = 885, h = 768
        if let o = fieldOverlays[slot], o.cells == cells { return Quad(texture: o.texture, x: 0, y: 0, w: w, h: h) }
        var bm = Bitmap(width: w, height: h)
        if !cells.isEmpty {
            for py in 0..<h { for px in 0..<w {
                let (x, y) = CombatScreen.cell(at: Float(px) + 0.5, Float(py) + 0.5)
                guard x >= 0, y >= 0, x < Battlefield.size, y < Battlefield.size, let c = cells[Battle.key(x, y)] else { continue }
                let i = (py * w + px) * 4
                bm.pixels[i] = UInt8(c & 0xff); bm.pixels[i + 1] = UInt8(c >> 8 & 0xff); bm.pixels[i + 2] = UInt8(c >> 16 & 0xff); bm.pixels[i + 3] = UInt8(c >> 24)
            } }
        }
        let t = makeTexture(bm)
        fieldOverlays[slot] = (cells, t)
        return Quad(texture: t, x: 0, y: 0, w: w, h: h)
    }
    /// The enemy unit under a canvas point: its footprint, or its picture's upper body.
    func enemyUnder(_ b: Battle, x: Float, y: Float) -> Battle.Unit? { unitUnder(b, x: x, y: y, side: 1 - b.localSide) }
    func unitUnder(_ b: Battle, x: Float, y: Float, side: Int? = nil) -> Battle.Unit? {
        let (wx, wy) = Battlefield.world(x / CombatScreen.sceneScale, y / CombatScreen.sceneScale)
        return b.units.first { u in
            guard u.alive, side == nil || u.side == side, combat?.hidden.contains(u.id) != true else { return false }
            if wx >= Float(u.x), wx < Float(u.x + u.size), wy >= Float(u.y), wy < Float(u.y + u.size) { return true }
            let (cx, cy) = CombatScreen.point(u.centre.0, u.centre.1)
            return abs(x - cx) < 18 && y < cy && y > cy - 70
        }
    }
    /// Where the current unit's footprint would stand for a click on a cell: centred on it.
    func footprintAt(_ u: Battle.Unit, x: Float, y: Float) -> (Int, Int) {
        let (wx, wy) = Battlefield.world(x / CombatScreen.sceneScale, y / CombatScreen.sceneScale)
        return (Int((wx - Float(u.size) / 2).rounded()), Int((wy - Float(u.size) / 2).rounded()))
    }

    func text(_ key: String, _ fallback: String) -> String { game?.tables?.strings[key] ?? fallback }

    /// The status line over an enemy: "Attack <creature> for N - M damage" (the game's
    /// attack.combat and text_damage_range texts), the range from the damage rules.
    func combatStatusText(x: Float, y: Float) -> String? {
        guard let cs = combat, let b = cs.battle, !cs.busy, cs.result == nil, let cur = b.current, b.commander(of: cur) == b.localSide, x < 885, let t = game?.tables else { return nil }
        func range(_ lo: Int, _ hi: Int) -> String {
            lo == hi ? (t.strings["text_damage_range_1"] ?? "%damage damage").replacingOccurrences(of: "%damage", with: "\(lo)")
                     : (t.strings["text_damage_range_2"] ?? "%damage_low - %damage_high damage").replacingOccurrences(of: "%damage_low", with: "\(lo)").replacingOccurrences(of: "%damage_high", with: "\(hi)")
        }
        guard let target = enemyUnder(b, x: x, y: y) else {
            // the gate: "Attack gate for N - M damage" (0x56f900, the gate's name gate.misc)
            guard onGate(b, x: x, y: y), b.turnsToStrikeGate(cur) != nil else { return nil }
            let (lo, hi) = b.gateDamageRange(cur)
            return (t.strings["attack.combat"] ?? "Attack %creature_name\nfor %damage").replacingOccurrences(of: "%creature_name", with: t.strings["gate.misc"] ?? "gate").replacingOccurrences(of: "%damage", with: range(lo, hi)).replacingOccurrences(of: "\n", with: " ")
        }
        let mode = cs.shownMode(cur)
        guard mode != 4 else { return nil }
        return attackStatusText(b, cur, target, ranged: b.canShoot(cur) && mode == 0)
    }
    /// "Attack <creature> for N - M damage" for a blow or a shot at that stack.
    func attackStatusText(_ b: Battle, _ cur: Battle.Unit, _ target: Battle.Unit, ranged: Bool) -> String? {
        guard let t = game?.tables else { return nil }
        let (lo, hi) = b.damageRange(cur, target, ranged: ranged)
        let range = lo == hi ? (t.strings["text_damage_range_1"] ?? "%damage damage").replacingOccurrences(of: "%damage", with: "\(lo)")
                             : (t.strings["text_damage_range_2"] ?? "%damage_low - %damage_high damage").replacingOccurrences(of: "%damage_low", with: "\(lo)").replacingOccurrences(of: "%damage_high", with: "\(hi)")
        return (t.strings["attack.combat"] ?? "Attack %creature_name\nfor %damage").replacingOccurrences(of: "%creature_name", with: unitName(target)).replacingOccurrences(of: "%damage", with: range).replacingOccurrences(of: "\n", with: " ")
    }
    /// "Orc" for one, "20 Orcs" for more.
    func unitName(_ u: Battle.Unit) -> String {
        u.stats.count == 1 ? u.stats.name : "\(u.stats.count) " + (game?.tables?.creature(u.keyword)?.plural ?? u.stats.name)
    }

    /// Which combat cursor fits the cell under the pointer.
    func combatCursor(x: Float, y: Float) -> String {
        combatTarget = nil; combatArea = nil
        guard let cs = combat, let b = cs.battle, cs.info == nil, prompt == nil, spellBook == nil, !cs.busy, cs.result == nil, !cs.autoCombat, let cur = b.current, b.commander(of: cur) == b.localSide, x < 885 else { return "combat.normal" }
        if let spell = casting {
            // an area spell aims at any cell: every stack in its radius is marked (0x717b40)
            if Battle.areaRadius(spell) != nil {
                let c = CombatScreen.cell(at: x, y)
                guard Battlefield.onField(c.0, c.1) else { return "combat.no_cast" }
                combatArea = Set(b.areaMembers(spell, by: cur, cell: c).map { $0.id })
                return "combat.cast_spell"
            }
            if let t = unitUnder(b, x: x, y: y), b.canTarget(spell, by: cur, t) { combatTarget = t.id; return "combat.cast_spell" }
            return "combat.no_cast"
        }
        let mode = cs.shownMode(cur)
        if mode != 4, let t = enemyUnder(b, x: x, y: y) {
            combatTarget = t.id
            if mode == 3 { return "combat.cast_spell" }
            if b.canShoot(cur), mode == 0 {
                // the shooting pointer's frames are the damage divisor: 1, 2, 4, 8 (range and obstacles)
                let div = b.rangeDivisor(cur, t)
                cursorFrameIndex = div >= 8 ? 3 : div >= 4 ? 2 : div >= 2 ? 1 : 0
                return "combat.shoot"
            }
            // the place the pointer aims at (0x56f900 -> 0x56f600): its pointer points the way the blow
            // goes, its frame is the turns to get there (1, 2, 3, 4+); no place: the plain pointer
            let aim = meleeAim(t, x: x, y: y)
            guard let place = b.attackPlace(cur, t, aim: aim), let turns = b.turnsToAttack(cur, t, aim: aim) else { combatTarget = nil; return "combat.normal" }
            cursorFrameIndex = min(4, turns) - 1
            // the stacks the blow also strikes from there are marked too (0x626270 -> 0x56df10 / 0x56e110)
            let extra = b.extraTargets(cur, t, ranged: false, from: (place.x, place.y), preview: true)
            if !extra.isEmpty { combatArea = Set(extra.map { $0.id }) }
            return Renderer.meleeCursor(place.angle)
        }
        // the castle gate (no stack under the pointer, 0x627350 -> 0x5650d0): a melee attack on it,
        // whatever the stack's mode (a shot or a walk there fails and the default chain reaches the
        // melee action), with the melee pointers like any blow (0x56f900); the exe never uses
        // cursor.combat.attack_Gate
        if onGate(b, x: x, y: y), let turns = b.turnsToStrikeGate(cur) {
            cursorFrameIndex = min(4, turns) - 1
            let from = gateStrikePosition(b, cur, x: x, y: y).map { (Float($0.0) + Float(cur.size) / 2, Float($0.1) + Float(cur.size) / 2) } ?? cur.centre
            let g = b.gateCentre ?? from
            return Renderer.meleeCursor(Battle.worldAngle(dx: Int(((g.0 - from.0) * 16).rounded()), dy: Int(((g.1 - from.1) * 16).rounded())))
        }
        // walking: the number beside the pointer is the turns needed to get there
        let c = footprintAt(cur, x: x, y: y)
        guard let cost = b.cost(cur, to: c.0, c.1) else { return "combat.normal" }
        cursorFrameIndex = min(4, max(1, Int((cost / Float(max(1, cur.move))).rounded(.up)))) - 1
        return cur.stats.has("flying") ? "combat.fly" : "combat.walk"
    }

    /// The gate's picture now: the model for the hit points the playback has shown (intact,
    /// light_damage, heavy_damage, destroyed), its frame (1 closed; 1...7 the drawbridge lowering and
    /// back for a defender walking through; the destroyed model's collapse once, ending on its empty
    /// last frame), and where it is drawn. The frames take 100 ms each [I].
    func gateFrame(_ cs: CombatScreen, _ b: Battle, now: Date) -> (name: String, sprite: Sprite, frame: SpriteImage, shadow: SpriteImage?, px: Float, py: Float, depth: Float)? {
        let f = b.field
        guard !f.gateCells.isEmpty else { return nil }
        let gx = f.gateCells.map { $0 / Battlefield.size }.min() ?? 0, gy = f.gateCells.map { $0 % Battlefield.size }.min() ?? 0
        let gx1 = f.gateCells.map { $0 / Battlefield.size }.max() ?? 0, gy1 = f.gateCells.map { $0 % Battlefield.size }.max() ?? 0
        let state = f.gateState(hp: cs.shownGateHP ?? f.gateHP)
        let name = f.gateName.replacingOccurrences(of: ".intact.", with: ".\(state).")
        guard let s = cs.obstacleSprite(name) ?? cs.obstacleSprite(f.gateName) else { return nil }
        let tl: [(frame: SpriteImage, shadow: SpriteImage?)] = s.timeline.isEmpty ? s.frames.map { ($0, s.shadow(for: $0)) } : s.timeline
        guard !tl.isEmpty else { return nil }
        let step = 0.1
        var k = 0
        if state == "destroyed" {
            k = cs.gateBrokenAt.map { min(tl.count - 1, Int(max(0, now.timeIntervalSince($0)) / step)) } ?? tl.count - 1
        } else if let o = cs.gateOpen {
            let opened = min(tl.count - 1, Int(max(0, now.timeIntervalSince(o.since)) / step))
            if let c = o.closeAt, now >= c { k = max(0, opened - Int(now.timeIntervalSince(c) / step)) } else { k = opened }
        }
        let (px, py) = CombatScreen.point(Float(gx), Float(gy))
        return (name, s, tl[k].frame, tl[k].shadow, px, py, CombatScreen.point(Float(gx + gx1 + 1) / 2, Float(gy + gy1 + 1) / 2).1)
    }
    /// Is the pointer on the unbroken castle gate (0x5650d0: the object on the cell under the pointer,
    /// else the object whose picture is under it)? Its cells, or its closed picture's box [I: the exe
    /// tests the picture's pixels].
    func onGate(_ b: Battle, x: Float, y: Float) -> Bool {
        guard b.gateRect != nil, let cs = combat else { return false }
        let c = CombatScreen.cell(at: x, y)
        if b.field.gateCells.contains(Battlefield.key(c.0, c.1)) { return true }
        guard let g = gateFrame(cs, b, now: Date()), g.frame.bitmap.width > 0 else { return false }
        let sc = CombatScreen.sceneScale
        let x0 = g.px + Float(g.sprite.origin.x + Int32(g.frame.box.left)) * sc, y0 = g.py + Float(g.sprite.origin.y + Int32(g.frame.box.top)) * sc
        return x >= x0 && x < x0 + Float(g.frame.bitmap.width) * sc && y >= y0 && y < y0 + Float(g.frame.bitmap.height) * sc
    }
    /// Where a click on the gate makes the stack strike from (0x56f600): of the places it can reach
    /// this turn next to the gate, the one whose direction from the gate's centre is nearest the
    /// pointer's (0x51eda0 angle difference); nil when none is in reach this turn.
    /// The melee pointers by direction (cursor.combat.melee.*, loaded 0x55e1a0 into 0xaa11f8.. in this
    /// order): world angle a picks ((4a + 45) / 90) & 15 (0x56f962) -- 16 directions from northeast clockwise.
    static let meleeCursorNames = ["northeast", "east_northeast", "east", "east_southeast", "southeast", "south_southeast", "south", "south_southwest",
                                   "southwest", "west_southwest", "west", "west_northwest", "northwest", "north_northwest", "north", "north_northeast"]
    static func meleeCursor(_ angle: Int) -> String { "combat.melee." + meleeCursorNames[((4 * angle + 45) / 90) & 15] }
    /// Where a pointer over a stack aims a melee blow (0x56f600): from the pointer to the stack's
    /// centre on screen, the angle atan2(dy / 2, dx) in whole degrees (truncated) + 45 -- the world
    /// angle the blow would go if dy were not halved (the exe halves it, so the side bands are wider).
    func meleeAim(_ t: Battle.Unit, x: Float, y: Float) -> Int {
        let c = Battlefield.screen(t.centre.0, t.centre.1)
        let dx = Int(c.0 * CombatScreen.sceneScale) - Int(x), dy = (Int(c.1 * CombatScreen.sceneScale) - Int(y)) / 2
        return 45 + Int(atan2(Double(dy), Double(dx)) * 180 / .pi)
    }
    func gateStrikePosition(_ b: Battle, _ u: Battle.Unit, x: Float, y: Float) -> (Int, Int)? {
        let options = b.gateAttackPositions(u)
        guard let g = b.gateCentre, !options.isEmpty else { return nil }
        let (wx, wy) = Battlefield.world(x / CombatScreen.sceneScale, y / CombatScreen.sceneScale)
        let aim = atan2(wy - g.1, wx - g.0)
        func diff(_ a: Float) -> Float { let d = abs(a - aim).truncatingRemainder(dividingBy: 2 * .pi); return min(d, 2 * .pi - d) }
        return options.min { a, c in
            diff(atan2(Float(a.y) + Float(u.size) / 2 - g.1, Float(a.x) + Float(u.size) / 2 - g.0)) < diff(atan2(Float(c.y) + Float(u.size) / 2 - g.1, Float(c.x) + Float(u.size) / 2 - g.0))
        }.map { ($0.x, $0.y) }
    }
}
