import Foundation
import Metal
import MetalKit
import H4Engine

let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct V { float2 pos; float2 uv; float4 adj; float4 extra; };
struct Out { float4 pos [[position]]; float2 uv; float4 adj [[flat]]; float alpha [[flat]]; };
struct Camera { float2 view; float2 pan; float zoom; float pad; };
vertex Out vmain(const device V* v [[buffer(0)]], constant Camera& cam [[buffer(1)]], uint id [[vertex_id]]) {
    Out o;
    float2 p = (v[id].pos - cam.pan) * cam.zoom;
    o.pos = float4(p.x / cam.view.x * 2.0 - 1.0, 1.0 - p.y / cam.view.y * 2.0, 0.0, 1.0);
    o.uv = v[id].uv;
    o.adj = v[id].adj;
    o.alpha = v[id].extra.x;
    return o;
}
// the combat object colour adjust (0x592f80): hue 0..768 toward a target by amount / 256 the short
// way; saturation and value p < 256 -> x * p / 256, p > 256 -> 255 - (255 - x) * 256 / p
float adjustLevel(float x, float p) { return p < 256.0 ? x * p / 256.0 : 255.0 - (255.0 - x) * 256.0 / p; }
float3 adjustColour(float3 c, float4 a) {
    float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
    float v = mx * 255.0, d = mx - mn;
    float s = mx > 0.0 ? d / mx * 255.0 : 0.0;
    float h = 0.0;
    if (d > 0.0) {
        if (mx == c.r) h = fmod((c.g - c.b) / d + 6.0, 6.0);
        else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
        else h = (c.r - c.g) / d + 4.0;
    }
    h *= 128.0;
    if (a.y > 0.0) {
        float dh = a.x - h;
        if (dh > 384.0) dh -= 768.0;
        if (dh < -384.0) dh += 768.0;
        h = fmod(h + dh * a.y / 256.0 + 768.0, 768.0);
    }
    s = clamp(adjustLevel(s, a.z), 0.0, 255.0) / 255.0;
    v = clamp(adjustLevel(v, a.w), 0.0, 255.0) / 255.0;
    float hh = h / 128.0;
    float cc = v * s, x = cc * (1.0 - fabs(fmod(hh, 2.0) - 1.0)), m = v - cc;
    float3 rgb = hh < 1.0 ? float3(cc, x, 0) : hh < 2.0 ? float3(x, cc, 0) : hh < 3.0 ? float3(0, cc, x)
               : hh < 4.0 ? float3(0, x, cc) : hh < 5.0 ? float3(x, 0, cc) : float3(cc, 0, x);
    return rgb + m;
}
fragment float4 fmain(Out i [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, mip_filter::linear);
    float4 c = tex.sample(s, i.uv);
    float3 rgb = c.rgb;
    if (i.adj.y != 0.0 || i.adj.z != 256.0 || i.adj.w != 256.0) rgb = adjustColour(rgb, i.adj);
    float a = c.a * i.alpha;
    return float4(rgb * a, a);
}
"""

/// A vertex: position, texture coordinate, the colour adjust (hue target, hue amount, saturation,
/// value; neutral 0, 0, 256, 256) and the alpha multiplier.
struct Vertex {
    var x: Float, y: Float, u: Float, v: Float
    var adj: SIMD4<Float> = SIMD4(0, 0, 256, 256)
    var extra: SIMD4<Float> = SIMD4(1, 0, 0, 0)
}
struct Camera { var vw: Float, vh: Float, px: Float, py: Float, zoom: Float, pad: Float }

/// One textured quad on the map canvas.
struct Quad {
    var texture: MTLTexture
    var x: Int, y: Int, w: Int, h: Int
    /// Alpha multiplier (a fade's level / 15) and colour adjust (freeze, stone; nil neutral).
    var alpha: Float = 1
    var adjust: SIMD4<Float>? = nil
    /// Draw only inside this canvas rectangle (x, y, w, h): a window's children clip to it.
    var clip: (x: Int, y: Int, w: Int, h: Int)? = nil
    /// What a press on it does: a button's picture, a window (ButtonSound.swift).
    var press: PressRole? = nil
}

final class Renderer: NSObject, MTKViewDelegate {
    /// The walk sound looping on the adventure map (horse, ship or a creature's).
    var currentWalkSound: String? = nil
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    /// Every map level's scene; `scene` is the one in play (the game's level).
    let scenes: [MapScene]
    var scene: MapScene { game.map { scenes[min($0.level, scenes.count - 1)] } ?? scenes[0] }
    /// The terrain chunks' textures, made when a chunk comes into view (the packed pixels stay
    /// with the scene); keyed by level and chunk index.
    let terrainTextures = TextureCache<Int>(budget: 64 << 20)
    /// The terrain of the level in play that the view (with a small margin) shows.
    var terrain: [Quad] {
        let l = min(game?.level ?? 0, scenes.count - 1)
        let (minX, minY, maxX, maxY) = viewWorld(margin: 64)
        var out: [Quad] = []
        for (i, c) in scenes[l].chunks.enumerated() where !c.isEmpty {
            if Float(c.x + c.width) < minX || Float(c.x) > maxX || Float(c.y + c.height) < minY || Float(c.y) > maxY { continue }
            let key = l << 20 | i
            let t: MTLTexture
            if let have = terrainTextures[key] { t = have } else { t = makeTexture(c.bitmap()); terrainTextures.insert(t, for: key) }
            out.append(Quad(texture: t, x: c.x, y: c.y, w: c.width, h: c.height))
        }
        return out
    }
    /// The map objects' and actors' frames, uploaded when first drawn.
    let textures = TextureCache<String>(budget: 160 << 20)
    var pan = SIMD2<Float>(0, 0)
    var zoom: Float = 1
    var viewSize = SIMD2<Float>(1, 1)
    var vertexBuffer: MTLBuffer
    let start = Date()
    var lastFrame = Date()
    var frameTimes: [Double] = []
    var game: GameState?
    var resolver: RandomResolver?
    /// A battle was waiting at the last frame, drawn once with the armies' attack pose.
    var battlePoseShown = false
    var actorSprites: [String: Sprite] = [:]
    lazy var dot: MTLTexture = {   // path marker
        var bm = Bitmap(width: 8, height: 8)
        for y in 0..<8 { for x in 0..<8 where (x - 4) * (x - 4) + (y - 4) * (y - 4) <= 9 {
            let p = (y * 8 + x) * 4; bm.pixels[p] = 255; bm.pixels[p + 1] = 240; bm.pixels[p + 2] = 160; bm.pixels[p + 3] = 220 } }
        return makeTexture(bm)
    }()
    var onTitle: ((String) -> Void)?
    var ui: AdventureUI?
    var town: TownScreen?
    var townOpen: Int? = nil      // index into game.towns while the town screen is up
    var townDialog: TownDialog? = nil
    /// An open caravan dialog (CaravanDialogs.swift), and a ring being dragged in it.
    var caravanUI: CaravanUI? = nil
    /// The town's prison window (PrisonDialog.swift).
    var prison: PrisonView? = nil
    var caravanDrag: (row: Int, k: Int)? = nil
    var caravanDragAt: (Float, Float)? = nil
    var adventureDialog: AdventureDialog? = nil
    var combat: CombatScreen?
    /// The game's movies (movies.h4r), decoded on demand.
    var movies: Movies?
    var sound: GameSound?
    var saveDialog: SaveDialog?
    var menu: PopupMenu?
    /// The Tab box (CheatBox.swift), while it is up.
    var cheatBox: CheatBox?
    /// The game's archive and scenario files (for saving and for starting again from a save).
    var archivePath: String?, mapPath: String?
    /// The command line this game was started with (Restart Game starts it again).
    var launchArgs: [String]?
    var lastAutosaveDay: Int?
    // state the extensions keep for this window (stored here: it goes with the renderer)
    var kitStore: MenuKit?
    /// The town list's first row (the scrollbar's position).
    var townListTop = 0
    /// The split toggle (t_toggle_button +0x6b0): the next move splits the stack.
    var townSplitOn = false
    /// The building bought last in the open town (0x8b4c90 with immediate = 0) while it fades in.
    var townFade: TownFade?
    var buttonTextures: Set<ObjectIdentifier> = []
    /// The buttons and windows drawn last frame, for the click of a press on a button (ButtonSound.swift).
    var pressTargets: [PressTarget] = []

    /// The music for where the player is: the town's alignment in a town, else the terrain under
    /// the hero (terrain.<Terrain>); combat music is started by the battle itself.
    func updateMusic() {
        guard let s = sound, let g = game, !inCombat, endGame == nil else { return }
        if let t = townOpen, t < g.towns.count { s.playMusic("town.\(g.towns[t].alignment)"); return }
        guard let h = g.heroes.first, let c = g.map.cells[g.level][h.x * g.map.size + h.y] else { return }
        let names: [UInt8: String] = [0: "Water", 1: "grass", 2: "Rough", 3: "Swamp", 4: "Volcanic", 5: "Snow", 6: "Sand", 7: "Dirt", 8: "Subterranean"]
        let name = g.level > 0 ? "Subterranean" : names[c.type] ?? "grass"
        s.playMusic("terrain.\(name)")
    }
    /// The sounds of the objects near the middle of the view (sound.adv_object.<type>[.<subtype>]:
    /// windmills, water wheels, stables, creature banks, ...), louder the nearer, four at most.
    func updateAmbient(_ now: Date) {
        guard let s = sound, let g = game else { return }
        if inCombat || townOpen != nil || endGame != nil { s.setAmbient([:]); return }
        guard now.timeIntervalSince(lastAmbientCheck) > 0.5 else { return }
        lastAmbientCheck = now
        let w = mapWindow, centre = cell(at: pan + (w.min + w.max) / 2 / zoom)
        var near: [(key: String, name: String, d: Float)] = []
        for p in scene.placed {
            let dx = Float(p.cellX - centre.0), dy = Float(p.cellY - centre.1)
            let d = (dx * dx + dy * dy).squareRoot()
            guard d < 10 else { continue }
            // scenery and working buildings loop; chests, gems, piles and fountains sound when visited
            guard Renderer.ambientTypes.contains(p.type) else { continue }
            let full = "adv_object.\(p.type).\(p.subtype)", short = "adv_object.\(p.type)"
            guard let name = [full, short].first(where: { !p.type.isEmpty && s.has($0) }) else { continue }
            near.append(("ambient|\(p.cellX),\(p.cellY)", name, d))
        }
        _ = g
        var wanted: [String: (name: String, volume: Float)] = [:]
        for n in near.sorted(by: { $0.d < $1.d }).prefix(4) { wanted[n.key] = (n.name, max(0.1, 1 - n.d / 10) * 0.6) }
        s.setAmbient(wanted)
    }
    var lastAmbientCheck = Date.distantPast
    static let ambientTypes: Set<String> = ["decorative", "windmill", "weekly_material_generator", "mine", "abandoned_mine", "creature_bank",
                                            "creature_dwelling", "campfire", "buoy", "arena", "academy", "blacksmith", "movement_booster"]
    var combatMeleeMode = false
    /// The frame the pointer shows, when its frames are not an animation: the move / attack /
    /// activate and combat walk / fly pointers have one frame per 1, 2, 3 and 4+ days or turns.
    var cursorFrameIndex: Int?
    /// The creature the combat pointer is over (for its red target shadow).
    var combatTarget: Int?
    /// The stacks an area spell aimed at the pointer's cell would take in (each gets its target shadow).
    var combatArea: Set<Int>?
#if os(iOS)
    /// The battlefield action a touch aims and has not done yet (iOSCombatTouch.swift), and the one
    /// aimed before the finger now down came (a tap on it again does it).
    var touchPreview: CombatTouchPreview?
    var touchBefore: CombatTouchAction?
    var touchCursorFiles: [String: LayerFile?] = [:]
    /// The combat touch sidebar's selection (iOSCombatTouch.swift) and its buttons this frame.
    var combatPick: CombatPick?
    var sidebarButtons: [SidebarButton] = []
    /// A large modal window centred on a wide canvas: canvas pixels it is moved by (iOSWide.swift).
    var modalShift: Float = 0
#endif
    /// Where the 1024x768 screen's left edge sits on the canvas (canvas pixels): 0 on the mac; a
    /// wide phone screen moves it (iOSWide.swift) and shows more map or its own panels beside it.
    var frameOffset: Float = 0
    /// The map window's left edge in the frame's canvas pixels when the canvas is wider than the
    /// frame (nil: right of the frame's Left piece).
    var wideMapLeft: Float? = nil
    var dayCache: (cell: Int, days: Int?)?
    /// The combat options "Show Combat Grid" and "Show Movement Shadow" (both off by default, as in
    /// heroes4.exe); H4GRID / H4SHADE force them on for snapshots.
    var showCombatGrid: Bool { settings.showCombatGrid ?? (ProcessInfo.processInfo.environment["H4GRID"] != nil) }
    var showMovementShading: Bool { settings.showMovementShading ?? (ProcessInfo.processInfo.environment["H4SHADE"] != nil) }
    var inCombat: Bool { combat?.battle != nil }
    var chestChoice: Bool? = nil          // true = gold, false = experience
    var armyPopup: ArmyPopup? = nil        // the right-click window of an army
    var levelUpChoice: Int? = nil          // the offer picked in the level-up dialog
    var overview: KingdomOverview? = nil  // the kingdom overview, when open
    var choicePicked: Int? = nil          // the option chosen in an object's choice
    var market: MarketState? = nil         // the marketplace, when open
    var spellBook: SpellBookState? = nil   // the spell book, when open
    var casting: Int? = nil               // a combat spell being aimed
    var castFirst: Int? = nil             // its first stack when it takes two clicks (Sacrifice, Martyr, Teleport)
    var optionsOpen: GameSettings? = nil   // the options dialog, while open (the values being edited)
    /// The combat options dialog (layers.dialog.combat.options, re/combat_save_spec.md), while open
    /// (the values being edited), and its Quit Game question.
    var combatOptions: GameSettings? = nil
    var combatQuitOpen = false
    /// Quit Game > Save: the program ends once the save is written (0x6a8e90).
    var quitAfterSave = false
    var settings = GameSettings.load()
    var hire: HireOffer? = nil             // the tavern's dialog
    var mapRecruit: (dwelling: Int, hero: Hero, count: Int)? = nil   // a map dwelling's recruit dialog
    var townSpare: [ArmySlot?] = []           // the town's visiting row when no army stands at the gate
    var townOffer: (key: [Int], offered: Bool)? = nil   // townOffersVisitingRow, kept while nothing it reads changes
    var townDragAt: (Float, Float)? = nil      // where a lifted stack is (the pointer) while dragged
    var townDragSplit = false
    var clickCount = 1                     // the clicks of the mouse-up being handled (double clicks)
    var townSelected: (row: Int, k: Int)? = nil
    var townDrag: (row: Int, k: Int)? = nil
    var shop: ShopState? = nil             // a blacksmith's or conservatory's shop
    var bootyView: BootyView? = nil        // the spoils dialog's places and the artifact in hand
    var sanctuary: SanctuaryOffer? = nil   // a sanctuary's dialog
    var heroPickSelected: Int? = nil   // the ring picked in an altar's / magic gem's hero pick
    var puzzle: String? = nil              // the puzzle map shown (an obelisk colour)
    var thievesGuildOpen = false           // the Thieves Guild window (Game Menu, hot key G)
    var heroShown = 0                     // which of the army's heroes the hero screen shows
    var floaters: [(text: String, x: Int, y: Int, since: Date)] = []
    var buildPage = 0
    var buildCells: [(rect: (Int, Int, Int, Int), building: RuleTables.BuildingDef, id: Int, state: Int)] = []
    /// The town's army display (hotspot Army_Display, 500,583 - 967,717): heroes4.exe
    /// (t_creature_array_window, 0x644855) tiles the creature_rings pieces edge to edge, each
    /// advancing by its own width (Top_Left 70, Top 59, Top_Right 70), the second row one piece
    /// height (72) lower; the portrait hole is at (15,15)-(67,67) of a piece's frame. Returns the
    /// frame origins of the 7 pieces of a row; the row is centred in the hotspot.
    func townRingOrigins(row: Int, ui: AdventureUI) -> [(piece: String, x: Int, y: Int)] {
        let name = row == 0 ? "Top" : "Bottom"
        let pieces = (0..<7).map { $0 == 0 ? "\(name)_Left" : $0 == 6 ? "\(name)_Right" : name }
        let widths = pieces.map { ui.creatureRing($0).map { $0.width } ?? 60 }
        let total = widths.reduce(0, +)
        var cursor = 500 + (467 - total) / 2
        let top = ui.creatureRing("Top"), piece0 = ui.creatureRing(pieces[0])
        let cursorY = 583 + (row == 0 ? 0 : (top?.height ?? 72))
        var out: [(piece: String, x: Int, y: Int)] = []
        for (k, p) in pieces.enumerated() {
            let l = ui.creatureRing(p)
            out.append((p, cursor - (l?.x ?? 0), cursorY - (piece0?.y ?? 0)))
            cursor += widths[k]
        }
        return out
    }

    /// The label under a stack's portrait, as the game's rings draw it: the "inset" scroll with
    /// the count centred in "inset_text", or for a hero the health and mana bars. (cx, cy) is
    /// the portrait hole's centre (the piece frame's (41, 41)).
    func ringLabel(_ out: inout [Quad], ui: AdventureUI, cx: Int, cy: Int, count: String?, hero: Bool) {
        let ox = cx - 41, oy = cy - 41
        guard let inset = ui.creatureRing("inset") else { return }
        out.append(Quad(texture: uiTexture("cring|inset", { inset.bitmap }), x: ox + inset.x, y: oy + inset.y, w: inset.width, h: inset.height))
        if hero {
            for (bar, border) in [("health_bar", "health_bar_border"), ("mana_bar", "mana_bar_border")] {
                if let b = ui.creatureRing(border) {
                    out.append(Quad(texture: uiTexture("black", { var bm = Bitmap(width: 1, height: 1); bm.pixels = [0, 0, 0, 255]; return bm }), x: ox + b.x, y: oy + b.y, w: b.width, h: b.height))
                }
                if let l = ui.creatureRing(bar) { out.append(Quad(texture: uiTexture("cring|\(bar)", { l.bitmap }), x: ox + l.x, y: oy + l.y, w: l.width, h: l.height)) }
            }
        } else if let c = count, let box = ui.creatureRing("inset_text") {
            let f = ui.ringFont, w = f.measure(c)
            out.append(Quad(texture: uiTexture("ringcount|\(c)", { f.render(c, colour: (16, 12, 8)) }), x: ox + box.x + (box.width - w) / 2, y: oy + box.y + (box.height - f.size) / 2, w: w, h: f.size))
        }
    }
    /// The screens' pictures and rendered texts (keys carry the text, so many are one-offs).
    let uiTextures = TextureCache<String>(budget: 96 << 20)
    /// The combat field's cell overlays (grid, movement shadow), one rasterised image each, kept
    /// while their cells and colours stay the same.
    var fieldOverlays: [String: (cells: [Int: UInt32], texture: MTLTexture)] = [:]
    /// The town building under the pointer (its layout layer name).
    var townHover: String?
    /// Where the pointer rests on the town screen and since when (the help balloon after a second).
    var townBalloon: (at: (Float, Float), since: Date)?

    /// Quads of the town screen (replaces the map and the adventure chrome).
    /// Buildings with levels show only their highest built level (the halls, the walls, the guilds).
    static let levelChains = [["village hall", "town hall", "city hall"], ["fort", "citadel", "castle"],
                              ["mage guild 1", "mage guild 2", "mage guild 3", "mage guild 4", "mage guild 5"]]
    static func shown(_ built: Set<String>) -> Set<String> {
        var s = built
        for chain in levelChains {
            if let top = chain.lastIndex(where: { built.contains($0) }) { for k in 0..<top { s.remove(chain[k]) } }
        }
        return s
    }

    /// The built building under a canvas point: the front-most whose picture is opaque there.
    func townBuilding(at x: Float, _ y: Float) -> UILayer? {
        guard let ts = town, let g = game, let i = townOpen, i < g.towns.count, y < 546 else { return nil }
        let t = g.towns[i]
        guard let lay = ts.layout(t.alignment) else { return nil }
        let hits = lay.layers.filter { l in
            guard Renderer.shown(t.buildings).contains(l.name.lowercased()), l.width > 0 else { return false }
            let r = TownScreen.place(l)
            guard x >= Float(r.x), x < Float(r.x + r.w), y >= Float(r.y), y < Float(r.y + r.h) else { return false }
            let px = Int((x - Float(r.x)) * Float(l.width) / Float(r.w)), py = Int((y - Float(r.y)) * Float(l.height) / Float(r.h))
            return l.bitmap.pixels[(py * l.bitmap.width + px) * 4 + 3] > 40
        }
        return hits.max { $0.y + $0.height < $1.y + $1.height }
    }
    /// A building's glow: its opaque pixels brightened and a warm 2 px rim along its edge.
    static func glow(_ b: Bitmap) -> Bitmap {
        var out = Bitmap(width: b.width, height: b.height)
        let w = b.width, h = b.height
        func a(_ x: Int, _ y: Int) -> UInt8 { x < 0 || y < 0 || x >= w || y >= h ? 0 : b.pixels[(y * w + x) * 4 + 3] }
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            if a(x, y) > 40 {
                var edge = false
                for dy in -2...2 { for dx in -2...2 where abs(dx) + abs(dy) <= 2 && a(x + dx, y + dy) <= 40 { edge = true } }
                if edge { out.pixels[i] = 255; out.pixels[i + 1] = 226; out.pixels[i + 2] = 120; out.pixels[i + 3] = 255 }
                else { for k in 0..<3 { out.pixels[i + k] = UInt8(min(255, Int(b.pixels[i + k]) + 36)) }; out.pixels[i + 3] = b.pixels[i + 3] }
            }
        } }
        return out
    }

    func townQuads() -> [Quad] {
        guard let ts = town, let g = game, let i = townOpen, i < g.towns.count, let ui = ui else { return [] }
        let t = g.towns[i]
        var out: [Quad] = []
        // the view: background, the built buildings (shadow then image, back to front), the foreground bits
        if let v = ts.view(t.alignment, t.terrain) {
            if let bg = v["background"] {
                let r = TownScreen.place(bg); out.append(Quad(texture: uiTexture("town|\(t.alignment)|\(t.terrain)|bg", { bg.bitmap }), x: r.x, y: r.y, w: r.w, h: r.h))
            }
            if let lay = ts.layout(t.alignment) {
                let built = lay.layers.filter { Renderer.shown(t.buildings).contains($0.name.lowercased()) && $0.width > 0 }.sorted { $0.y + $0.height < $1.y + $1.height }
                for b in built {
                    if let sh = lay.layers.first(where: { $0.name.lowercased() == b.name.lowercased() + " shadow" }), sh.width > 0 {
                        let r = TownScreen.place(sh); out.append(Quad(texture: uiTexture("town|\(t.alignment)|\(sh.name)", { sh.bitmap }), x: r.x, y: r.y, w: r.w, h: r.h))
                    }
                    let r = TownScreen.place(b); out.append(Quad(texture: uiTexture("town|\(t.alignment)|\(b.name)", { b.bitmap }), x: r.x, y: r.y, w: r.w, h: r.h))
                    // its animation: the frames over the building, looping (frame time = speed / 60 s)
                    if let anim = ts.animation(t.alignment, b.name) {
                        let frames = anim.images.filter { $0.name.hasPrefix("frame") }
                        if !frames.isEmpty {
                            let period = frames[0].speed > 0 ? Double(frames[0].speed) / 60.0 : 0.125
                            let f = frames[Int(Date().timeIntervalSince1970 / period) % frames.count]
                            // frame boxes are measured from the 1x1 "animation_position" marker,
                            // which sits where the building's picture starts
                            let anchor = anim.images.first { $0.name == "animation_position" }?.box ?? (left: 0, top: 0, right: 0, bottom: 0)
                            if f.bitmap.width > 1 {
                                let l = UILayer(name: f.name, kind: 4, x: b.x + f.box.left - anchor.left, y: b.y + f.box.top - anchor.top, width: f.bitmap.width, height: f.bitmap.height, bitmap: f.bitmap)
                                let fr = TownScreen.place(l)
                                out.append(Quad(texture: texture(for: f, of: "townanim.\(t.alignment).\(b.name)"), x: fr.x, y: fr.y, w: fr.w, h: fr.h))
                            }
                        }
                    }
                    // the building under the pointer glows (an outline along its edge, brightened)
                    if townHover == b.name {
                        out.append(Quad(texture: uiTexture("townglow|\(t.alignment)|\(b.name)", { Renderer.glow(b.bitmap) }), x: r.x, y: r.y, w: r.w, h: r.h))
                    }
                }
            }
            for f in v.layers where f.name.hasPrefix("foreground") {
                let r = TownScreen.place(f); out.append(Quad(texture: uiTexture("town|\(t.alignment)|\(t.terrain)|\(f.name)", { f.bitmap }), x: r.x, y: r.y, w: r.w, h: r.h))
            }
        }
        // the frame: opaque images, then the rest except the pressed/highlighted button states
        for l in ts.frame.layers where l.isImage && !l.name.hasSuffix("_Pressed") && !l.name.hasSuffix("_Highlighted") {
            out.append(Quad(texture: uiTexture("townframe|\(l.name)", { l.bitmap }), x: l.x, y: l.y, w: l.width, h: l.height))
        }
        if let slot = ts.hotspot("Lord_Portrait"), let h = g.heroes.first, let p = ui.portrait(keyword: h.keyword, alignment: h.alignment) {
            out.append(Quad(texture: uiTexture("portrait|\(h.alignment)|\(h.keyword)", { p.bitmap }), x: slot.x + (slot.width - p.width) / 2, y: slot.y + (slot.height - p.height) / 2, w: p.width, h: p.height))
        }
        if let f = ts.hotspot("Town_Name") {
            let text = t.name
            let w = ui.dateFont.measure(text)
            out.append(Quad(texture: uiTexture("date|\(text)", { ui.dateFont.render(text, colour: (40, 24, 8)) }), x: f.x + (f.width - w) / 2, y: f.y + (f.height - ui.dateFont.size) / 2, w: w, h: ui.dateFont.size))
        }
        for name in ui.resourceNames {
            guard let f = ts.hotspot("\(name)_Number") ?? ts.hotspot("\(name)_number") else { continue }
            let text = String(g.resources[name] ?? 0)
            let w = ui.numberFont.measure(text)
            out.append(Quad(texture: uiTexture("num|\(text)", { ui.numberFont.render(text, colour: (40, 24, 8)) }), x: f.x + (f.width - w) / 2, y: f.y, w: w, h: ui.numberFont.size))
        }
        // a count in a small dark box, centred at (cx, cy)
        func countBox(_ count: String, _ cx: Int, _ cy: Int) {
            let w = ui.numberFont.measure(count)
            out.append(Quad(texture: shade, x: cx - w / 2 - 4, y: cy - 1, w: w + 8, h: ui.numberFont.size + 2))
            out.append(Quad(texture: uiTexture("count|\(count)", { ui.numberFont.render(count, colour: (255, 236, 200)) }), x: cx - w / 2, y: cy, w: w, h: ui.numberFont.size))
        }
        // the dwellings: one slot per built dwelling, creature icon and how many wait
        if let tables = g.tables {
            let dwellings = tables.buildings(for: t.alignment).filter { $0.creature != nil && t.buildings.contains($0.keyword) }
            for (k, b) in dwellings.prefix(6).enumerated() {
                guard let slot = ts.hotspot("dwelling_\(k + 1)"), let c = b.creature, let icon = ui.creatureIcon(c) else { continue }
                out.append(Quad(texture: uiTexture("icon|\(icon.name)", { icon.bitmap }), x: slot.x, y: slot.y, w: slot.width, h: slot.height))
                countBox(String(t.available[c] ?? 0), slot.x + slot.width / 2, slot.y + slot.height - ui.numberFont.size - 2)
            }
        }
        // the town list: this town's card and a piece of the minimap
        if let list = ts.hotspot("Town_list") {
            let cx = list.x + 6, cy = list.y + 4
            if let card = ui.tinyCard(t.alignment) {
                let terrain = TownScreen.terrainNames[t.terrain] ?? "grass"
                if let bg = card.layers.first(where: { $0.name.lowercased() == terrain }) ?? card["grass"] {
                    out.append(Quad(texture: uiTexture("tiny|\(t.alignment)|\(bg.name)", { bg.bitmap }), x: cx + bg.x, y: cy + bg.y, w: bg.width, h: bg.height))
                }
                let walls = t.buildings.contains("castle") ? "Castle" : t.buildings.contains("citadel") ? "Citadel" : t.buildings.contains("fort") ? "Fort" : "Village"
                if let w = card[walls] { out.append(Quad(texture: uiTexture("tiny|\(t.alignment)|\(walls)", { w.bitmap }), x: cx + w.x, y: cy + w.y, w: w.width, h: w.height)) }
            }
            if let hs = ui.hotspot("mini_map") {
                let tex = uiTexture("townmap|\(t.x),\(t.y)|\(minimapStamp)", {
                    let full = AdventureUI.minimap(game: g, size: hs.width)
                    let n = Float(g.map.size)
                    let px = Int((Float(t.y - t.x) + n / 2) / n * Float(hs.width)), py = Int((Float(t.x + t.y + 6) - n / 2) / n * Float(hs.width))
                    var b = Bitmap(width: 48, height: 48)
                    for y in 0..<48 { for x in 0..<48 {
                        let sx = px - 24 + x, sy = py - 24 + y
                        guard sx >= 0, sx < full.width, sy >= 0, sy < full.height else { continue }
                        for k in 0..<4 { b.pixels[(y * 48 + x) * 4 + k] = full.pixels[(sy * full.width + sx) * 4 + k] }
                    } }
                    return b
                })
                out.append(Quad(texture: black, x: cx + 94, y: cy, w: 50, h: 50))
                out.append(Quad(texture: tex, x: cx + 95, y: cy + 1, w: 48, h: 48))
            }
        }
        // the army display: two rows of seven rings (garrison above, the visiting army below)
        let rows = [townRingOrigins(row: 0, ui: ui), townRingOrigins(row: 1, ui: ui)]
        for row in rows {
            for o in row {
                guard let ring = ui.creatureRing(o.piece) else { continue }
                out.append(Quad(texture: uiTexture("cring|\(o.piece)", { ring.bitmap }), x: o.x + ring.x, y: o.y + ring.y, w: ring.width, h: ring.height))
            }
        }
        out += townRowQuads()
        out += townDialogQuads()
        out += caravanQuads()
        out += townBalloonQuads()
        out += shopQuads()
        out += hireQuads()
        return out
    }

    /// A click on the town screen (canvas coordinates).
    func townClick(x: Float, y: Float) {
        guard let ts = town, let g = game, let i = townOpen else { return }
        if townDialog != nil { _ = townDialogClick(x: x, y: y); return }
        if ts.hit(ts.hotspot("OK_Button"), x, y) { closeTown(); return }
        if townRowsClick(x: x, y: y) { return }
        let t = g.towns[i]
        if let tables = g.tables {
            let dwellings = tables.buildings(for: t.alignment).filter { $0.creature != nil && t.buildings.contains($0.keyword) }
            for (k, b) in dwellings.prefix(6).enumerated() where ts.hit(ts.hotspot("dwelling_\(k + 1)"), x, y) {
                if let c = b.creature, let def = tables.creature(c) {
                    let most = min(t.available[c] ?? 0, def.gold > 0 ? g.resources["Gold", default: 0] / def.gold : 99)
                    townDialog = .recruit(creature: c, count: most)
                }
                return
            }
            // a built building in the view: a dwelling recruits, the hall (or anything else) builds
            if y < 546, let lay = ts.layout(t.alignment) {
                if let top = townBuilding(at: x, y) {
                    if top.name.lowercased().hasPrefix("mage guild") { townDialog = .mageGuild(page: 0); return }
                    if ["fort", "citadel", "castle"].contains(top.name.lowercased()) {   // the creature screen (0x8b8310)
                        if castleCreatures().isEmpty { prompt = (g.tables?.strings["town.castle_no_dwellings"] ?? "You must build a creature dwelling before you can recruit creatures.", false, nil) }
                        else { townDialog = .castle }
                        return
                    }
                    if ["village hall", "town hall", "city hall"].contains(top.name.lowercased()) { townDialog = .buildList; return }
                    if top.name.lowercased() == "blacksmith", let hero = g.visitingArmy(town: i) ?? g.towns[i].garrisonHeroes.first {   // the town's blacksmith: its alignment's wares
                        let o = ShopOffer(key: "town|\(i)", title: text("blacksmith", "Blacksmith"), panel: t.alignment.capitalized, items: [], potions: [], hero: hero)
                        shop = ShopState(offer: o, panel: ui?.dialog("Blacksmith.\(o.panel)")); sound?.play("dialogue.marketplace")
                        return
                    }
                    if top.name.lowercased().contains("tavern") {   // the town's tavern: hire a hero (one a week)
                        if let r = g.tavernRefusal(town: i) { prompt = (r, false, nil) } else { hire = g.hireOffer(town: i) }
                        return
                    }
                    if let b = tables.buildings(for: t.alignment).first(where: { $0.keyword == top.name.lowercased() }), let c = b.creature, let def = tables.creature(c) {
                        let most = min(t.available[c] ?? 0, def.gold > 0 ? g.resources["Gold", default: 0] / def.gold : 99)
                        townDialog = .recruit(creature: c, count: most)
                    } else { townDialog = .buildList }
                    return
                }
                townDialog = .buildList
            }
        }
    }
    /// Messages shown over the map for a few seconds.
    var toasts: [(text: String, until: Date)] = []
    /// A Window of the Magi playing (MagiWindow.swift): the view to come back to and the next tick.
    var magiPlayback: (pan: SIMD2<Float>, level: Int, due: Date)?
    lazy var shade: MTLTexture = {
        var bm = Bitmap(width: 2, height: 2)
        for i in 0..<4 { bm.pixels[i * 4] = 30; bm.pixels[i * 4 + 1] = 20; bm.pixels[i * 4 + 2] = 10; bm.pixels[i * 4 + 3] = 190 }
        return makeTexture(bm)
    }()
    var minimapTexture: MTLTexture?
    var minimapStamp = -1
    let shroud = ShroudCache()
    var visionSignature = 0
    /// The status line shown when the mouse rests on the map: text and canvas position.
    var hover: (text: String, x: Int, y: Int)?
    var iconSheets: [String: [String: UILayer]] = [:]

    /// Bring a map cell to the middle of the map window (0x4f9060, as a click in the hero or town
    /// list does): the cell's top vertex goes to the window centre (half sizes truncated), then
    /// the scroll limits apply, so near an edge the cell is no longer centred.
    func centre(onCell c: (Int, Int)) {
        let w = mapWindow, (sx, sy) = scene.screen(x: c.0, y: c.1)
        let half = ((w.max - w.min) / zoom / 2).rounded(.towardZero)
        pan = SIMD2(Float(sx), Float(sy - 16)) - half - w.min / zoom
        clampPan()
    }
    func centre(onTown i: Int) {
        guard let g = game, i < g.towns.count else { return }
        let t = g.towns[i]
        g.level = t.z
        if let p = scene.placed.first(where: { g.town(for: $0) == i }) {
            centre(onCell: (p.cellX + p.sprite.footprint.w / 2, p.cellY + p.sprite.footprint.h / 2))
        } else { centre(onCell: (t.x, t.y)) }
    }
    /// A question or notice of the game's own (retreat, surrender): the text, whether it has
    /// Cancel beside OK, and what OK does.
    var prompt: (text: String, cancel: Bool, ok: (() -> Void)?)?
    /// A title banner and pictures for the prompt with this text (a building's description, the treasury).
    var promptAnchor: (x: Int, y: Int)? = nil   // the question's object box stands above this cell
    var promptDecor: (text: String, title: String?, items: [(picture: UILayer?, caption: String)])?
    /// Show a notice with OK, a title and pictures (a t_basic_dialog of the game's own).
    func showPrompt(_ text: String, title: String?, items: [(picture: UILayer?, caption: String)] = []) {
        prompt = (text, false, nil)
        promptDecor = (text, title, items)
    }
    var outcomeShown = false
    /// The win / lose window while it is up (EndGame.swift).
    var endGame: EndGameWindow? = nil
    /// The Final Score dialog over it after a won single scenario (FinalScore.swift).
    var finalScore: FinalScoreDialog? = nil
    var modelFigures: [String: (state: String, since: Date, until: Date)] = [:]
    /// 15000 -> "15,000"
    static func grouped(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.groupingSeparator = ","; f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }
    /// Each drawn combat stack: its cell centre and its head on screen (for the floating messages).
    var unitHeads: [(cx: Float, cy: Float, sx: Float, top: Float)] = []
    lazy var highlightRing: Sprite? = (try? resolver?.archive.payload("animation.highlight_ring.h4d")).flatMap { try? Sprite(data: $0) }
    /// When End Turn was clicked: the hourglass flips in its place (animation.hourglass.flip).
    var endTurnFlip: Date?
    /// The teleporter dialog: the chosen destination and the first one shown.
    var teleporterPicked: Int?
    var teleporterScroll = 0
    lazy var hourglassFlip: Sprite? = (try? resolver?.archive.payload("animation.hourglass.flip.h4d")).flatMap { try? Sprite(data: $0) }
    /// The computer turn's progress bar (layers.icons.progress_bar: "bar", a fill per colour, the borders).
    lazy var progressBarLayers: LayerFile? = ui?.payload("layers.icons.progress_bar.h4d").flatMap { try? LayerFile(data: $0) }
    /// The cell each walking army was last sorted on (the camera checks it at each switch).
    var followCells: [ObjectIdentifier: (x: Int, y: Int)] = [:]
    var abilityPopup: (text: String, rect: DRect)? = nil   // an ability's help, shown while right-clicked (AbilityHelp.swift)
    var messageItemHelp: String? = nil        // a found artifact's help, shown while right-clicked
    var pointerCanvas: (Float, Float) = (0, 0) { didSet { pointerSince = Date() } }
    var pointerSince = Date()
    var messageScroll = 0, messageKey = ""
    lazy var cream: MTLTexture = {
        var bm = Bitmap(width: 2, height: 2)
        for i in 0..<4 { bm.pixels[i * 4] = 255; bm.pixels[i * 4 + 1] = 255; bm.pixels[i * 4 + 2] = 224; bm.pixels[i * 4 + 3] = 255 }
        return makeTexture(bm)
    }()
    lazy var black: MTLTexture = {
        var bm = Bitmap(width: 2, height: 2)
        for i in 0..<4 { bm.pixels[i * 4 + 3] = 255 }
        return makeTexture(bm)
    }()
    func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> MTLTexture {
        uiTexture("solid|\(r),\(g),\(b)", { var bm = Bitmap(width: 2, height: 2); for i in 0..<4 { bm.pixels[i * 4] = r; bm.pixels[i * 4 + 1] = g; bm.pixels[i * 4 + 2] = b; bm.pixels[i * 4 + 3] = 255 }; return bm })
    }

    /// "Adventure Map [x,y]: <what is there>" for a map point, as the game's status line says it.
    func statusText(mapPoint m: SIMD2<Float>) -> String? {
        guard let g = game else { return nil }
        let c = cell(at: m)
        guard c.0 >= 0, c.0 < g.map.size, c.1 >= 0, c.1 < g.map.size, let cellData = g.map.cells[g.level][c.0 * g.map.size + c.1] else { return nil }
        var what: String
        if let h = g.heroes.first(where: { $0.z == g.level && $0.x == c.0 && $0.y == c.1 }) { what = h.name }
        else if let p = scene.placed.last(where: { underCursor($0, m) || onFootprint($0, c) }), p.type != "decorative" || true { what = g.describe(p).title }
        else if let t = g.describe(cellX: c.0, cellY: c.1) { what = t.title }
        else { what = ui?.terrainName(cellData, tables: g.tables) ?? "" }
        return "Adventure Map [\(c.0),\(c.1)]: \(what)"
    }

    /// The status line box: cream, black border, black text, to the right of the pointer.
    func hoverQuads() -> [Quad] {
        guard let h = hover, let ui = ui else { return [] }
        // long texts (ability help) wrap at 300 px
        let lines = ui.numberFont.measure(h.text) > 300 ? AdventureUI.wrap(h.text, font: ui.numberFont, width: 300) : [h.text]
        let w = (lines.map { ui.numberFont.measure($0) }.max() ?? 0) + 8, lh = ui.numberFont.size + 2, ht = lh * lines.count + 2
        var x = h.x + 18, y = h.y - 4
        let right = inCombat ? AdventureUI.width : AdventureUI.mapViewportWidth
        if x + w > right { x = max(0, h.x - w - 4) }
        if y + ht > AdventureUI.height { y = AdventureUI.height - ht }
        var out = [Quad(texture: black, x: x, y: y, w: w, h: ht), Quad(texture: cream, x: x + 1, y: y + 1, w: w - 2, h: ht - 2)]
        for (k, line) in lines.enumerated() {
            out.append(Quad(texture: uiTexture("num|\(line)", { ui.numberFont.render(line, colour: (0, 0, 0)) }), x: x + 4, y: y + 2 + k * lh, w: ui.numberFont.measure(line), h: ui.numberFont.size))
        }
        return out
    }
    /// Device pixels per canvas pixel of the 1024x768 UI.
    var uiScale: Float { viewSize.y / Float(AdventureUI.height) }
    lazy var white: MTLTexture = {
        var bm = Bitmap(width: 2, height: 2)
        for i in 0..<4 { bm.pixels[i * 4] = 255; bm.pixels[i * 4 + 1] = 255; bm.pixels[i * 4 + 2] = 255; bm.pixels[i * 4 + 3] = 255 }
        return makeTexture(bm)
    }()

    func uiTexture(_ key: String, _ make: () -> Bitmap) -> MTLTexture {
        if let t = uiTextures[key] { return t }
        let t = makeTexture(make())
        uiTextures.insert(t, for: key)
        if key.hasPrefix("button|") { buttonTextures.insert(ObjectIdentifier(t)) }
        return t
    }

    /// Quads of the screen chrome on the 1024x768 canvas.
    func uiQuads() -> [Quad] {
        guard let ui = ui, let g = game else { return [] }
        var out: [Quad] = []
        out += adventureFrameQuads(ui, g)
        // a resource's name once the pointer rests on its pile (material_display/<res>)
        if balloonDue {
            for name in ui.resourceNames {
                guard let h = frameLayer(ui, name), pointerCanvas.0 >= Float(h.x), pointerCanvas.0 < Float(h.x + h.width), pointerCanvas.1 >= Float(h.y), pointerCanvas.1 < Float(h.y + h.height) else { continue }
                out += helpBalloonQuads(g.tables?.interfaceTexts["material_display.\(name.lowercased())"]?.balloon ?? name, at: pointerCanvas)
            }
        }
        // messages, newest at the bottom, over the top of the map
        for (i, t) in toasts.suffix(4).enumerated() {
            let w = ui.dateFont.measure(t.text)
            let x = (AdventureUI.mapViewportWidth - w) / 2, y = 90 + i * (ui.dateFont.lineHeight + 8)
            out.append(Quad(texture: shade, x: x - 10, y: y - 4, w: w + 20, h: ui.dateFont.lineHeight + 6))
            out.append(Quad(texture: uiTexture("toast|\(t.text)", { ui.dateFont.render(t.text, colour: (255, 236, 200)) }), x: x, y: y, w: w, h: ui.dateFont.size))
        }
        out += panelButtonQuads()
        out += computerTurnQuads().modal()   // the windows from here on are modal: what is under one takes no press
        out += floaterQuads()
        out += hoverQuads()
        out += popupQuads().modal()
        out += creatureDialogQuads().modal()
        out += adventureDialogQuads().modal()
        out += armyPopupQuads().modal()
        out += overviewQuads().modal()
        out += marketQuads().modal()
        out += spellBookQuads().modal()
        out += optionsQuads().modal()
        out += hireQuads().modal()
        out += mapRecruitQuads().modal()
        out += puzzleQuads().modal()
        out += thievesGuildQuads().modal()
        out += shopQuads().modal()
        out += sanctuaryQuads().modal()
        out += levelUpQuads().modal()
        out += bootyQuads().modal()   // the spoils come before the level-ups (0x7fcdb0 runs first) [inferred]
        out += splitQuads().modal()
        out += choiceQuads().modal()
        out += heroPickQuads().modal()
        out += skillDialogQuads().modal()
        out += teleporterQuads().modal()
        out += charmDialogQuads().modal()
        out += enemyRunsQuads().modal()
        out += caravanQuads().modal()
        out += messageBoxQuads().modal()
        out += saveDialogQuads().modal()
        out += menuQuads()
        return out
    }
    var showBlocked = false   // debug: mark every cell a hero cannot enter
    lazy var redDot: MTLTexture = {
        var bm = Bitmap(width: 6, height: 6)
        for i in 0..<36 { bm.pixels[i * 4] = 255; bm.pixels[i * 4 + 3] = 200 }
        return makeTexture(bm)
    }()

    init(device: MTLDevice, scenes: [MapScene], pixelFormat: MTLPixelFormat) throws {
        self.device = device
        self.scenes = scenes
        queue = device.makeCommandQueue()!
        let lib = try device.makeLibrary(source: shaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "vmain")
        desc.fragmentFunction = lib.makeFunction(name: "fmain")
        desc.colorAttachments[0].pixelFormat = pixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
        vertexBuffer = device.makeBuffer(length: 1 << 20, options: .storageModeShared)!
        super.init()
        uiTextures.onEvict = { [unowned self] key, t in if key.hasPrefix("button|") { self.buttonTextures.remove(ObjectIdentifier(t)) } }
        pan = SIMD2(Float(scenes[0].width) / 2 - 640, Float(scenes[0].height) / 2 - 400)
    }

    func texture(for img: SpriteImage, of name: String) -> MTLTexture {
        let key = name + "|" + img.name
        if let t = textures[key] { return t }
        let t = makeTexture(img.bitmap)
        textures.insert(t, for: key)
        return t
    }

    func makeTexture(_ bm: Bitmap) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: bm.width, height: bm.height, mipmapped: false)
        d.usage = .shaderRead
        let t = device.makeTexture(descriptor: d)!
        bm.pixels.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, bm.width, bm.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: bm.width * 4) }
        return t
    }

    var timelines: [String: [(frame: SpriteImage, shadow: SpriteImage?)]] = [:]

    /// The object's current frame (and shadow) at time t. An adv_object runs at its model's fps
    /// from its own phase as heroes4.exe draws it (0x412320: ((ms + phase) * fps / 1000) % frames,
    /// re/adventure_animation_phase_spec.md); other sprites (a creature's standing sequence) by the
    /// file's speed.
    func frame(of p: MapScene.Placed, at t: Double) -> (SpriteImage, SpriteImage?) {
        if timelines[p.name] == nil { timelines[p.name] = p.sprite.timeline }
        let tl = timelines[p.name]!
        guard !tl.isEmpty else { return (p.image, p.shadow) }
        let index: Int
        if p.sprite.isAdvObject { index = p.sprite.animationFrame(ms: Int(t * 1000), phase: p.animationPhase, frames: tl.count) }
        else {
            let speed = tl[0].frame.speed
            index = Int(t / (speed > 0 ? Double(speed) / 60.0 : 0.125)) % tl.count
        }
        let e = tl[index]
        return (e.frame, e.shadow ?? p.shadow)
    }
    /// A wandering stack's ring frame: each actor's highlight gets its own phase, rand() % (frames x
    /// frame time) (0x4034b0 -> 0x402b60), here hashed from the stack's map record.
    func ringFrame(_ ring: Sprite, of p: MapScene.Placed, at t: Double) -> SpriteImage {
        let n = ring.frames.count, ms = 80
        let phase = MapScene.animationPhase(cycle: n * ms, x: p.cellX, y: p.cellY, level: scene.level, salt: p.seq &+ 1)
        return ring.frames[((Int(t * 1000) + phase) / ms) % n]
    }

    /// The map cell under a map-canvas point (rounding x and y separately picks the diamond).
    func cell(at m: SIMD2<Float>) -> (Int, Int) {
        let u = (m.x - Float(scene.map.size * 32 + 32)) / 32, v = (m.y - 32) / 16   // u = y - x, v = x + y
        return (Int(((v - u) / 2).rounded()), Int(((v + u) / 2).rounded()))
    }

    /// Is the point on an opaque pixel of the object's picture?
    func underCursor(_ p: MapScene.Placed, _ m: SIMD2<Float>) -> Bool {
        guard Float(p.x) <= m.x, m.x < Float(p.x + p.image.bitmap.width), Float(p.y) <= m.y, m.y < Float(p.y + p.image.bitmap.height) else { return false }
        let bm = p.image.bitmap
        return bm.pixels[((Int(m.y) - p.y) * bm.width + Int(m.x) - p.x) * 4 + 3] > 0
    }

    /// Is the cell inside the object's footprint?
    func onFootprint(_ p: MapScene.Placed, _ c: (Int, Int)) -> Bool {
        c.0 >= p.cellX && c.0 < p.cellX + p.sprite.footprint.w && c.1 >= p.cellY && c.1 < p.cellY + p.sprite.footprint.h
    }

    /// The creature dialog (layers.dialog.army_right_click) opened by a right click on a
    /// wandering stack; drawn centred on the canvas.
    var creatureDialog: (creature: CreatureDef, count: Int, extra: [(creature: CreatureDef, count: Int)])?
    static let dialogOrigin = Renderer.armyInfoOrigin

    /// Is a canvas point on the open creature dialog (and on its Close button)?
    func onDialog(_ x: Float, _ y: Float) -> (inside: Bool, close: Bool) {
        guard creatureDialog != nil, let ui = ui, let d = ui.dialog("army_right_click"), let bg = d["Background"] else { return (false, false) }
        let (ox, oy) = Renderer.dialogOrigin
        let inside = x >= Float(ox) && x < Float(ox + bg.width) && y >= Float(oy) && y < Float(oy + bg.height)
        var close = false
        if let c = d["Close_Button"] { close = x >= Float(ox + c.x) && x < Float(ox + c.x + c.width) && y >= Float(oy + c.y) && y < Float(oy + c.y + c.height) }
        return (inside, close)
    }

    /// The quads of the creature dialog: the layout's images, the stack's portrait in the first
    /// circle with its size below, name, level, alignment, abilities and the stat values under
    /// their icons.
    /// A stack's size as the game words it (strings creature text: few ... thousands).
    static func armySizeWord(_ n: Int, _ strings: [String: String]) -> String {
        let bands: [(Int, String)] = [(5, "few"), (10, "several"), (20, "band"), (50, "dozens"), (100, "scores"), (250, "company"), (500, "hundreds"), (1000, "host"), (2000, "legion")]
        let key = bands.first { n < $0.0 }?.1 ?? "thousands"
        return strings["\(key).creatures"] ?? key
    }
    /// A wandering stack (or a garrison's troops): a neutral army at level 0 -- size words, no numbers.
    func creatureDialogQuads() -> [Quad] {
        guard let cd = creatureDialog else { return [] }
        let members: [ArmyMember?] = [.stack(cd.creature, cd.count)] + cd.extra.map { .stack($0.creature, $0.count) }
        let title = game?.tables?.strings["right_click_title.neutral_army"] ?? "Neutral Army"
        return armyInfoQuads(slots: members, level: 0, title: title, selected: 0, army: nil, moraleAlignment: nil, button: nil)
    }

    /// Which of the game's cursors fits what is under a map point: attack over a wandering
    /// stack, activate over something to visit, move over walkable ground, blocked elsewhere.
    func cursorKind(mapPoint m: SIMD2<Float>) -> String {
        cursorFrameIndex = nil
        // over the shroud nothing is known: the plain pointer
        if let g = game, g.fogState(cell(at: m).0, cell(at: m).1) == GameState.fogUnexplored { return "normal" }
        var kind = pointerKind(mapPoint: m)
        // an army on the cell, on land or aboard, or an empty ship (0x521360): attack, exchange,
        // or activate / Boat_Activate to board
        let army = game.flatMap { g in g.heroes.first.flatMap { $0.z == g.level ? g.armyCursor(for: $0, at: cell(at: m).0, cell(at: m).1) : nil } }
        if let a = army { kind = a }
        // aboard, a cell with nothing to visit: the planner afloat decides, Boat_Move over the
        // water, Anchor for the landing (0x4f6780)
        else if ["move", "blocked"].contains(kind), let g = game, let h = g.heroes.first, h.boat != nil, h.z == g.level {
            let c = cell(at: m)
            kind = g.afloatMoveCursor(for: h, at: c.0, c.1)
        }
        // a free cell where a wandering stack would fall on the hero: the danger pointer
        // a fight there -- a stack, an enemy army, or a cell in the guard zone of a stack the player
        // sees -- the crossed swords (cursor.attack; 0x4f6780 never uses the single sword)
        if ["move", "Boat_Move", "Anchor"].contains(kind), let g = game, let h = g.heroes.first {
            let c = cell(at: m)
            if g.seenThreat(to: h, at: c.0, c.1) != nil { kind = "attack" }
        }
        guard ["move", "Boat_Move", "Anchor", "attack", "activate", "exchange", "Boat_Activate", "Danger_Zone"].contains(kind), let g = game, let h = g.heroes.first else { return kind }
        guard h.z == g.level else { return "normal" }
        // the days to get there pick the frame; an object is reached from the cell before it
        var c = cell(at: m)
        var onThing = army != nil
        if kind != "move", army == nil, let p = scene.placed.last(where: { g.isVisitable($0) && (underCursor($0, m) || onFootprint($0, c)) }) {
            c = g.monster(for: p) != nil || g.town(for: p) == nil ? (p.cellX, p.cellY) : g.gateCells(p)[0]
            onThing = true
        }
        let key = c.0 * g.map.size + c.1 + h.x * 1_000_003 + h.y * 7919 + Int(h.movement * 10) * 104729
        if dayCache?.cell != key {
            var days = g.daysToReach(h, c)
            if days == nil, onThing {   // an object or army: the cheapest free neighbour
                for dx in -1...1 { for dy in -1...1 where dx != 0 || dy != 0 {
                    if let d = g.daysToReach(h, (c.0 + dx, c.1 + dy)) { days = min(days ?? d, d) }
                } }
            }
            dayCache = (key, days)
        }
        cursorFrameIndex = min(4, max(1, dayCache?.days ?? 1)) - 1
        return kind
    }
    func pointerKind(mapPoint m: SIMD2<Float>) -> String {
        guard let g = game else { return "normal" }
        let c = cell(at: m)
        if let p = scene.placed.last(where: { g.isVisitable($0) && (underCursor($0, m) || onFootprint($0, c)) }) {
            if g.monster(for: p) != nil {
                // a stack not seen now is not there for the player
                if let i = g.monster(for: p), g.monsterSeen(i) { return "attack" }
                return g.passability.isFree(c.0, c.1) ? "move" : "blocked"
            }
            // a town, garrison or mine: friendly or empty to enter, else the fight (vtable+0x20)
            if let h = g.heroes.first, h.z == g.level, let k = g.ownedObjectCursor(for: h, p) { return k }
            return "activate"
        }
        if g.heroes.contains(where: { $0.z == g.level && $0.x == c.0 && $0.y == c.1 }) { return "normal" }
        return g.passability.isFree(c.0, c.1) ? "move" : "blocked"
    }

    /// The right-click box: what it says and where its top-left corner is on the canvas.
    var popup: (title: String, lines: [String], x: Int, y: Int)?
    var popupSize = (w: 0, h: 0)
    /// Is a canvas point on the open box?
    func onPopup(_ x: Float, _ y: Float) -> Bool {
        guard let p = popup else { return false }
        return x >= Float(p.x) && x < Float(p.x + popupSize.w) && y >= Float(p.y) && y < Float(p.y + popupSize.h)
    }

    /// A right click on the map: describe the hero or the object there (topmost drawn wins)
    /// in a box near the canvas point; nothing there clears it.
    func inspect(mapPoint m: SIMD2<Float>, canvas: (Float, Float)) {
        popup = nil
        creatureDialog = nil
        guard let g = game, let ui = ui else { return }
        let c = cell(at: m)
        var text: (title: String, body: [String])?
        // an army on the cell (0x4d7300 before the objects): its right-click window -- the
        // player's, or another colour's one the player sees
        if let h = g.heroes.first(where: { $0.z == g.level && Int($0.position.x.rounded()) == c.0 && Int($0.position.y.rounded()) == c.1 })
            ?? g.enemyHeroes.first(where: { $0.z == g.level && $0.x == c.0 && $0.y == c.1 && g.isVisible($0) }) {
            armyPopup = ArmyPopup(army: h); return
        }
        else if let p = scene.placed.last(where: { underCursor($0, m) || onFootprint($0, c) }) {
            // a town (t_town vt+0x94 = 0x442a60): the army window of its garrison, whoever owns it
            if let i = g.town(for: p) { armyPopup = ArmyPopup(town: i); return }
            // a quest hut, gate or guard (0x7ee020): one text, no title
            if ["seers_hut", "quest_gate", "quest_guard"].contains(p.type), let t = g.questHelp(p) { text = ("", [t]) }
            else if let i = g.monster(for: p), !g.monsterSeen(i) { text = g.describe(cellX: c.0, cellY: c.1) }   // an unseen stack is not there for the player
            else if let i = g.monster(for: p), let def = g.tables?.creature(g.monsters[i].creature) {   // a wandering stack gets the creature dialog
                creatureDialog = (def, g.monsters[i].count, g.monsters[i].extra.compactMap { e in g.tables?.creature(e.creature).map { ($0, e.count) } })
                return
            }
            // a garrison (t_adv_garrison vt+0x94 = 0x442a60, as a town): the army window of its troops
            else if p.type == "garrison", g.objectStates["\(g.level)|\(p.cellX)|\(p.cellY)"]?.isGarrison == true { armyPopup = ArmyPopup(garrison: p); return }
            else if !(g.monster(for: p).map { !g.monsterSeen($0) } ?? false) { text = g.describe(p) }
        }
        else { text = g.describe(cellX: c.0, cellY: c.1) }
        guard let t = text else { return }
        // one string, first letter capitalised (0x8e135e), in a basic dialog centred on the pointer
        // with its top edge there, kept on the screen (0x5595d0 vmode 0, 0x721a40)
        let body = ([t.title] + t.body.filter { $0 != t.title }).filter { !$0.isEmpty }.joined(separator: "\n")
        let whole = body.prefix(1).uppercased() + body.dropFirst()
        guard let d = basicDialog(text: whole) else { return }
        var x = Int(canvas.0) - d.W / 2, y = Int(canvas.1)
        x = max(0, min(x, AdventureUI.width - d.W)); y = max(0, min(y, AdventureUI.height - d.H))
        popup = (t.title, [whole], x, y)
        popupSize = (d.W, d.H)
        _ = ui
    }

    /// The quads of the right-click box.
    func popupQuads() -> [Quad] {
        guard let p = popup, let d = basicDialog(text: p.lines.first ?? p.title) else { return [] }
        popupSize = (d.W, d.H)
        return basicDialogQuads(d, x: p.x, y: p.y)
    }

    /// A click on the map at a map-canvas point: visit the object there, or walk to the cell.
    func click(mapPoint m: SIMD2<Float>) {
        guard let g = game else { return }
        // a sanctuary holding one of the player's armies: leave it?
        if let p = scene.placed.last(where: { ($0.type == "sanctuary" || $0.type == "sea_sanctuary") && g.sanctuaryGuests["\(g.level)|\($0.cellX)|\($0.cellY)"] != nil && (self.underCursor($0, m) || self.onFootprint($0, cell(at: m))) }) {
            g.askLeaveSanctuary("\(g.level)|\(p.cellX)|\(p.cellY)"); return
        }
        guard let hero = g.heroes.first, hero.z == g.level else { return }   // viewing the other level: nothing to do there
        var (x, y) = cell(at: m)
        func underCursor(_ p: MapScene.Placed) -> Bool { self.underCursor(p, m) }
        func onFootprint(_ p: MapScene.Placed) -> Bool { self.onFootprint(p, (x, y)) }
        // an army on the clicked cell (in front of a town's gate too): met or attacked (0x522560)
        if g.enemyAt(x, y) != nil || g.heroes.contains(where: { $0 !== hero && $0.z == g.level && ($0.x, $0.y) == (x, y) }) { g.click(hero: hero, x: x, y: y); return }
        // a visitable object under the cursor or on the clicked cell (topmost drawn wins): walk next to it and use it
        if let p = scene.placed.last(where: { g.isVisitable($0) && (underCursor($0) || onFootprint($0)) }) {
            g.click(hero: hero, pickup: p)
            return
        }
        // sailing, or a ship to board
        if hero.boat != nil || g.boat(at: x, y) != nil { g.click(hero: hero, x: x, y: y); return }
        if !g.passability.isFree(x, y) {
            // Clicked on something you cannot stand on. If an object's picture is under the cursor
            // (a bridge deck is drawn well above its cells), go to the nearest free cell of its
            // footprint; otherwise to the nearest free cell around the click.
            var best: (Int, Int)?
            var bestD = Float.infinity
            for p in scene.placed where underCursor(p) {
                for i in 0..<p.sprite.footprint.w {
                    for j in 0..<p.sprite.footprint.h where g.passability.isFree(p.cellX + i, p.cellY + j) {
                        let (cx, cy) = screen(Float(p.cellX + i), Float(p.cellY + j))
                        let d = (cx - m.x) * (cx - m.x) + (cy - m.y) * (cy - m.y)
                        if d < bestD { bestD = d; best = (p.cellX + i, p.cellY + j) }
                    }
                }
            }
            if best == nil, let c = g.freeCell(near: x, y), max(abs(c.0 - x), abs(c.1 - y)) <= 2 { best = c }
            guard let b = best else { return }
            (x, y) = b
        }
        g.click(hero: hero, x: x, y: y)
    }

    /// The game's own path arrows: adv_object.internal.<green|red>_arrow.<straight|left|right>.<dir> / .dest
    func arrowSprite(_ name: String, prefix: String = "adv_object.internal") -> Sprite? {
        let key = "\(prefix).\(name)"
        if let s = actorSprites[key] { return s }
        guard let r = resolver, let e = r.entry("\(prefix).\(name).h4d"), let s = try? Sprite(data: r.archive.payload(e)) else { return nil }
        actorSprites[key] = s
        return s
    }

    /// Screen centre of a (fractional) cell.
    func screen(_ x: Float, _ y: Float) -> (Float, Float) {
        ((y - x) * 32 + Float(scene.map.size * 32 + 32), (x + y) * 16 + 32)
    }

    /// A loaded actor sequence by entry name.
    func actorSprite(_ entry: String) -> Sprite? {
        if actorSprites[entry] == nil, let r = resolver {
            do { actorSprites[entry] = try Sprite(data: r.archive.payload(entry)) } catch { print("actor: \(entry): \(error)") }
        }
        return actorSprites[entry]
    }
    var gaits: [String: ArmyGait] = [:]
    /// The walk model of an adv_actor (re/adventure_walk_spec.md §2): the distances in its header,
    /// the frames of its walk sequences (+0x60) and the states' speed bytes.
    func gait(_ model: String) -> ArmyGait {
        if let g = gaits[model] { return g }
        var g = ArmyGait()
        if let r = resolver, let e = r.entry("adv_actor.\(model).h4d"), let a = try? AdvActor(data: r.archive.payload(e)) {
            var frames: [String: Int] = [:], speed: [String: Int] = [:]
            for st in ["prewalk", "walk", "postwalk", "attack"] {
                speed[st] = a.state(st)?.speed
                if let seq = r.sequence(actor: model, state: st, facing: "sw"), let sp = actorSprite(seq) { frames[st] = max(1, sp.timeline.count) }
            }
            g = ArmyGait(pre: a.prewalk, loop: a.walkLoop, post: a.postwalk, frames: frames, speed: speed)
        }
        gaits[model] = g
        return g
    }
    /// The frame of an actor sequence to draw: a walk state's own frame; else, given the
    /// adv_actor state's speed byte, frame ((ms - start) / (1000 / speed)) % frames as heroes4.exe
    /// times an actor's idle loop (0x41ac12 / 0x41afd0); else by the file's speed.
    func actorFrame(_ s: Sprite, state: String?, frame: Int, at t: Double, stateSpeed: Int? = nil) -> (SpriteImage?, SpriteImage?) {
        var f = s.frames.first, sh = f.flatMap { s.shadow(for: $0) }
        let tl = s.timeline
        guard !tl.isEmpty else { return (f, sh) }
        let index: Int
        if let st = state, st != "wait" { index = min(max(0, frame), tl.count - 1) }
        else if let sp = stateSpeed, sp > 0 { index = Int(t * 1000) / (1000 / sp) % tl.count }
        else { index = Int(t / (tl[0].frame.speed > 0 ? Double(tl[0].frame.speed) / 60.0 : 0.125)) % tl.count }
        f = tl[index].frame; sh = tl[index].shadow
        return (f, sh)
    }

    /// The adv_actor model offset an actor's images are drawn at from its position (the cell's
    /// top vertex; 0x429100 / 0x429fd0); zero without a model.
    static func actorImageOffset(_ model: AdvActor?) -> (x: Int, y: Int) { model.map { ($0.offset.x, $0.offset.y) } ?? (0, 0) }
    /// The remake's anchor correction, matched to the original's screenshots (the hooves and a
    /// stack's feet on their ring, the ring on the cell centre with the arrows): a hero-type
    /// actor (hero, ship) sits (4, 10) below its model offset, a wandering stack (-1, 25) below
    /// (an adv_object picture of a stack: (0, 18)). The exe-literal offsets drew both too high.
    static let heroAnchorFix = (x: 4, y: 10), stackAnchorFix = (x: -1, y: 25), stackObjectAnchor = (x: 0, y: 18)
    /// Where a ring (an army's highlight subimage) is drawn from so that the centre of its
    /// images' union box lies on `centre`, the cell centre: 0x4034b0 keeps the union box's
    /// centre (left + (right - left) / 2, truncated) and 0x402940 draws each frame at the actor's
    /// position + (0, 16) less that centre plus the frame's box. The same cell point anchors the
    /// path arrows and the X (t_path_arrow objects drawn from the cell's top vertex, 0x4d8250),
    /// so arrows, X and rings line up.
    static func ringOrigin(_ ring: Sprite, centre: (x: Int, y: Int)) -> (x: Int, y: Int)? {
        guard let b = unionBox(ring) else { return nil }
        return (centre.x - (b.left + (b.right - b.left) / 2), centre.y - (b.top + (b.bottom - b.top) / 2))
    }
    /// The union of a sprite's frame boxes (nil without frames).
    static func unionBox(_ s: Sprite) -> (left: Int, top: Int, right: Int, bottom: Int)? {
        guard let first = s.frames.first else { return nil }
        return s.frames.dropFirst().reduce((first.box.left, first.box.top, first.box.right, first.box.bottom)) { b, f in
            (min(b.0, f.box.left), min(b.1, f.box.top), max(b.2, f.box.right), max(b.3, f.box.bottom)) }
    }

    /// The pieces of one army at time t (heroes4.exe t_abstract_adv_actor): the selection ring
    /// under it, its shadow (drawn with the other shadows), the current sequence frame, and the
    /// owner's flag.
    func heroParts(_ h: Hero, at t: Double) -> (ring: Quad?, shadow: Quad?, body: Quad?, flag: Quad?) {
        guard let r = resolver else { print("hero: no resolver"); return (nil, nil, nil, nil) }
        // the state the walk or the meeting set (prewalk / walk / postwalk / attack), else wait;
        // at sea the army is drawn as its ship (adv_actor.ships.<alignment>)
        // (a hero's custom model, 0x72e080, when the archive holds it, else its class model)
        let custom = game?.armyModel(h) ?? h.model
        let actorName = custom != h.model && r.sequence(actor: custom, state: "wait", facing: h.facing) == nil ? h.model : custom
        var state = h.animState ?? "wait"
        if r.sequence(actor: actorName, state: state, facing: h.facing) == nil { state = h.isWalking ? "walk" : "wait" }
        guard let entry = r.sequence(actor: actorName, state: state, facing: h.facing) else { print("hero: no sequence for \(h.actor) \(state) \(h.facing)"); return (nil, nil, nil, nil) }
        guard let s = actorSprite(entry) else { return (nil, nil, nil, nil) }
        let model = actorModel(actorName)
        let (frame, shadow) = actorFrame(s, state: state, frame: h.animFrame, at: t, stateSpeed: model?.state(state)?.speed)
        let (px, py) = h.position
        let (sx, sy0) = screen(px, py)
        let sy = sy0 - (game.map { h.elevation(in: $0.passability) } ?? 0)   // raised on bridges
        // The actor's position is the cell's top vertex (the anchor objects are drawn from);
        // heroes4.exe draws every actor's images (heroes, heroless armies, ships, wandering
        // stacks) from the position plus the adv_actor model offset (0x429100 / 0x429fd0:
        // model +4 / +8) -- about (-4, -25) for a hero model, (0, 0) for a ship -- and its ring
        // centred on the cell centre (ringOrigin).
        let mo = Renderer.actorImageOffset(model), off = (x: mo.x + Renderer.heroAnchorFix.x, y: mo.y + Renderer.heroAnchorFix.y)
        let posX = Int(sx), posY = Int(sy) - 16
        let ox = posX + off.x + Int(s.origin.x), oy = posY + off.y + Int(s.origin.y)
        var parts: (ring: Quad?, shadow: Quad?, body: Quad?, flag: Quad?) = (nil, nil, nil, nil)
        // the selected army's ring (adv_object.internal.selected.army, 8 turning frames) on the cell centre
        if h === game?.heroes.first, let ring = arrowSprite("selected.army"), !ring.frames.isEmpty,
           let (rx, ry) = Renderer.ringOrigin(ring, centre: (Int(sx), Int(sy))) {
            let f = ring.frames[Int(t / 0.1) % ring.frames.count]
            parts.ring = Quad(texture: texture(for: f, of: "selected.army"), x: rx + f.box.left, y: ry + f.box.top, w: f.bitmap.width, h: f.bitmap.height)
        }
        if let sh = shadow { parts.shadow = Quad(texture: texture(for: sh, of: entry), x: ox + sh.box.left, y: oy + sh.box.top, w: sh.bitmap.width, h: sh.bitmap.height) }
        if let f = frame { parts.body = Quad(texture: texture(for: f, of: entry), x: ox + f.box.left, y: oy + f.box.top, w: f.bitmap.width, h: f.bitmap.height) }
        // the owner's flag at the actor model's flag point (an army with no owner, 6, has none)
        // (its phase keyed by the army, an empty ship's by its cell, so it does not jump as it walks)
        let id = ObjectIdentifier(h).hashValue, phase = h.actor.isEmpty ? (h.x, h.y) : (id & 0xffff, (id >> 16) & 0xffff)
        parts.flag = actorFlag(actor: actorName, owner: h.owner, imageX: posX + off.x, imageY: posY + off.y, cellX: phase.0, cellY: phase.1, at: t)
        if ProcessInfo.processInfo.environment["H4DEBUG"] != nil {
            let out = [parts.ring, parts.shadow, parts.body, parts.flag].compactMap { $0 }
            print("hero: \(entry) at cell (\(px),\(py)) screen (\(sx),\(sy)) origin \(s.origin) frame \(frame?.name ?? "-") box \(frame.map { "\($0.box)" } ?? "-") -> \(out.map { "(\($0.x),\($0.y) \($0.w)x\($0.h))" })")
        }
        return parts
    }

    /// The quads of one army at time t, in its own drawing order (ring, shadow, body, flag).
    func heroQuads(_ h: Hero, at t: Double) -> [Quad] {
        let p = heroParts(h, at: t)
        return [p.ring, p.shadow, p.body, p.flag].compactMap { $0 }
    }

    /// One piece of the adventure map's object sort (re/adventure_draw_order_spec.md §3): an
    /// object's 32-pixel column, its flag, or an army's ring, body or flag.
    struct MapPiece {
        var key: Int          // depth - (x + y): larger is further back
        var seq: Int          // the object's place in the map (earlier is behind on a tie)
        var sub: Int          // the subimage's index within its object
        var quads: [Quad]
        var body = false      // an army's body: shown through what stands in front of it
    }
    /// The draw order of the pieces (0x406f00): key descending, then seq, then subimage index.
    static func drawsBefore(_ a: MapPiece, _ b: MapPiece) -> Bool { DrawOrder.before((a.key, a.seq, a.sub), (b.key, b.seq, b.sub)) }
    /// Seq bases for objects the remake does not have in the map's list: empty boats, then armies
    /// (made after the map is loaded), then path arrows (made when a route is shown).
    static let boatSeq = 1 << 24, armySeq = 1 << 25, arrowSeq = 1 << 26

    /// An overlay object's pieces: one per 32-pixel column of its picture (0x7d1d10), each at
    /// the column's depth from the model, then its flag at the depth of the frontmost column
    /// it meets (0x411a40).
    func columnPieces(sprite s: Sprite, quads: [Quad], flag: Quad?, anchorX: Int, anchorY: Int, cellX: Int, cellY: Int, seq: Int) -> [MapPiece] {
        let b = s.imageBounds
        guard b.right > b.left else { return [MapPiece(key: DrawOrder.key(depth: DrawOrder.armyDepth, cellX: cellX, cellY: cellY), seq: seq, sub: 0, quads: quads + (flag.map { [$0] } ?? []))] }
        let c0 = Int((Double(b.left) / 32).rounded(.down)), c1 = Int((Double(b.right) / 32).rounded(.up))
        var out: [MapPiece] = []
        for c in c0..<c1 {
            let clip = (x: anchorX + 32 * c, y: anchorY + b.top, w: 32, h: b.bottom - b.top)
            out.append(MapPiece(key: DrawOrder.key(depth: s.columnDepth(c), cellX: cellX, cellY: cellY), seq: seq, sub: c - c0, quads: quads.map { var q = $0; q.clip = clip; return q }))
        }
        if let f = flag {
            let fx0 = f.x - anchorX, fx1 = fx0 + f.w, fy0 = f.y - anchorY, fy1 = fy0 + f.h
            var depth: Int? = nil
            for c in c0..<c1 where max(32 * c, b.left) < fx1 && min(32 * c + 32, b.right) > fx0 && b.top < fy1 && b.bottom > fy0 {
                depth = min(depth ?? Int.max, s.columnDepth(c))
            }
            let d = depth ?? -((s.flagPoint?.y ?? 0) / 16)
            out.append(MapPiece(key: DrawOrder.key(depth: d, cellX: cellX, cellY: cellY), seq: seq, sub: c1 - c0, quads: [f]))
        }
        return out
    }

    /// An army's pieces (0x403950: every subimage at the model's depth, -1): [ring], body, [flag].
    func armyPieces(ring: Quad?, body: Quad?, flag: Quad?, cell: (x: Int, y: Int), seq: Int) -> [MapPiece] {
        let key = DrawOrder.key(depth: DrawOrder.armyDepth, cellX: cell.x, cellY: cell.y)
        var out: [MapPiece] = []
        if let r = ring { out.append(MapPiece(key: key, seq: seq, sub: 0, quads: [r])) }
        if let q = body { out.append(MapPiece(key: key, seq: seq, sub: 1, quads: [q], body: true)) }
        if let f = flag { out.append(MapPiece(key: key, seq: seq, sub: 2, quads: [f])) }
        return out
    }

    /// The see-through pass (0x77fd10, last loop): in every 32x32 tile where anything but an army
    /// body is drawn after an army's body, the body is drawn again at alpha 8 of 15, cut to the tile.
    static func ghostQuads(_ pieces: [MapPiece]) -> [Quad] {
        func rect(_ q: Quad) -> (Int, Int, Int, Int) {
            guard let c = q.clip else { return (q.x, q.y, q.x + q.w, q.y + q.h) }
            return (max(q.x, c.x), max(q.y, c.y), min(q.x + q.w, c.x + c.w), min(q.y + q.h, c.y + c.h))
        }
        func tiles(_ r: (Int, Int, Int, Int)) -> [Int64] {
            guard r.2 > r.0, r.3 > r.1 else { return [] }
            var t: [Int64] = []
            for ty in (r.1 >> 5)...((r.3 - 1) >> 5) { for tx in (r.0 >> 5)...((r.2 - 1) >> 5) { t.append(Int64(ty) << 32 | Int64(UInt32(bitPattern: Int32(tx)))) } }
            return t
        }
        var front = Set<Int64>()   // tiles with a non-body piece in front of what comes next (scanning back to front)
        var out: [Quad] = []
        for p in pieces.reversed() {
            if p.body {
                for q in p.quads {
                    let r = rect(q)
                    for k in tiles(r) where front.contains(k) {
                        let tx = Int(Int32(truncatingIfNeeded: k)) << 5, ty = Int(k >> 32) << 5
                        var g = q; g.alpha = 8.0 / 15
                        let x0 = max(tx, r.0), y0 = max(ty, r.1), x1 = min(tx + 32, r.2), y1 = min(ty + 32, r.3)
                        g.clip = (x0, y0, x1 - x0, y1 - y0)
                        out.append(g)
                    }
                }
            } else {
                for q in p.quads { for k in tiles(rect(q)) { front.insert(k) } }
            }
        }
        return out
    }

    /// The map rectangle the drawable shows (world pixels), with a margin: from the drawable's left
    /// edge, which is frameOffset canvas pixels left of the frame's origin.
    func viewWorld(margin m: Float) -> (Float, Float, Float, Float) {
        let x0 = pan.x - frameOffset * uiScale / zoom
        return (x0 - m, pan.y - m, x0 + viewSize.x / zoom + m, pan.y + viewSize.y / zoom + m)
    }
    func quads(at t: Double) -> [Quad] {
        var out = terrain
        var underlays: [(seq: Int, quads: [Quad])] = []
        var shadows: [Quad] = []
        var pieces: [MapPiece] = []
        let (minX, minY, maxX, maxY) = viewWorld(margin: 512)
        if let g = game {
            // empty ships on the water
            for (i, b) in g.boats.enumerated() where b.z == g.level && g.fogState(b.x, b.y) != GameState.fogUnexplored {
                let ship = Hero(actor: "", x: b.x, y: b.y, movement: 0)
                ship.boat = b.alignment; ship.facing = "sw"; ship.owner = b.owner ?? 6
                let p = heroParts(ship, at: t)
                if let s = p.shadow { shadows.append(s) }
                pieces += armyPieces(ring: p.ring, body: p.body, flag: p.flag, cell: (b.x, b.y), seq: Renderer.boatSeq + i)
            }
            var arrowIndex = 0
            for (i, h) in (g.heroes + g.enemyHeroes.filter { g.isVisible($0) }).enumerated() where h.z == g.level {
                for a in (g.heroes.contains(where: { $0 === h }) && settings.showMovementPath ? g.arrows(for: h) : []) {   // (the player's armies; their colour need not be the first)
                    // the arrows are map objects of their own (t_path_arrow) and ride up onto bridges
                    guard let s = arrowSprite(a.name), let f = s.frames.first else { continue }
                    let raise = g.passability.elevation(a.x, a.y)
                    let (sx, sy) = screen(Float(a.x), Float(a.y))
                    let ax = Int(sx), ay = Int(sy - raise) - 16
                    let ox = ax + Int(s.origin.x), oy = ay + Int(s.origin.y)
                    if let sh = s.shadow(for: f) { shadows.append(Quad(texture: texture(for: sh, of: a.name), x: ox + sh.box.left, y: oy + sh.box.top, w: sh.bitmap.width, h: sh.bitmap.height)) }
                    let q = Quad(texture: texture(for: f, of: a.name), x: ox + f.box.left, y: oy + f.box.top, w: f.bitmap.width, h: f.bitmap.height)
                    pieces += columnPieces(sprite: s, quads: [q], flag: nil, anchorX: ax, anchorY: ay, cellX: a.x, cellY: a.y, seq: Renderer.arrowSeq + arrowIndex)
                    arrowIndex += 1
                }
                let p = heroParts(h, at: t)
                if let s = p.shadow { shadows.append(s) }
                pieces += armyPieces(ring: p.ring, body: p.body, flag: p.flag, cell: h.drawCell, seq: Renderer.armySeq + i)
            }
        }
        for p in scene.placed {
            if Float(p.anchorX) < minX || Float(p.anchorX) > maxX || Float(p.anchorY) < minY || Float(p.anchorY) > maxY { continue }
            // under the shroud nothing shows; a wandering army only where it is seen now
            // (other objects are drawn and the shroud laid over them cell by cell, as the original does)
            if let g = game, g.fogEnabled {
                if p.type == "random_monster" || p.type == "monster" || p.type == "army", let i = g.monster(for: p), !g.monsterSeen(i) { continue }
            }
            // a wandering stack stands in the turning dashed ring (animation.highlight_ring), centred
            // on its cell centre as an army's ring is (p.anchor is the cell's top vertex)
            var ring: Quad? = nil
            if let g = game, let i = g.monster(for: p), g.monsters[i].bank == nil, let r = highlightRing, !r.frames.isEmpty,
               let (rx, ry) = Renderer.ringOrigin(r, centre: (p.anchorX, p.anchorY + 16)) {
                let f = ringFrame(r, of: p, at: t)
                ring = Quad(texture: texture(for: f, of: "highlight_ring"), x: rx + f.box.left, y: ry + f.box.top, w: f.bitmap.width, h: f.bitmap.height)
            }
            var (f, sh) = frame(of: p, at: t)
            var ax = p.anchorX, ay = p.anchorY, cell = (x: p.cellX, y: p.cellY)
            var origin = p.sprite.origin, off = (x: 0, y: 0)
            // a wandering stack walking up to a hero: drawn where it has got to in its walk
            // sequences, sorted as an army is; one turned toward an army: its wait sequence that way.
            // A stack is an actor (t_army): its images are drawn at its model's offset from the
            // cell's top vertex, as a hero's are (0x429100 / 0x429fd0).
            if let g = game, let i = g.monster(for: p), let model = g.monsters[i].model {
                let mo = Renderer.actorImageOffset(actorModel(model))
                let modelOffset = (x: mo.x + Renderer.stackAnchorFix.x, y: mo.y + Renderer.stackAnchorFix.y)
                off = p.sprite.isAdvObject ? Renderer.stackObjectAnchor : modelOffset
                var seq: (state: String, facing: String, frame: Int)? = g.monsters[i].facing.map { ("wait", $0, 0) }
                if let c = g.charge, c.monster == i, let cp = g.chargePosition {
                    let (sx, sy) = screen(cp.x, cp.y)
                    ax = Int(sx); ay = Int(sy) - 16
                    if let dc = g.chargeDrawCell { cell = dc }
                    // its ring goes with it
                    if let r = highlightRing, !r.frames.isEmpty, let (rx, ry) = Renderer.ringOrigin(r, centre: (ax, ay + 16)) {
                        let rf = ringFrame(r, of: p, at: t)
                        ring = Quad(texture: texture(for: rf, of: "highlight_ring"), x: rx + rf.box.left, y: ry + rf.box.top, w: rf.bitmap.width, h: rf.bitmap.height)
                    }
                    seq = (c.animState, c.facing, c.animFrame)
                }
                if let q = seq, let r = resolver, let e = r.sequence(actor: model, state: q.state, facing: q.facing) ?? r.sequence(actor: model, state: "wait", facing: q.facing),
                   let sp = actorSprite(e), let first = sp.frames.first {
                    let (af, ash) = actorFrame(sp, state: q.state, frame: q.frame, at: t)
                    f = af ?? first; sh = ash ?? sp.shadow(for: f); origin = sp.origin; off = modelOffset
                }
            }
            let ox = ax + off.x + Int(origin.x), oy = ay + off.y + Int(origin.y)
            var qs: [Quad] = []
            if let base = p.sprite.baseFrame, f.name != base.name {   // animated towns: frames are deltas over base_frame
                qs.append(Quad(texture: texture(for: base, of: p.name), x: ox + base.box.left, y: oy + base.box.top, w: base.bitmap.width, h: base.bitmap.height))
            }
            qs.append(Quad(texture: texture(for: f, of: p.name), x: ox + f.box.left, y: oy + f.box.top, w: f.bitmap.width, h: f.bitmap.height))
            if let s = sh { shadows.append(Quad(texture: texture(for: s, of: p.name), x: ox + s.box.left, y: oy + s.box.top, w: s.bitmap.width, h: s.bitmap.height)) }
            let flag = objectFlag(p, at: t)
            if !p.sprite.isAdvObject {   // an actor sequence: a wandering stack, sorted as an army
                pieces += armyPieces(ring: ring, body: qs.last, flag: flag, cell: cell, seq: p.seq)
            } else if p.sprite.underlay {   // moss, tufts, cracks ...: under everything, in map order
                underlays.append((p.seq, (ring.map { [$0] } ?? []) + qs + (flag.map { [$0] } ?? [])))
            } else {
                if let r = ring { pieces.append(MapPiece(key: DrawOrder.key(depth: DrawOrder.armyDepth, cellX: cell.x, cellY: cell.y), seq: p.seq, sub: -1, quads: [r])) }
                pieces += columnPieces(sprite: p.sprite, quads: qs, flag: flag, anchorX: ax, anchorY: ay, cellX: cell.x, cellY: cell.y, seq: p.seq)
            }
        }
        // 0x77fd10: underlays, then every shadow, then the sorted pieces, then the see-through armies
        for u in underlays.sorted(by: { $0.seq < $1.seq }) { out += u.quads }
        out += shadows
        pieces.sort(by: Renderer.drawsBefore)
        for p in pieces { out += p.quads }
        out += Renderer.ghostQuads(pieces)
        out += shroudQuads()
        if let g = game, showBlocked {   // on top of everything so buildings do not hide their own cells
            let n = g.map.size
            for x in 0..<n { for y in 0..<n where g.map.cells[g.level][x * n + y] != nil && !g.passability.isFree(x, y) {
                let (sx, sy) = screen(Float(x), Float(y))
                if sx >= minX, sx <= maxX, sy >= minY, sy <= maxY { out.append(Quad(texture: redDot, x: Int(sx) - 3, y: Int(sy) - 3, w: 6, h: 6)) }
            } }
        }
        return out
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        viewSize = SIMD2(Float(size.width), Float(size.height))
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let rpd = view.currentRenderPassDescriptor else { return }
        let now = Date()
        let dt = now.timeIntervalSince(lastFrame)
        frameTimes.append(dt)
        lastFrame = now
        if let g = game {
            g.battleUnderway = inCombat   // the battle is modal in the exe: the map waits (guard checks too)
            g.update(dt: Float(min(dt, 0.1)))
            for line in g.log { print(line); toasts.append((line, now.addingTimeInterval(5))) }
            for name in g.sounds { sound?.play(name) }
            g.sounds.removeAll()
            updateMusic()
            if lastAutosaveDay != g.day, mapPath != nil { lastAutosaveDay = g.day; autosave() }   // each new day autosaves
            startEndSequenceIfDue()   // the scenario is over and every message read: the win / lose window
            updateEndGame(now: now)
            // Auto Play (nwcGoSolo): the computer plays the human's turn once nothing waits for him
            if g.autoPlayPending, g.computerTurn == nil, prompt == nil, !inCombat, townOpen == nil, g.levelUp == nil, g.pendingBattle == nil,
               g.pendingHeroBattle == nil, g.pendingSiege == nil, g.scripts.messages.isEmpty, cheatBox?.active != true { g.autoPlayTurn() }
            // the hero's ride: sound.hero horse.walk loops while a hero walks on the map
            followWalkingArmies()
            // at sea the ship's sound (sound.hero ship.walk) instead of the horse's
            // an army without a hero, or a wandering stack charging, walks to its creature's own
            // walk sound (the one it walks with in combat)
            let walker = g.heroes.first(where: { $0.isWalking }) ?? (g.computerTurn?.walk?.shown == true ? g.computerTurn?.walk?.hero : nil)
            var walkSound: String? = nil
            if let w = walker {
                if w.boat != nil { walkSound = "hero ship.walk" }
                else if w.heroless, sound?.has("\(w.actor).walk") == true { walkSound = "\(w.actor).walk" }
                else { walkSound = "hero horse.walk" }
            } else if let c = g.charge, c.monster < g.monsters.count, let m = g.monsters[c.monster].model, sound?.has("\(m).walk") == true {
                walkSound = "\(m).walk"
            }
            if !inCombat, townOpen == nil, let name = walkSound {
                if currentWalkSound != name { sound?.stopLoop("mapwalk"); currentWalkSound = name }
                sound?.startLoop(name, key: "mapwalk")
            } else { sound?.stopLoop("mapwalk"); currentWalkSound = nil }
            updateAmbient(now)
            g.log.removeAll()
            collectFloaters(now: now)
            toasts.removeAll { $0.until < now }
            if let h = g.heroes.first {
                onTitle?("Heroes IV — \(scene.map.name) — movement \(Int(h.movement.rounded()))/\(Int(h.maxMovement))")
            }
        }
        if frameTimes.count >= 300 {
            let avg = frameTimes.reduce(0, +) / Double(frameTimes.count)
            print(String(format: "%.1f fps (avg frame %.2f ms)", 1 / avg, avg * 1000))
            frameTimes.removeAll()
        }
        encode(rpd: rpd, present: drawable, time: now.timeIntervalSince(start))
    }

    /// The map window in drawable pixels: heroes4.exe's frame builder (0x4a8f10) makes it the
    /// rectangle inside the outer frame pieces -- right of "Left", below "Top", left of "Right",
    /// above "Bottom" ((8,9)-(714,756) at 1024x768); the *_Border pieces are drawn over it.
    var mapWindow: (min: SIMD2<Float>, max: SIMD2<Float>) {
        guard let ui, let l = frameLayer(ui, "Left"), let t = frameLayer(ui, "Top"),
              let r = frameLayer(ui, "Right"), let b = frameLayer(ui, "Bottom") else { return (.zero, viewSize) }
        return (SIMD2(wideMapLeft ?? Float(l.x + l.width), Float(t.y + t.height)) * uiScale, SIMD2(Float(r.x), Float(b.y)) * uiScale)
    }

    /// Keep the map window within heroes4.exe's scroll limits (MapScene.clampView).
    func clampPan() {
        guard ui != nil else { return }
        let w = mapWindow, origin = scene.exeOrigin
        let v = MapScene.clampView(pan + w.min / zoom - origin, size: (w.max - w.min) / zoom, mapSize: scene.map.size)
        pan = v + origin - w.min / zoom
    }

    func encode(rpd: MTLRenderPassDescriptor, present: MTLDrawable?, time: Double) {
        if !inCombat, townOpen == nil { clampPan() }
        if let g = game, let t = g.enteredTown { townOpen = t; g.enteredTown = nil }
        // an army reaching an army is drawn once in its attack pose before the battle (0x522560's
        // flip, re/adventure_walk_spec.md §6): the battle starts on the next frame
        let battleWaiting = game.map { $0.pendingBattle != nil || $0.pendingHeroBattle != nil || $0.pendingTownDefence != nil } ?? false
        let battleShown = battleWaiting && battlePoseShown
        battlePoseShown = battleWaiting && !battleShown
        if battleShown, let g = game, let cs = combat, let pb = g.pendingBattle, cs.battle == nil {
            let cell = g.map.cells[g.level][pb.hero.x * g.map.size + pb.hero.y]
            cs.pendingResume = g.resumeCombat; g.resumeCombat = nil   // a loaded combat save
            cs.quickNext = g.pendingBattleQuick ? g.quickSeed(pb.hero) : nil
            cs.start(game: g, hero: pb.hero, monsterAt: pb.monster, pb.placed, terrain: cell?.type ?? 1, variant: cell?.variant ?? 0,
                     ships: GameState.shipField(attacker: pb.hero.boat, defender: nil))
            g.pendingBattle = nil; g.pendingBattleQuick = false
        }
        if let g = game, let cs = combat, let ps = g.pendingSiege, cs.battle == nil {
            let tw = g.towns[ps.town]
            cs.pendingResume = g.resumeCombat; g.resumeCombat = nil   // a loaded combat save
            cs.quickNext = g.quickCombatOnly && cs.pendingResume == nil ? g.quickSeed(ps.hero) : nil   // the Quick Combat option (0x7c9100)
            cs.startSiege(game: g, hero: ps.hero, town: ps.town, terrain: tw.terrain)
            g.pendingSiege = nil
        }
        if battleShown, let g = game, let cs = combat, let d = g.pendingTownDefence, cs.battle == nil {
            // a computer army attacks one of the player's towns: he defends it (TownBattles.swift)
            cs.pendingResume = g.resumeCombat; g.resumeCombat = nil   // a loaded combat save
            cs.quickNext = g.quickCombatOnly && cs.pendingResume == nil ? g.quickSeed(d.attacker) : nil
            cs.startTownDefence(game: g, d, terrain: g.towns[d.town].terrain)
            g.pendingTownDefence = nil
        }
        if battleShown, let g = game, let cs = combat, let pb = g.pendingHeroBattle, cs.battle == nil {
            let cell = g.map.cells[g.level][pb.enemy.x * g.map.size + pb.enemy.y]
            // the attacker's ship is the lower deck (the computer's army attacks when aiAttacking)
            let ships = g.aiAttacking ? GameState.shipField(attacker: pb.enemy.boat, defender: pb.hero.boat) : GameState.shipField(attacker: pb.hero.boat, defender: pb.enemy.boat)
            cs.pendingResume = g.resumeCombat; g.resumeCombat = nil   // a loaded combat save
            cs.quickNext = g.quickCombatOnly && cs.pendingResume == nil ? g.quickSeed(pb.hero) : nil
            cs.start(game: g, hero: pb.hero, enemy: pb.enemy, terrain: cell?.type ?? 1, variant: cell?.variant ?? 0, ships: ships, defending: g.aiAttacking)
            g.aiAttacking = false
            g.pendingHeroBattle = nil
        }
        let now = combat?.clock ?? Date()
        combat?.update(now: now)
        let inTown = townOpen != nil && town != nil
        refreshShroud()
        // the win / lose window replaces the adventure screen (0x4c5d00 closes the frame)
        let quickResults = combat?.quickOnly ?? false   // a quick battle's results over the map
        let mapList = inTown || (inCombat && !quickResults) || endGame != nil ? [] : quads(at: time)
#if os(iOS)
        layoutWide()
#endif
        var uiList = endGame != nil ? endGameQuads(now: Date()) + finalScoreQuads()
            : (inCombat ? (quickResults ? uiQuads() + combatResultQuads().modal() : combatQuads(now: now)) : inTown ? townScreenQuads() : uiQuads()) + abilityPopupQuads() + cheatBoxQuads()
#if os(iOS)
        uiList = centreLargeModal(uiList)
#endif
        collectPressTargets(uiList)   // where this frame's buttons are, for the click sound
        let list = mapList + uiList
        var verts: [Vertex] = []
        verts.reserveCapacity(list.count * 6)
        for q in list {
            var x0 = Float(q.x), y0 = Float(q.y), x1 = Float(q.x + q.w), y1 = Float(q.y + q.h)
            var u0: Float = 0, v0: Float = 0, u1: Float = 1, v1: Float = 1
            if let c = q.clip, q.w > 0, q.h > 0 {   // cut the quad and its texture coordinates to the clip
                let cx0 = max(x0, Float(c.x)), cy0 = max(y0, Float(c.y)), cx1 = min(x1, Float(c.x + c.w)), cy1 = min(y1, Float(c.y + c.h))
                if cx1 <= cx0 || cy1 <= cy0 { x1 = x0; y1 = y0 } else {   // wholly outside: nothing
                    u0 = (cx0 - x0) / Float(q.w); u1 = (cx1 - x0) / Float(q.w); v0 = (cy0 - y0) / Float(q.h); v1 = (cy1 - y0) / Float(q.h)
                    x0 = cx0; y0 = cy0; x1 = cx1; y1 = cy1
                }
            }
            let adj = q.adjust ?? SIMD4(0, 0, 256, 256), ex = SIMD4<Float>(q.alpha, 0, 0, 0)
            verts += [Vertex(x: x0, y: y0, u: u0, v: v0, adj: adj, extra: ex), Vertex(x: x1, y: y0, u: u1, v: v0, adj: adj, extra: ex), Vertex(x: x0, y: y1, u: u0, v: v1, adj: adj, extra: ex),
                      Vertex(x: x1, y: y0, u: u1, v: v0, adj: adj, extra: ex), Vertex(x: x1, y: y1, u: u1, v: v1, adj: adj, extra: ex), Vertex(x: x0, y: y1, u: u0, v: v1, adj: adj, extra: ex)]
        }
        let bytes = verts.count * MemoryLayout<Vertex>.stride
        if vertexBuffer.length < bytes { vertexBuffer = device.makeBuffer(length: bytes * 2, options: .storageModeShared)! }
        verts.withUnsafeBytes { vertexBuffer.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }

        let cmd = queue.makeCommandBuffer()!
        let enc = cmd.makeRenderCommandEncoder(descriptor: rpd)!
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        // pass 1: the map, clipped to the map window
        // (the frame's origin sits frameOffset canvas pixels right of the drawable's)
        let off = SIMD2(frameOffset * uiScale, 0)
        var cam = Camera(vw: viewSize.x, vh: viewSize.y, px: pan.x - off.x / zoom, py: pan.y, zoom: zoom, pad: 0)
        enc.setVertexBytes(&cam, length: MemoryLayout<Camera>.stride, index: 1)
        let win = mapWindow
        let lo = simd_clamp((win.min + off).rounded(.down), .zero, viewSize), hi = simd_clamp((win.max + off).rounded(.down), lo, viewSize)
        enc.setScissorRect(MTLScissorRect(x: Int(lo.x), y: Int(lo.y), width: max(1, Int(hi.x - lo.x)), height: max(1, Int(hi.y - lo.y))))
        let minX = pan.x + (lo.x - off.x) / zoom, minY = pan.y + lo.y / zoom, maxX = pan.x + (hi.x - off.x) / zoom, maxY = pan.y + hi.y / zoom
        for (i, q) in mapList.enumerated() {
            if Float(q.x + q.w) < minX || Float(q.x) > maxX || Float(q.y + q.h) < minY || Float(q.y) > maxY { continue }
            enc.setFragmentTexture(q.texture, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: i * 6, vertexCount: 6)
        }
        // pass 2: the chrome on the 1024x768 canvas
        if !uiList.isEmpty {
            enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: Int(viewSize.x), height: Int(viewSize.y)))
            var uiCam = Camera(vw: viewSize.x, vh: viewSize.y, px: -frameOffset, py: 0, zoom: uiScale, pad: 0)
            enc.setVertexBytes(&uiCam, length: MemoryLayout<Camera>.stride, index: 1)
            for (i, q) in uiList.enumerated() {
                enc.setFragmentTexture(q.texture, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: (mapList.count + i) * 6, vertexCount: 6)
            }
        }
        enc.endEncoding()
        if let p = present { cmd.present(p) }
        cmd.commit()
        if present == nil { cmd.waitUntilCompleted() }
        terrainTextures.endFrame(); textures.endFrame(); uiTextures.endFrame()
    }
}
