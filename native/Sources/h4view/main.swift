#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Metal
import MetalKit
import H4Engine

// h4view <Data/heroes4.h4r> <map.h4c> [--level N] [--snapshot out.png]
// the game data: given on the command line (and remembered), else the remembered or usual place
#if os(iOS)
// iOS: the data lives in the app's Documents/Data (copied in with the Files app or the import
// screen, iOSApp.swift); a launch's own arguments (simctl launch ... campaign:10:0) follow it
let args: [String] = [CommandLine.arguments[0], IOSData.archivePath] + CommandLine.arguments.dropFirst()
#else
let args: [String] = {
    var a = CommandLine.arguments.filter { !$0.hasPrefix("-psn") }   // (Finder adds a process serial number)
    if a.count >= 2, a[1].hasSuffix(".h4r") { UserDefaults.standard.set(a[1], forKey: "heroes4.h4r"); return a }
    let known = [UserDefaults.standard.string(forKey: "heroes4.h4r"), ProcessInfo.processInfo.environment["H4DATA"],
                 NSHomeDirectory() + "/Games/HoMM4/prefix/drive_c/Games/HoMM4/Data/heroes4.h4r"].compactMap { $0 }
    if let p = known.first(where: { FileManager.default.fileExists(atPath: $0) }) { a.insert(p, at: min(1, a.count)) }
    return a
}()
#endif
// no map: the main menu (new game, campaigns, load); its choices open the game in the same window
let menuMode = args.count == 2 || (args.count >= 3 && args[2] == "--menu")
guard args.count >= 2 else {
    print("usage: h4view <Data/heroes4.h4r> [<map.h4c> | campaign:<id>:<index> | --menu] [--level N] [--snapshot out.png]")
    exit(2)
}
var level = 0
var snapshot: String?
var loadFile: String?     // --load <file.h4s>: start from a saved game
var center: (Int, Int)?   // --center x,y: map cell to put in the middle of the view
var zoom: Float = 1       // --zoom z: initial scale
var walk: (Int, Int)?     // --walk x,y (with --snapshot): send the hero there and render 1.5 s later
var showBlocked = false   // --blocked: mark impassable cells (debug)
var openTown = false      // --town (with --snapshot): render the town screen
var openBuildList = false // --build: the town screen with its build list open
var openRecruit = false   // --recruit: the town screen with the first dwelling's recruit dialog open
var openHeroScreen = false // --heroscreen: the hero screen open
var openChest = false      // --chest: the treasure chest dialog open
var battleAt: (Int, Int)?  // --battle x,y (with --snapshot): open the combat screen against the monster on that cell
var battleSteps = 0        // --steps n: let the battle play n automatic actions first
var battleResults = false  // --results: show the results dialog (after --steps ran the battle to its end)
var heroAt: (Int, Int)?   // --hero x,y: put the hero there instead of at the town gate (debug)
var plan: (Int, Int)?     // --plan x,y (with --snapshot): show the route there without walking
var inspectAt: (Int, Int)? // --inspect x,y (with --snapshot): the right-click box for that cell
var movementLeft: Float?  // --movement n: the hero starts with n points left (debug)
var carryFile: String?    // --carry <file>: the heroes carried over from the campaign's last scenario
var i = 3
while i < args.count {
    if args[i] == "--level", i + 1 < args.count { level = Int(args[i + 1]) ?? 0; i += 2 }
    else if args[i] == "--zoom", i + 1 < args.count { zoom = Float(args[i + 1]) ?? 1; i += 2 }
    else if args[i] == "--blocked" { showBlocked = true; i += 1 }
    else if args[i] == "--movement", i + 1 < args.count { movementLeft = Float(args[i + 1]); i += 2 }
    else if args[i] == "--town" { openTown = true; i += 1 }
    else if args[i] == "--build" { openTown = true; openBuildList = true; i += 1 }
    else if args[i] == "--recruit" { openTown = true; openRecruit = true; i += 1 }
    else if args[i] == "--heroscreen" { openHeroScreen = true; i += 1 }
    else if args[i] == "--carry", i + 1 < args.count { carryFile = args[i + 1]; i += 2 }
    else if args[i] == "--battle", i + 1 < args.count { let p = args[i + 1].split(separator: ",").compactMap { Int($0) }; if p.count == 2 { battleAt = (p[0], p[1]) }; i += 2 }
    else if args[i] == "--steps", i + 1 < args.count { battleSteps = Int(args[i + 1]) ?? 0; i += 2 }
    else if args[i] == "--results" { battleResults = true; i += 1 }
    else if args[i] == "--chest" { openChest = true; i += 1 }
    else if (args[i] == "--hero" || args[i] == "--plan" || args[i] == "--inspect"), i + 1 < args.count {
        let p = args[i + 1].split(separator: ",").compactMap { Int($0) }
        if p.count == 2 { if args[i] == "--hero" { heroAt = (p[0], p[1]) } else if args[i] == "--plan" { plan = (p[0], p[1]) } else { inspectAt = (p[0], p[1]) } }
        i += 2
    }
    else if args[i] == "--walk", i + 1 < args.count {
        let p = args[i + 1].split(separator: ",").compactMap { Int($0) }
        if p.count == 2 { walk = (p[0], p[1]) }
        i += 2
    }
    else if args[i] == "--snapshot", i + 1 < args.count { snapshot = args[i + 1]; i += 2 }
    else if args[i] == "--load", i + 1 < args.count { loadFile = args[i + 1]; i += 2 }
    else if args[i] == "--center", i + 1 < args.count {
        let p = args[i + 1].split(separator: ",").compactMap { Int($0) }
        if p.count == 2 { center = (p[0], p[1]) }
        i += 2
    } else { i += 1 }
}

var t0 = Date()
func lap(_ what: String) { print("\(what): \(Int(Date().timeIntervalSince(t0) * 1000)) ms"); t0 = Date() }
if let names = ProcessInfo.processInfo.environment["H4SOUNDCHECK"] {   // debugging aid: which sounds exist and decode
    for n in names.split(separator: ",") { print("\(n): \(gameSound.data(String(n)).map { "\($0.count) bytes" } ?? "missing")") }
    exit(0)
}
func writePNG(_ bm: Bitmap, to path: String) {
    // straight (non-premultiplied) RGBA: CGImage accepts it, CGContext would not
    guard let provider = CGDataProvider(data: Data(bm.pixels) as CFData),
          let img = CGImage(width: bm.width, height: bm.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bm.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else {
        print("  could not write \(path)"); return
    }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

if args.count >= 6, args[2] == "--text" {   // h4view <h4r> --text <font entry> <text> <out.png>: render text with a game font (debugging aid)
    let font = try H4Font(data: archive.payload(args[3]))
    writePNG(font.render(args[4], colour: (40, 24, 8)), to: args[5])
    print("size \(font.size) line \(font.lineHeight) ascent \(font.ascent) glyphs \(font.glyphs.count); '\(args[4])' measures \(font.measure(args[4])) -> \(args[5])")
    exit(0)
}
if args.count >= 5, args[2] == "--raw" {   // h4view <h4r> --raw <entry> <out>: write an entry's unpacked bytes (debugging aid)
    try archive.payload(args[3]).write(to: URL(fileURLWithPath: args[4]))
    exit(0)
}
if args.count >= 3, args[2] == "--dump" {   // h4view <h4r> --dump <entry>...: describe sprite entries, write each image as PNG (debugging aid)
    for name in args.dropFirst(3) {
        guard let e = archive.byName[name] else { print("\(name): not in archive"); continue }
        print("\(name): size \(e.size) unpacked \(e.unpackedSize) type \(e.type) alias '\(e.alias)'")
        if let s = try? Sprite(data: archive.payload(name)) {
            print("  \(s.images.count) images \(s.images.prefix(ProcessInfo.processInfo.environment["H4DUMP_ALL"] != nil ? 999 : 4).map { "\($0.name) \($0.box)" }) origin \(s.origin) footprint \(s.footprint)")
            if let dir = ProcessInfo.processInfo.environment["H4DUMP_DIR"] {
                for img in s.images { writePNG(img.bitmap, to: "\(dir)/\(name).\(img.name).png") }
            }
        } else { print("  sprite decode failed") }
    }
    exit(0)
}

/// One scenario in progress: its map, scenes and game state, and the screens built over them.
/// The window keeps one at a time (AppController); a new game, a load or the next campaign
/// scenario builds a new one and drops the old.
final class GameSession {
    let args: [String]
    let map: MapFile, scenes: [MapScene], scene: MapScene, game: GameState, resolver: RandomResolver
    let ui: AdventureUI?, townScreen: TownScreen?, combatScreen: CombatScreen?
    let loadFile: String?
    init(args: [String], map: MapFile, scenes: [MapScene], scene: MapScene, game: GameState, resolver: RandomResolver,
         ui: AdventureUI?, townScreen: TownScreen?, combatScreen: CombatScreen?, loadFile: String?) {
        self.args = args; self.map = map; self.scenes = scenes; self.scene = scene; self.game = game; self.resolver = resolver
        self.ui = ui; self.townScreen = townScreen; self.combatScreen = combatScreen; self.loadFile = loadFile
    }
}

/// Start a scenario: `args` is a command line ([h4r, map or "campaign:<id>:<index>", options...]).
func makeSession(_ args: [String]) throws -> GameSession {
    t0 = Date()
    func opt(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    func cell(_ s: String?) -> (Int, Int)? { s.map { $0.split(separator: ",").compactMap { Int($0) } }.flatMap { $0.count == 2 ? ($0[0], $0[1]) : nil } }
    let level = opt("--level").flatMap { Int($0) } ?? 0
    let loadFile = opt("--load"), carryFile = opt("--carry")
    let movementLeft = opt("--movement").flatMap { Float($0) }
    let heroAt = cell(opt("--hero"))
    // "campaign:<id>:<scenario>": a scenario of one of the archives' campaigns
    let campaignRef: (id: Int, index: Int)? = {
        let p = args[2].split(separator: ":")
        guard p.count == 3, p[0] == "campaign", let id = Int(p[1]), let k = Int(p[2]) else { return nil }
        return (id, k)
    }()
    let campaignFile = try campaignRef.map { try CampaignFile.load($0.id, from: archive) }
    var map = try campaignRef.map { try MapFile(data: campaignFile!.scenario($0.index), objectNames: objNames) }
        ?? MapFile(data: Data(contentsOf: URL(fileURLWithPath: args[2])), objectNames: objNames)
    lap("loaded '\(map.name)'")
    if ProcessInfo.processInfo.environment["H4DEBUG"] != nil {
        print("scenario: teams \(map.teams.sorted { $0.key < $1.key }) standard victory \(map.standardVictory) win '\(map.victoryText ?? "-")' loss '\(map.lossText ?? "-")' players \(map.playerSpecs.map { "\($0.colour):\($0.canBeHuman ? "h" : "ai"):\(String($0.alignments, radix: 2))" })")
    }
    // the rule tables first: random monsters are drawn from the creature table
    let textURL = URL(fileURLWithPath: args[1]).deletingLastPathComponent().appendingPathComponent("text.h4r")
    let ruleTables = (try? H4Archive(url: textURL)).flatMap { try? RuleTables(archive: $0) }
    // a carry-in campaign's first scenario without the imported heroes: the exe never starts it
    // (0x76c110 refuses with its message before the map loads, re/carryover_placeholder_spec.md);
    // with them, the finished campaigns' stored heroes are the carry (0x5aa580)
    var storedCarry: Carryover? = nil
    if let ref = campaignRef, ref.index == 0, carryFile == nil, let c = campaignFile, c.carryIn {
        let store = CarryoverStore.load(Renderer.carryStoreURL)
        let missing = c.missingCarryIn(stored: store.stored)
        if !missing.isEmpty {
            throw H4Error.missing(c.carryInRefusal(missing: missing, strings: ruleTables?.strings ?? [:]))
        }
        storedCarry = store.carryIn(for: c)
    }
    if let t = ruleTables {
        let expansion = max(0, min(2, map.version - 27))
        let sea: Set<String> = ["mermaid", "sea monster", "pirate"]
        RandomResolver.creaturePool = (1...4).map { lv in t.creatures.filter { $0.level == lv && $0.expansion <= expansion && !sea.contains($0.keyword) }.map { $0.keyword } }
        RandomResolver.potionPool = RuleTables.artifactIds.indices.filter { i in t.artifacts[RuleTables.artifactIds[i]].map { $0.level.lowercased() == "item" && $0.slot.lowercased() == "potion" && $0.allowedByDefault } ?? false }
    }
    RandomResolver.playerAlignments = Dictionary(map.playerSpecs.map { ($0.colour, $0.alignments) }, uniquingKeysWith: { a, _ in a })
    // the new-game screen's choices: "--human <colour>", "--align <colour>:<alignment 0-5>", "--difficulty <0-4>"
    for (k, a) in args.enumerated() where k + 1 < args.count {
        if a == "--human", let c = Int(args[k + 1]) { map.humanOverride = c }
        if a == "--align" { let p = args[k + 1].split(separator: ":").compactMap { Int($0) }; if p.count == 2, (0..<6).contains(p[1]) { RandomResolver.playerAlignments[p[0]] = 1 << p[1] } }
    }
    // every level of the map (the surface and, on most maps, the underground)
    // (top-level code has no autorelease pool that drains: one per level frees what building it autoreleased)
    let scenes = try (0..<max(1, map.levels)).map { l in try autoreleasepool { try MapScene(map: map, level: l, archive: archive, masks: masks) } }
    let scene = scenes[min(level, scenes.count - 1)]
    lap("scenes built: \(scenes.map { "\($0.chunks.count) terrain chunks, \($0.placed.count) objects" }.joined(separator: "; "))")

    // A scenario in progress: one hero of the first player's town (the map's owner 0, else the
    // leftmost town) standing at its gate.
    let resolver = RandomResolver(archive: archive)
    let game = GameState(map: map, level: scene.level, scenes: scenes)
    // the player's difficulty of the new-game screen (game +0x64c): treasuries, monsters, the computer's handicap
    if let k = args.firstIndex(of: "--difficulty"), k + 1 < args.count, let d = Int(args[k + 1]) { game.difficulty = min(4, max(0, d)) }
    game.fogEnabled = ProcessInfo.processInfo.environment["H4NOFOG"] == nil   // debugging: no shroud
    if let tables = ruleTables { game.tables = tables; lap("rules: \(tables.creatures.count) creatures, \(tables.heroes.count) heroes") }
    let alignments = ["haven": "life", "academy": "order", "asylum": "chaos", "necropolis": "death", "preserve": "nature", "stronghold": "might"]
    func faction(of name: String) -> String { alignments.first { name.lowercased().contains($0.key) }?.value ?? "life" }
    game.registerObjects(townFactions: Dictionary(scenes.flatMap { $0.placed }.filter { $0.category == "castle" }.map { ($0.name, faction(of: $0.name)) }, uniquingKeysWith: { a, _ in a }))
    game.setupGuilds()    // each town's mage guild spells
    game.setupObjects()   // chests, piles, generators: their contents are rolled as the game starts
    game.setupMonths()    // next month's creature is drawn as the game starts (0x4d1db2)
    let ownedByFirst = map.objects.first { ($0.type == "town" || $0.type == "random_town") && $0.owner == map.humanColour && $0.level == scene.level }
    let startTown = scene.placed.first(where: { p in ownedByFirst.map { p.category == "castle" && p.cellX == $0.x && p.cellY == $0.y } ?? false })
        ?? scene.placed.filter({ $0.category == "castle" }).min(by: { ($0.cellY - $0.cellX) < ($1.cellY - $1.cellX) })
    // (a random hero's class follows the start town's alignment)
    let align = startTown.map { faction(of: $0.name) } ?? "life"
    // the heroes the map places for the player on either level, with or without a town of
    // theirs (The Unexpected Prize starts Dogwoggle townless, underground)
    // (armies with heroes: "Beyond the Lake" starts a level 15 and a level 10 hero together);
    // a hero at the town gate when it has none
    let placed = map.objects.filter { $0.type == "hero_army" && $0.owner == map.humanColour && $0.level < scenes.count && !$0.heroes.isEmpty }
    var bands: [Hero] = []   // (listed after the heroes: the first hero starts selected)
    for o in map.objects where o.type == "hero_army" && o.owner == map.humanColour && o.heroes.isEmpty && o.level < scenes.count {
        // a heroless army of the player's (The Pirate's Daughter's pirate band)
        let stacks = (o.army ?? []).compactMap { $0 }.compactMap { s in s.creature < RuleTables.creatureIds.count ? Hero.Stack(creature: RuleTables.creatureIds[s.creature], count: s.count) : nil }
        guard !stacks.isEmpty else { continue }
        let h = game.mapHeroless(stacks, x: o.x, y: o.y, z: o.level, owner: map.humanColour, boat: o.boat.map { ["life", "order", "death", "chaos", "nature", "might"][$0] })
        if let m = movementLeft { h.movement = m }
        h.backpack = o.armyArtifacts
        h.patrol = Hero.Patrol(placed: o)
        bands.append(h)
        lap("heroless army \(stacks.map { "\($0.count)x\($0.creature)" }) at (\(o.x),\(o.y))")
    }
    for o in placed {
        var all = o.heroes.map { Hero.fromMap($0, alignment: align, x: o.x, y: o.y, tables: game.tables, random: &game.random) }
        let hero = all.removeFirst()
        hero.companions = all
        hero.home = (o.x, o.y); hero.z = o.level
        hero.patrol = Hero.Patrol(placed: o)
        hero.army = (o.army ?? []).compactMap { $0 }.compactMap { s in
            s.creature < RuleTables.creatureIds.count ? Hero.Stack(creature: RuleTables.creatureIds[s.creature], count: s.count) : nil }
        hero.maxMovement = game.armyMovement(hero); hero.movement = hero.maxMovement
        if let m = movementLeft { hero.movement = m }
        hero.owner = map.humanColour
        if let b = o.boat {   // the army starts aboard its ship (t_army record +0xbc)
            hero.boat = ["life", "order", "death", "chaos", "nature", "might"][b]
            hero.maxMovement = game.armyMovement(hero); hero.movement = movementLeft ?? hero.maxMovement
        }
        game.heroes.append(hero)
        lap("\(hero.name) level \(hero.level) \(hero.classKeyword) at (\(o.x),\(o.y)) skills \(hero.skills) with \(all.map { "\($0.name) level \($0.level) \($0.classKeyword) \($0.skills)" })")
    }
    game.heroes += bands
    // the view opens on the first hero's level (unless --level asks for one)
    if opt("--level") == nil, let h = game.heroes.first { game.level = h.z }
    if let town = startTown {
        // (a campaign scenario gives the player only the towns the map gives)
        if !(campaignRef != nil && ownedByFirst == nil), let i = game.towns.firstIndex(where: { $0.x == town.cellX && $0.y == town.cellY }) { game.towns[i].owned = true; game.towns[i].owner = map.humanColour }
        // the gate is in the middle of the lower-right wall of right-facing (" R") towns, lower-left otherwise
        let right = town.name.lowercased().hasSuffix(" r.h4d")
        if placed.isEmpty, campaignRef == nil, let cell = heroAt ?? game.freeCell(near: town.cellX + (right ? 3 : 6), town.cellY + (right ? 6 : 3)) {
            // a might hero of the town's alignment, picked from the heroes table (the male model exists for every class)
            let cls = RuleTables.classes[align]?.might ?? "knight"
            let candidates = game.tables?.heroes(ofClass: cls).filter { $0.sex == "male" } ?? []
            let def = candidates.isEmpty ? nil : candidates[(town.cellX + town.cellY) % candidates.count]
            let hero = Hero(actor: "hero.\(align)_might_male", x: cell.0, y: cell.1, movement: Hero.baseMovement)
            hero.name = def?.name ?? "Hero"; hero.keyword = def?.keyword ?? ""; hero.alignment = align
            if let c = RuleTables.heroClasses.firstIndex(where: { $0.keyword == cls }) {
                hero.heroClass = c
                for s in RuleTables.heroClasses[c].skills { hero.learn(s, level: 0) }
            }
            hero.home = (cell.0, cell.1); hero.z = scene.level
            game.giveStartingArmy(hero)
            if let m = movementLeft { hero.movement = m }
            hero.owner = map.humanColour
            game.heroes.append(hero)
            lap("\(hero.name) the \(cls) at \(cell) by \(game.towns.first { $0.owned }?.name ?? town.name)")
        }
    }
    if let f = ProcessInfo.processInfo.environment["H4HEROAT"] {   // debugging aid: parse a hero record at file:offset of a raw map dump
        let parts = f.split(separator: ":")
        if parts.count == 2, let d = try? Data(contentsOf: URL(fileURLWithPath: String(parts[0]))), let off = Int(parts[1]) {
            if let (h, end) = MapFile.parseHero(d, at: off) { print("hero lv\(h.level) end \(end) events \(h.events.count)") } else { print("hero parse failed") }
            if let ev = ProcessInfo.processInfo.environment["H4EVAT"].flatMap({ Int($0) }) {
                var sr = ScriptReader(d, at: ev)
                do { _ = try sr.builtinEvent(slot: 0); print("builtin ok at \(sr.position)")
                     let t = try sr.list({ try $0.timedEvent() }); print("timed \(t.count) at \(sr.position)")
                     let g = try sr.list({ try $0.triggerableEvent() }); print("trig \(g.count) at \(sr.position)")
                     let c = try sr.list({ try $0.continuousEvent() }); print("cont \(c.count) at \(sr.position)") }
                catch { print("event error \(error) at \(sr.position)") }
            }
        }
        exit(0)
    }
    // the other players' heroes: the map's armies of their colours; a player with a town and no
    // placed hero gets one of its town's alignment at the gate
    for o in map.objects where o.type == "hero_army" && o.owner != map.humanColour && o.heroes.isEmpty && o.level < scenes.count {
        let stacks = (o.army ?? []).compactMap { $0 }.compactMap { s in s.creature < RuleTables.creatureIds.count ? Hero.Stack(creature: RuleTables.creatureIds[s.creature], count: s.count) : nil }
        guard !stacks.isEmpty else { continue }
        let e = game.mapHeroless(stacks, x: o.x, y: o.y, z: o.level, owner: o.owner ?? 1, boat: o.boat.map { ["life", "order", "death", "chaos", "nature", "might"][$0] })
        e.backpack = o.armyArtifacts   // what its stacks carry (the creatures' backpacks)
        e.patrol = Hero.Patrol(placed: o)   // a guard keeps to its post (AI.aiTarget)
        game.place(enemy: e)
    }
    for o in map.objects where o.type == "hero_army" && o.owner != map.humanColour && !o.heroes.isEmpty && o.level < scenes.count {
        let owned = game.towns.filter { $0.owner == o.owner }
        let align = owned.min { abs($0.x - o.x) + abs($0.y - o.y) < abs($1.x - o.x) + abs($1.y - o.y) }?.alignment ?? "might"
        var all = o.heroes.map { Hero.fromMap($0, alignment: align, x: o.x, y: o.y, tables: game.tables, random: &game.random) }
        let e = all.removeFirst()
        e.companions = all; e.owner = o.owner ?? 1; e.z = o.level; e.home = (o.x, o.y)
        e.patrol = Hero.Patrol(placed: o)
        e.army = (o.army ?? []).compactMap { $0 }.compactMap { s in s.creature < RuleTables.creatureIds.count ? Hero.Stack(creature: RuleTables.creatureIds[s.creature], count: s.count) : nil }
        if let b = o.boat { e.boat = ["life", "order", "death", "chaos", "nature", "might"][b] }
        e.maxMovement = game.armyMovement(e); e.movement = e.maxMovement
        game.place(enemy: e)
        lap("enemy \(e.name) level \(e.level) \(e.classKeyword) of player \(e.owner) at (\(o.x),\(o.y)) with \(all.count) more")
    }
    for spec in map.playerSpecs where spec.colour != map.humanColour && !game.enemyHeroes.contains(where: { $0.owner == spec.colour }) {
        guard let t = game.towns.first(where: { $0.owner == spec.colour }), let p = scenes[t.z].placed.first(where: { $0.category == "castle" && $0.cellX == t.x && $0.cellY == t.y }) else { continue }
        let back = game.level; game.level = t.z
        if let cell = game.gateCells(p).first(where: { game.passability.isFree($0.0, $0.1) }) {
            var mh = MapHero(); mh.level = 1
            let e = Hero.fromMap(mh, alignment: t.alignment, x: cell.0, y: cell.1, tables: game.tables, random: &game.random)
            e.owner = spec.colour; e.z = t.z; e.home = cell
            game.giveStartingArmy(e)
            game.place(enemy: e)
            lap("enemy \(e.name) \(e.classKeyword) of player \(e.owner) at \(t.name)")
        }
        game.level = back
    }
    game.setupTreasuries()   // the starting treasuries by difficulty, human and computer rows (0x7e1030)
    // a campaign scenario: the heroes carried from the last one take their placeholders
    if let ref = campaignRef {
        game.campaign = ref
        let carry = carryFile.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }.flatMap { try? JSONDecoder().decode(Carryover.self, from: $0) } ?? storedCarry ?? Carryover()
        game.placeCarried(carry, positionChoice: campaignFile?.choosesPosition ?? false)
        game.carriedIn = carry   // the earlier scenarios' scores go on to the campaign's results
        lap("campaign \(ref.id) scenario \(ref.index + 1): \(game.heroes.map { "\($0.name)@\($0.x),\($0.y) lv\($0.level)" }) carried in")
        if let out = ProcessInfo.processInfo.environment["H4CARRYOUT"] {   // debugging: write what this scenario would hand on, and stop
            try? JSONEncoder().encode(game.carryOut()).write(to: URL(fileURLWithPath: out)); print("carry-out written"); exit(0)
        }
        if ProcessInfo.processInfo.environment["H4FINISHCAMPAIGN"] != nil, let c = campaignFile {   // debugging: store this map's heroes as the campaign's finished result, and stop
            var store = CarryoverStore.load(Renderer.carryStoreURL)
            store.record(c, carry: game.carryOut())
            try store.save(Renderer.carryStoreURL); print("campaign '\(c.name)' recorded in \(Renderer.carryStoreURL.path)"); exit(0)
        }
    }
    if ProcessInfo.processInfo.environment["H4DEBUG"] != nil {
        for o in game.map.objects where o.type == "hero_army" || o.type == "army" {
            print("hero army of player \(o.owner ?? -1) at (\(o.x),\(o.y)) patrol \(o.patrol.map { "\($0.type)/\($0.radius)" } ?? "-"): stacks \(o.army?.compactMap { $0 }.map { "\($0.count)x\($0.creature)" } ?? []) heroes \(o.heroes.map { "lv\($0.level) class \($0.heroClass) portrait \($0.portrait) '\($0.name)' skills \($0.skills.map { "\($0)" } ?? "random") equipped \($0.equipped) backpack \($0.backpack)" })")
        }
    }
    if ProcessInfo.processInfo.environment["H4AMBIENT"] != nil {   // debugging aid: the objects that have an ambient sound
        let snd = GameSound(dataDirectory: URL(fileURLWithPath: args[1]).deletingLastPathComponent())
        var found: [String: Int] = [:], missing: [String: Int] = [:]
        for p in scene.placed where !p.type.isEmpty {
            let full = "adv_object.\(p.type).\(p.subtype)", short = "adv_object.\(p.type)"
            if let n = [full, short].first(where: { snd.has($0) }) { found[n, default: 0] += 1 } else { missing[full, default: 0] += 1 }
        }
        print("ambient found \(found)\nnone for \(missing)")
        exit(0)
    }
    if ProcessInfo.processInfo.environment["H4VISITALL"] != nil, let h = game.heroes.first {   // debugging aid: every object's visit, once
        var seen: Set<String> = []
        for p in scene.placed where game.hasVisit(p) && !seen.contains("\(p.type).\(p.subtype)") {
            seen.insert("\(p.type).\(p.subtype)")
            let before = game.resources, lv = h.level
            game.scripts.messages = []; game.floaters = []
            _ = game.debugVisit(hero: h, p)
            let diff = game.resources.filter { $0.value != before[$0.key] }.map { "\($0.key) \($0.value - (before[$0.key] ?? 0))" }
            print("== \(p.type).\(p.subtype) at (\(p.cellX),\(p.cellY)): \(diff) floaters \(game.floaters.map { $0.text }) level \(lv)->\(h.level) q \(game.question?.text.prefix(60) ?? "-") chest \(game.chestOffer.map { "\($0.gold)/\($0.experience)" } ?? "-")")
            for m in game.scripts.messages { print("   \(m.prefix(150))") }
            if p.type == "creature_bank" { print("   bank: \(game.debugBank(p))") }
            if let c = game.choice { print("   choice: \(c.text.prefix(80)) -> \(c.options)") }
            game.question = nil; game.chestOffer = nil; game.choice = nil
        }
        print("resources now \(game.resources)")
        print("hero: atk+\(h.attackBonus) def+\(h.defenseBonus) spd+\(h.speedBonus) sp+\(h.spellPointBonus) exp \(h.experience) luck \(h.armyLuck) morale \(h.armyMorale) temple \(h.templeAlignment ?? "-") backpack \(h.backpack.map { game.artifactName($0) })")
        exit(0)
    }
    if let n = ProcessInfo.processInfo.environment["H4AIDAYS"].flatMap({ Int($0) }) {   // debugging aid: let the computer play n days
        for d in 0..<n {
            game.endTurn()
            let hs = game.enemyHeroes.map { "\($0.name)@\($0.x),\($0.y) army \($0.army.map { "\($0.count) \($0.creature)" })" }
            print("day \(d + 2): \(hs) towns \(game.towns.map { "\($0.name):\($0.owner.map(String.init) ?? "-")" }) ai gold \(game.aiResources.mapValues { $0["Gold"] ?? 0 }) battle \(game.pendingHeroBattle != nil)")
            game.pendingHeroBattle = nil
        }
        exit(0)
    }
    // the map's scripts: loaded, then day 1's events (the opening story, ...)
    game.loadScripts()
    // a saved game: its state over the freshly started scenario (day events already ran then)
    if let f = loadFile, let save = try? SaveGame.read(URL(fileURLWithPath: f)) {
        game.restore(save); lap("loaded \(f)")
        if let h = game.heroes.first { print("loaded: day \(game.day), hero at (\(h.x),\(h.y)), movement \(h.movement), gold \(game.resources["Gold"] ?? 0), monsters \(game.monsters.count), objects \(scene.placed.count)") }
    }
    else { game.runDayEvents() }
    if ProcessInfo.processInfo.environment["H4NOSTORY"] != nil { game.scripts.messages = [] }   // snapshot: the map without the opening story
    for m in game.scripts.messages { print("script text: \(m.prefix(100))") }

    // The adventure screen chrome (frame, panel, fonts); the map alone if the UI files are missing.
    var ui: AdventureUI? = nil
    var townScreen: TownScreen? = nil
    var combatScreen: CombatScreen? = nil
    do { ui = try AdventureUI(archive: archive, index: resolver)
        let dataDir = URL(fileURLWithPath: args[1]).deletingLastPathComponent()
        ui?.overlays = ["x2.h4r", "updates.h4r"].compactMap { try? H4Archive(url: dataDir.appendingPathComponent($0)) }; if let r = H4Archive.gameResources(dataDirectory: dataDir) { ui?.heroPortraits = HeroPortraits(resources: r) }; townScreen = try TownScreen(archive: archive); combatScreen = try CombatScreen(archive: archive); lap("ui loaded") } catch { print("no UI: \(error)") }
    if let cs = combatScreen, let updates = try? H4Archive(url: URL(fileURLWithPath: args[1]).deletingLastPathComponent().appendingPathComponent("updates.h4r")),
       let d = try? updates.payload("table.combat_grid_colors.h4d") { cs.gridColors = GridColors(data: d) }
    return GameSession(args: args, map: map, scenes: scenes, scene: scene, game: game, resolver: resolver,
                       ui: ui, townScreen: townScreen, combatScreen: combatScreen, loadFile: loadFile)
}


/// Camera setup shared by the window and the snapshot: 1 map pixel per canvas pixel times
/// the requested zoom, the requested cell in the middle of the map viewport.
func aim(_ renderer: Renderer, at c: (Int, Int)) {
    renderer.zoom = zoom * (renderer.ui == nil ? 1 : renderer.uiScale)
    renderer.centre(onCell: c)
}

if let out = snapshot {
    let session = try makeSession(args)
    let (map, scenes, scene, game, resolver) = (session.map, session.scenes, session.scene, session.game, session.resolver)
    let (ui, townScreen, combatScreen) = (session.ui, session.townScreen, session.combatScreen)
    // Render one 1024x768 frame centred on the map into a texture and save it as PNG.
    let renderer = try Renderer(device: device, scenes: scenes, pixelFormat: .rgba8Unorm)
    renderer.game = game
    renderer.resolver = resolver
    game.gaitProvider = { [unowned renderer] in renderer.gait($0) }
    renderer.showBlocked = showBlocked
    renderer.ui = ui
    renderer.town = townScreen
    renderer.combat = combatScreen
    renderer.movies = movies
    if let m = ProcessInfo.processInfo.environment["H4SAVEDIALOG"] { renderer.openSaveDialog(m == "load" ? .load : .save) }   // snapshot the save / load dialog
    if let b = ProcessInfo.processInfo.environment["H4BOOTY"], let h = game.heroes.first {   // snapshot the spoils dialog: "236,1,2" (H4BOOTYHELD=k: the k-th in hand)
        game.debugSpoils(b.split(separator: ",").compactMap { Int($0) }, for: h)
        if let k = ProcessInfo.processInfo.environment["H4BOOTYHELD"].flatMap({ Int($0) }), renderer.bootyState() != nil {
            renderer.bootyView?.pressed = k; renderer.bootyView?.at = (500, 600)
        }
    }
    if let t = ProcessInfo.processInfo.environment["H4CHEAT"] { renderer.openCheatBox(text: t) }   // snapshot: the Tab box with this text
    if let m = ProcessInfo.processInfo.environment["H4MENU"] { if m == "game" { renderer.openGameMenu() } else if m == "info" { Renderer.scenarioInfoOpen = true } else { renderer.openSystemMenu() } }   // snapshot the system menu (game: the game menu, info: scenario information)
    // --walk snapshots resolve fights at once (H4WALKBATTLE=1: the battle waits, the map shows the meeting)
    if walk != nil, ProcessInfo.processInfo.environment["H4WALKBATTLE"] == nil { game.quickCombatOnly = true }
    if let a = ProcessInfo.processInfo.environment["H4ARMY"], let h = game.heroes.first {   // debugging: the hero's army, "devil:5,imp:20"
        h.army = a.split(separator: ",").compactMap { p in let q = p.split(separator: ":"); return q.count == 2 ? Int(q[1]).map { Hero.Stack(creature: String(q[0]), count: $0) } : nil }
    }
    if let target = battleAt, let hero = game.heroes.first, let cs = combatScreen,
       let p = scene.placed.first(where: { $0.cellX == target.0 && $0.cellY == target.1 }), let mi = game.monster(for: p) {
        cs.start(game: game, hero: hero, monsterAt: mi, p, terrain: 1)
        if let b = cs.battle { for _ in 0..<battleSteps { b.autoAct() }
            if ProcessInfo.processInfo.environment["H4DEBUG"] != nil { print("battle: round \(b.round) finished \(String(describing: b.finished)) units \(b.units.map { "\($0.keyword):\($0.stats.count)@\($0.x),\($0.y)" })") }
            _ = b.takeEvents(); cs.pump(); if b.finished != nil { cs.result = (b.finished!, b.round); cs.showResults = battleResults }
            if let out = ProcessInfo.processInfo.environment["H4COMBATSAVETO"] {   // debugging: a combat save of this battle
                var s = game.snapshot(mapPath: args[2])
                s.combat = game.savedCombat(hero: hero, enemy: nil, monster: mi, placed: p, town: nil, battle: b)
                s.combat?.screen = cs.savedScreen
                try? s.write(to: URL(fileURLWithPath: out))
                print("combat saved \(s.combat != nil): \(Renderer.battleSummary(b))")
            }
            if let sp = ProcessInfo.processInfo.environment["H4CAST"].flatMap({ Int($0) }) {   // snapshot: a hero casts at the first enemy
                var guardN = 0
                while b.finished == nil, guardN < 40, !(b.current?.side == 0 && b.current?.caster != nil) { b.autoAct(); guardN += 1 }
                if let u = b.current { print("caster \(u.stats.name) spells \(u.caster?.spells.map { RuleTables.spells[$0].name } ?? []) castable \(b.castable(u).map { RuleTables.spells[$0].name }) sp \(u.caster?.spellPoints ?? 0)") }
                if let u = b.current, var c = u.caster { c.spells = Array(0..<RuleTables.spells.count); c.spellPoints = 200; c.skills["chaos"] = 5; c.skills["life"] = 5; c.skills["order"] = 5; c.skills["death"] = 5; c.skills["nature"] = 5; u.caster = c }
                _ = b.takeEvents()
                let t = b.units.first { $0.side == 1 && $0.alive }
                print("cast \(RuleTables.spells[sp].name): \(b.cast(sp, on: t?.id, tables: game.tables)) power \(b.current.map { b.power(sp, by: $0, creatures: game.tables) } ?? 0)")
                let ev = b.takeEvents()
                for e in ev { print("  \(e)") }
                if ProcessInfo.processInfo.environment["H4CASTTURNS"] != nil, let t = t {   // debugging: how the effect goes on
                    for k in 0..<12 where b.finished == nil {
                        b.autoAct()
                        let lines = b.takeEvents().filter { if case .effect = $0 { return true }; if case .spellHit = $0 { return true }; if case .newRound = $0 { return true }; return false }
                        for e in lines { print("  step \(k): \(e)") }
                    }
                    print("target \(t.stats.name) x\(t.stats.count) poison \(t.poison) durations \(t.durations)")
                }
                cs.take(ev)
                for _ in 0..<3 { cs.update(now: Date()) }
            }
            if ProcessInfo.processInfo.environment["H4BOOK"] != nil {   // snapshot: the spell book of the first hero, every spell known
                var guardN = 0
                while b.finished == nil, guardN < 40, !(b.current?.side == 0 && b.current?.caster != nil) { b.autoAct(); guardN += 1 }
                if let u = b.current, var c = u.caster { c.spells = Array(0..<RuleTables.spells.count).filter { RuleTables.spells[$0].has("Teach") }; c.spellPoints = 60; c.skills["chaos"] = 3; u.caster = c }
                _ = b.takeEvents(); cs.resetPlayback()
                renderer.openCombatBook()
                if let s = ProcessInfo.processInfo.environment["H4BOOK"], !s.isEmpty, s != "1" { renderer.spellBook?.tab = s.prefix(1).uppercased() + s.dropFirst() }
                if ProcessInfo.processInfo.environment["H4BOOKDETAIL"] != nil { renderer.spellBook?.detail = 0 }
            }
            if let fx = ProcessInfo.processInfo.environment["H4FX"] {   // snapshot: an effect on every stack, 0.4 s in
                cs.resetPlayback()
                for u in b.units where u.alive { cs.showEffect(fx, on: u.id, at: Date().addingTimeInterval(-0.4)) }
            }
            if let n = ProcessInfo.processInfo.environment["H4INFO"].flatMap({ Int($0) }), b.units.indices.contains(n) { cs.info = b.units[n].id }
            if ProcessInfo.processInfo.environment["H4RETREAT"] != nil { renderer.askRetreat() } }   // snapshot: the retreat question   // snapshot: open a unit's creature window
        print("battle: round \(cs.battle?.round ?? 0), units \(cs.battle?.units.map { "\($0.stats.name)x\($0.stats.count) morale \($0.stats.morale)@(\($0.x),\($0.y))" }.joined(separator: " ") ?? "")")
    }
    if let tn = ProcessInfo.processInfo.environment["H4SIEGE"].flatMap({ Int($0) }), let h = game.heroes.first, let cs = combatScreen, tn < game.towns.count {   // snapshot: a siege of a town
        if game.towns[tn].garrison.isEmpty { game.towns[tn].garrison = [Hero.Stack(creature: "halfling", count: 20), Hero.Stack(creature: "squire", count: 15), Hero.Stack(creature: "crossbowman", count: 12)] }
        if let lv = ProcessInfo.processInfo.environment["H4SIEGELEVEL"].flatMap({ Int($0) }) {
            game.towns[tn].buildings.subtract(["fort", "citadel", "castle"])
            game.towns[tn].buildings.formUnion(["fort", "citadel", "castle"].prefix(lv))
        }
        cs.startSiege(game: game, hero: h, town: tn, terrain: 1)
        if let b = cs.battle {
            print("siege of \(game.towns[tn].name) level \(game.towns[tn].castleLevel): walls \(b.field.walls.count) gate \(b.field.gateCells.count) hp \(b.field.gateHP) towers \(b.field.towers.count) moat \(b.field.moat.count); units \(b.units.map { "\($0.side):\($0.stats.name)@\($0.x),\($0.y)" })")
            if let hp = ProcessInfo.processInfo.environment["H4SIEGEGATE"].flatMap({ Int($0) }) { b.setGate(hp: hp) }   // snapshot: the gate with hp left
            if ProcessInfo.processInfo.environment["H4SIEGEAUTO"] != nil { b.autoResolve(); print("resolved: attacker won \(b.finished ?? false) in \(b.round) rounds, gate \(b.field.gateHP)") }
            _ = b.takeEvents(); cs.resetPlayback()
        }
    }
    if ProcessInfo.processInfo.environment["H4HEROFIGHT"] != nil, let h = game.heroes.first, let e = game.enemyHeroes.first, let cs = combatScreen {   // snapshot: a battle with the first enemy army
        cs.start(game: game, hero: h, enemy: e, terrain: 1)
        if let b = cs.battle {
            print("hero battle: \(b.units.map { "\($0.side):\($0.stats.name)x\($0.stats.count)" })")
            b.autoResolve(); print("resolved: attacker won \(b.finished ?? false) in \(b.round) rounds")
        }
    }
    if openHeroScreen, let h = game.heroes.first { renderer.openArmyScreen(h, item: ProcessInfo.processInfo.environment["H4SLOT"].flatMap { Int($0) } ?? 0) }
    if let b = ProcessInfo.processInfo.environment["H4BACKPACK"], let h = game.heroes.first {   // snapshot: these artifacts in the first hero's backpack
        h.backpack += b.split(separator: ",").compactMap { RuleTables.artifactIds.firstIndex(of: String($0)) }
    }
    for p in (ProcessInfo.processInfo.environment["H4ARMYCLICK"] ?? "").split(separator: ";") {   // snapshot: clicks "x,y;..." on the army screen (the pointer stays on the last)
        let v = p.split(separator: ",").compactMap { Float($0) }; guard v.count == 2 else { continue }
        renderer.pointerCanvas = (v[0], v[1])
        if renderer.spellBook != nil { renderer.spellBookClick(x: v[0], y: v[1]) } else if armySession != nil { renderer.armyScreenClick(x: v[0], y: v[1]) }
    }
    if let k = ProcessInfo.processInfo.environment["H4SPLIT"].flatMap({ Int($0) }), let h = game.heroes.first, k < h.army.count {   // snapshot: the split dialog
        renderer.openSplit(creature: h.army[k].creature, source: h.army[k].count, destination: 0, at: (560, 560)) { _ in }
    }
    // snapshot: the army screen with stack k moved into the new army's row (H4ARMYSPLIT=k[:n] moves n of
    // it; H4ARMYSPLITDONE closes the screen, the new army then stands next to the hero)
    if let spec = ProcessInfo.processInfo.environment["H4ARMYSPLIT"], let h = game.heroes.first {
        let p = spec.split(separator: ":").compactMap { Int($0) }
        renderer.openArmyScreen(h, item: h.members.count + (p.first ?? 0))
        if let s = armySession, let from = s.selected as (row: Int, k: Int)?, let to = s.x.rows[1].firstIndex(where: { $0 == nil }), !s.x.isSingle {
            let r = s.x.move(from: from, to: (1, to), split: p.count > 1 ? p[1] : nil)
            s.selected = (1, to)
            print("army split: \(r.map { "\($0)" } ?? "moved") into \(s.x.newCell.map { "\($0)" } ?? "-"), costs \(s.x.entry), rows \(s.x.rows.map { $0.map { $0?.stack.map { "\($0.creature)x\($0.count)" } ?? ($0?.hero?.name ?? "-") } })")
        } else { print("army split: one row (\(game.canSplit(h)))") }
        if ProcessInfo.processInfo.environment["H4ARMYSPLITDONE"] != nil {
            renderer.closeArmyScreen()
            print("armies: \(game.armyList.map { "\($0.heroless ? "(heroless) " + $0.actor : $0.name)@\($0.x),\($0.y) move \($0.movement)/\($0.maxMovement)" })")
            if let a = game.heroes.first { aim(renderer, at: (a.x, a.y)) }
        }
    }
    if let n = ProcessInfo.processInfo.environment["H4LEVELUP"].flatMap({ Int($0) }), let h = game.heroes.first {   // snapshot: the level-up dialog
        game.giveExperience(n, to: h); renderer.levelUpChoice = 0
    }
    if ProcessInfo.processInfo.environment["H4MARKET"] != nil { renderer.market = MarketState(k: 3, sell: 1, buy: 0, lots: 5) }   // snapshot: the marketplace
    if let n = ProcessInfo.processInfo.environment["H4ELUDE"].flatMap({ Int($0) }), let h = game.heroes.first {   // snapshot: the hero (and n - 1 companions) sneaked past the nearest stack
        game.debugElude(h, heroes: n)
    }
    if let t = ProcessInfo.processInfo.environment["H4VISIT"], let h = game.heroes.first {   // snapshot: the first object of a type visited
        let guarded = ProcessInfo.processInfo.environment["H4GUARDED"] != nil   // with H4VISIT: a dwelling that has guards
        if let p = scene.placed.first(where: { ($0.type == t || "\($0.type).\($0.subtype)" == t || "\($0.type).\($0.subtype)".hasPrefix(t + "_")) && (!guarded || game.dwelling(for: $0).map { game.dwellings[$0].guards > 0 } ?? (game.mine(for: $0) != nil)) }) {
            if let i = game.dwelling(for: p) { let d = game.dwellings[i]; print("dwelling \(d.creature): available \(d.available) guards \(d.guards) owner \(String(describing: d.owner))") }
            if !game.debugVisitDwelling(hero: h, p) && !game.debugVisitMine(hero: h, p) { _ = game.debugVisit(hero: h, p) }
            if ProcessInfo.processInfo.environment["H4AIM"] != nil { aim(renderer, at: (p.cellX, p.cellY)) }
            if let c = game.choice { print("choice: \(c.text.prefix(60)) \(c.options)") }
            if let hp = game.heroPick {
                print("hero pick \(hp.kind): \(hp.title) / \(hp.text.prefix(60)) heroes \(hp.heroes.map { $0.name }) enabled \(hp.enabled)")
                if ProcessInfo.processInfo.environment["H4PICKOK"] != nil { game.heroPick = nil; hp.ok(hp.heroes[0]) }   // with H4VISIT: take it (OK)
            }
            if let d = game.skillDialog {
                print("skill dialog \(d.kind): \(d.title) / \(d.text.prefix(60)) heroes \(d.heroes.map { $0.name }) enabled \(d.heroes.indices.map { game.skillDialogEnabled(d, $0) }) ticked \(d.ticked) cost \(game.skillDialogCost(d))")
                if case .university = d.kind { print("  status: \(game.universityStatus(d).text)") }
                if let k = ProcessInfo.processInfo.environment["H4CHOICE"].flatMap({ Int($0) }) { game.skillDialogChoose(d, k) }   // with H4VISIT: the school's / university's skill
                if ProcessInfo.processInfo.environment["H4PICKOK"] != nil { game.resources["Gold", default: 0] += 10000; game.skillDialogLearn(d) }   // with H4VISIT: Learn / Buy
            }
            if let q = game.question { print("question: \(q.text)"); renderer.collectFloaters(now: Date()) }   // (the question becomes the prompt)
            if let o = game.dwellingOpen, let d = game.dwellingOffer(o.dwelling, for: o.hero) {
                print("recruit \(d.creature.keyword): \(d.available) available, cost \(d.cost), most \(game.recruitMost(available: d.available, cost: d.cost))")
                renderer.openMapRecruit(o.dwelling, o.hero); game.dwellingOpen = nil
            }
            for m in game.scripts.messages { print("message: \(m.prefix(80))") }
            if let o = game.shopOpen { renderer.shop = ShopState(offer: o, panel: renderer.ui?.dialog("Blacksmith.\(o.panel)")); game.shopOpen = nil; print("shop \(o.panel): \(o.items.map { game.artifactName($0) }) \(o.potions.map { game.artifactName($0) })") }
            if let o = game.sanctuaryOpen { renderer.sanctuary = o; game.sanctuaryOpen = nil; print("sanctuary: \(o.text) enter \(o.canEnter)")
                if ProcessInfo.processInfo.environment["H4SANCFLOW"] != nil {
                    game.enterSanctuary(o); print("entered: heroes \(game.heroes.count) gold \(game.resources["Gold"] ?? 0) guests \(game.sanctuaryGuests.keys)")
                    game.endTurn(); print("next day: gold \(game.resources["Gold"] ?? 0) guests \(game.sanctuaryGuests.count)")
                    game.leaveSanctuary(o.key); print("left: heroes \(game.heroes.count) at \(h.x),\(h.y) sanctuary at \(p.cellX),\(p.cellY)")
                    exit(0)
                } }
        } else { print("no \(t) here; types: \(Set(scene.placed.map { $0.type }).sorted())"); exit(1) }
    }
    if ProcessInfo.processInfo.environment["H4HIRE"] != nil { renderer.hire = game.hireOffer(town: game.towns.firstIndex { $0.owned }) }   // snapshot: the tavern
    if ProcessInfo.processInfo.environment["H4BOAT"] != nil, let h = game.heroes.first, let c = game.debugBoard(h) {   // snapshot: a hero at sea
        print("boarded at \(c): sea movement \(game.armyMovement(h)), path to (c+3): \(game.passability.path(from: c, to: (c.0 + 3, c.1 + 3), afloat: true)?.count ?? -1)")
        aim(renderer, at: c)
    }
    if let n = ProcessInfo.processInfo.environment["H4PUZZLE"].flatMap({ Int($0) }), let h = game.heroes.first,
       let first = scene.placed.first(where: { $0.type == "obelisk" }) {   // snapshot: n obelisks of the first colour visited
        for p in scene.placed.filter({ $0.type == "obelisk" && $0.subtype == first.subtype }).prefix(n) { _ = game.debugVisit(hero: h, p) }
        game.scripts.messages = []
        renderer.puzzle = first.subtype
        print("puzzle \(first.subtype): \(game.obeliskVisits[first.subtype] ?? 0)/\(game.obelisksRequired(first.subtype)) site \(game.digSites[first.subtype] ?? [])")
    }
    if ProcessInfo.processInfo.environment["H4OPTIONS"] != nil { renderer.optionsOpen = renderer.settings }   // snapshot: the options
    if let o = ProcessInfo.processInfo.environment["H4COMBATOPTIONS"] { renderer.openCombatOptions(); if o == "quit" { renderer.combatQuitOpen = true } }   // snapshot: the combat options
    if ProcessInfo.processInfo.environment["H4THIEVES"] != nil {   // snapshot: the Thieves Guild
        renderer.thievesGuildOpen = true
        let tg = game.thievesGuild()
        print("thieves guild: players \(tg.towns.colours) towns \(tg.towns.values)/\(tg.towns.max) armies \(tg.armies.values)/\(tg.armies.max) income \(tg.income.values)/\(tg.income.max)")
        if ProcessInfo.processInfo.environment["H4DEBUG"] != nil { print("armies: human \(game.heroes.map { "\($0.members.map { $0.level }) \($0.army.map { "\($0.count) \($0.creature)" })" }) enemy \(game.enemyHeroes.map { "\($0.owner): \($0.army.count)" }) garrisons \(game.towns.map { "\(String(describing: game.townColour($0))): \($0.garrison.count)" })") }
    }
    if let m = ProcessInfo.processInfo.environment["H4OVERVIEW"] { renderer.overview = KingdomOverview(snapshot: m) }   // snapshot: the kingdom overview (towns, heroes, armies)
    if ProcessInfo.processInfo.environment["H4TELEPORT"] != nil, let h = game.heroes.first {   // snapshot: the teleporter dialog with four made-up exits
        let dests = [(0, h.x, h.y), (0, h.x + 10, h.y - 8), (0, h.x - 6, h.y + 12), (0, h.x + 20, h.y)].map { "\($0.0)|\($0.1)|\($0.2)" }
        game.teleportChoice = ("Gateway", "Where would you like to go?", dests, dests.map { d in let c = d.split(separator: "|"); return "(\(c[1]), \(c[2]))" }, { _ in })
        renderer.teleporterPicked = 1
    }
    if let spec = ProcessInfo.processInfo.environment["H4NEUTRAL"] {   // snapshot: a neutral army's window ("creature:n,creature:n")
        let stacks = spec.split(separator: ",").compactMap { p -> (CreatureDef, Int)? in let q = p.split(separator: ":"); guard q.count == 2, let c = game.tables?.creature(String(q[0])), let n = Int(q[1]) else { return nil }; return (c, n) }
        if let lead = stacks.first { renderer.creatureDialog = (lead.0, lead.1, stacks.dropFirst().map { ($0.0, $0.1) }) }
    }
    // snapshot: the other colours' towns garrisoned ("creature:n,creature:n") and the hero's Scouting (0 basic ... 4)
    if let spec = ProcessInfo.processInfo.environment["H4GARRISON"] {
        let stacks = spec.split(separator: ",").compactMap { p -> Hero.Stack? in let q = p.split(separator: ":"); guard q.count == 2, let n = Int(q[1]) else { return nil }; return Hero.Stack(creature: String(q[0]), count: n) }
        for i in game.towns.indices where !game.towns[i].owned { game.towns[i].garrison = stacks; game.towns[i].rowKeys = [] }
    }
    if let s = ProcessInfo.processInfo.environment["H4SCOUTING"].flatMap({ Int($0) }), let h = game.heroes.first {   // (with --hero: the map's own hero moved there)
        h.skills["scouting"] = s + 1
        if let c = heroAt { h.x = c.0; h.y = c.1 }
    }
    if let k = ProcessInfo.processInfo.environment["H4ARMYPOPUP"].flatMap({ Int($0) }) { renderer.armyPopup = game.heroes.first.map { ArmyPopup(army: $0, selected: k) } }   // snapshot: the right-click window
    // snapshot: a right press at "x,y" on a creature window's ability icon (prints the icons on show)
    if let q = ProcessInfo.processInfo.environment["H4ABILITYPRESS"]?.split(separator: ",").compactMap({ Float($0) }), q.count == 2 {
        print("ability icons: \(renderer.abilitySlots().map { "\($0.keyword)@\($0.rect.x),\($0.rect.y),\($0.rect.w)x\($0.rect.h)" })")
        print("ability press: \(renderer.abilityPress(x: q[0], y: q[1]))")
    }
    if openChest, let h = game.heroes.first { game.chestOffer = (h, 1500, 1000); renderer.adventureDialog = .chest; renderer.chestChoice = true }
    if let c = ProcessInfo.processInfo.environment["H4CHARM"], let h = game.heroes.first, let p = game.scene.placed.first(where: { game.monster(for: $0) != nil }) {   // snapshot: a Charm / Diplomacy offer ("charm", "diplomacy" or "both")
        let m = game.monster(for: p)!, s = [Hero.Stack(creature: game.monsters[m].creature, count: max(1, game.monsters[m].count / 4))]
        game.pendingJoin = GameState.JoinOffer(hero: h, monster: m, placed: p, charm: c == "diplomacy" ? [] : s, diplomacy: c == "charm" ? [] : s, charmLevel: 2, diplomacyLevel: 1, cost: 250)
    }
    if ProcessInfo.processInfo.environment["H4ENEMYRUNS"] != nil, let h = game.heroes.first, let p = game.scene.placed.first(where: { game.monster(for: $0) != nil }) { game.pendingFlee = (h, game.monster(for: p)!, p) }   // snapshot: a wandering stack's flee question
    if openTown {
        renderer.townOpen = game.towns.firstIndex { $0.owned }
        if let i = renderer.townOpen, let h = game.heroes.first { game.townVisitor = (i, h) }   // the hero by the gate walked in
        renderer.townHover = ProcessInfo.processInfo.environment["H4HOVER"]   // --town snapshot: pretend the pointer is over this building
        if openBuildList { renderer.townDialog = .buildList }
        // snapshot: a double click on a town row's place "row,k" (the army screen of the town's rows)
        if let p = ProcessInfo.processInfo.environment["H4TOWNARMY"]?.split(separator: ",").compactMap({ Int($0) }), p.count == 2, let i = renderer.townOpen {
            renderer.openTownArmyScreen(i, selected: (p[0], p[1]))
        }
        if ProcessInfo.processInfo.environment["H4GUILD"] != nil { renderer.townDialog = .mageGuild(page: 0) }
        if ProcessInfo.processInfo.environment["H4CASTLE"] != nil { renderer.townDialog = .castle }   // snapshot: the creature screen
        if let b = ProcessInfo.processInfo.environment["H4BALLOON"]?.split(separator: ",").compactMap({ Float($0) }), b.count == 2 { renderer.townBalloon = ((b[0], b[1]), .distantPast) }   // snapshot: the help balloon there
        if ProcessInfo.processInfo.environment["H4GARRISON"] != nil, let i = renderer.townOpen { let o = game.hireOffer(town: i)   // snapshot: a hero hired into the garrison
            let h = game.hire(o, with: nil); print("hired \(h?.name ?? "-"): garrison \(game.garrisonCount(i)), visiting \(game.visitingArmy(town: i)?.name ?? "none")")
            renderer.townMove(from: (0, 0), to: (0, 4), split: false)
            if ProcessInfo.processInfo.environment["H4DRAG"] != nil { renderer.townDrag = (1, 1); renderer.townDragAt = (620, 420) }
        }
        if let a = ProcessInfo.processInfo.environment["H4TOWNSHOP"], let h = game.heroes.first {   // snapshot: a town blacksmith (alignment)
            let o = ShopOffer(key: "town", title: "Blacksmith", panel: a, items: [], potions: [], hero: h)
            renderer.shop = ShopState(offer: o, panel: renderer.ui?.dialog("Blacksmith.\(a)"))
            print("town shop \(a): \(renderer.shop!.rows.map { game.artifactName($0.artifact) })")
        }
        if let s = ProcessInfo.processInfo.environment["H4TOWNDLG"] { renderer.townSnapshot(s) }
        if let s = ProcessInfo.processInfo.environment["H4CARAVAN"], let i = renderer.townOpen { renderer.caravanSnapshot(s, town: i) }   // snapshot: a caravan dialog   // snapshot: a town dialog (TownScreen.townSnapshot)
        if let c = ProcessInfo.processInfo.environment["H4RECRUIT"], let i = renderer.townOpen, game.tables?.creature(c) != nil {   // snapshot: the recruit dialog of any creature
            game.towns[i].available[c] = max(game.towns[i].available[c] ?? 0, 5)
            renderer.townDialog = .recruit(creature: c, count: renderer.recruitMost(c))
        }
        if openRecruit, let i = renderer.townOpen, let slot = townScreen?.hotspot("dwelling_1") { _ = i; renderer.townScreenClick(x: Float(slot.x + 5), y: Float(slot.y + 5)) }
    }
    lap("textures uploaded")
    var snapTime = 0.0
    if ProcessInfo.processInfo.environment["H4FAR"] != nil, let hero = game.heroes.first {   // debugging aid: cells 2-3 days away
        var found = 0
        for x in stride(from: 0, to: game.map.size, by: 3) { for y in stride(from: 0, to: game.map.size, by: 3) where found < 5 {
            if let d = game.daysToReach(hero, (x, y)), d >= 2, d <= 3 { print("far cell (\(x),\(y)) \(d) days"); found += 1 }
        } }
    }
    if let target = walk, let hero = game.heroes.first {
        if let c = heroAt { hero.x = c.0; hero.y = c.1 }   // (--hero also moves a map's own first hero)
        if let p = scene.placed.first(where: { $0.cellX == target.0 && $0.cellY == target.1 && game.isVisitable($0) }) {
            game.click(hero: hero, pickup: p)
            print("path to pickup \(p.name): \(hero.plan.map { "(\($0.x),\($0.y))" }.joined(separator: " "))")
            game.click(hero: hero, pickup: p)
        } else {
            game.click(hero: hero, x: target.0, y: target.1)
            print("path: \(hero.plan.map { "(\($0.x),\($0.y))" }.joined(separator: " "))")
            game.click(hero: hero, x: target.0, y: target.1)
        }
        var frames = 0
        let stopAt = ProcessInfo.processInfo.environment["H4WALKDIST"].flatMap { Float($0) }   // debugging: stop mid-walk after that many cells
        let stopTime = ProcessInfo.processInfo.environment["H4WALKTIME"].flatMap { Double($0) }   // debugging: stop that many seconds into the walk
        func going() -> Bool {
            if let s = stopTime { return Double(frames) / 60 < s }
            if let d = stopAt, let h = game.heroes.first { return h.isWalking && h.distance < d }
            return game.heroes.first?.isWalking == true || game.charge != nil || frames < 90
        }
        while frames < 600, going() { game.update(dt: 1.0 / 60); frames += 1 }   // walk until arrival (at least 1.5 s)
        snapTime = Double(frames) / 60
        for line in game.log { print(line) }
        game.log.removeAll()
        print("hero now at (\(hero.x),\(hero.y)) facing \(hero.facing), movement \(hero.movement), still walking: \(hero.isWalking), route left \(hero.plan.count) cells")
        if let out = ProcessInfo.processInfo.environment["H4SAVETO"] { try? game.snapshot(mapPath: args[2]).write(to: URL(fileURLWithPath: out)); print("saved \(out)") }   // debugging aid
        let near = scene.placed.filter { game.isPickup($0) && abs($0.cellX - hero.x) <= 6 && abs($0.cellY - hero.y) <= 6 }
        print("pickups nearby: \(near.map { "\($0.name.dropFirst(11).dropLast(4))@(\($0.cellX),\($0.cellY))" }.joined(separator: ", "))")
    }
    if let target = plan, let hero = game.heroes.first {   // a click on that cell's centre, as the mouse would do it
        let (sx, sy) = scene.screen(x: target.0, y: target.1)
        renderer.click(mapPoint: SIMD2(Float(sx), Float(sy)))
        print("plan: \(game.arrows(for: hero).map { "\($0.name)@(\($0.x),\($0.y))" }.joined(separator: " "))")
    }
    let w = ui == nil ? 1280 : AdventureUI.width, h = ui == nil ? 800 : AdventureUI.height
    renderer.viewSize = SIMD2(Float(w), Float(h))
    aim(renderer, at: center ?? game.heroes.first.map { ($0.x, $0.y) } ?? (map.size / 2, map.size / 2))
    if let secs = ProcessInfo.processInfo.environment["H4AITURN"].flatMap({ Double($0) }) {   // snapshot: the computer players' turns that many seconds after End Turn
        renderer.endTurn()
        var frames = 0
        while Double(frames) / 60 < secs, game.computerTurn != nil { game.update(dt: 1.0 / 60); renderer.followWalkingArmies(); frames += 1 }
        snapTime = Double(frames) / 60
        let t = game.computerTurn
        print("computer turn: \(t == nil ? "over" : "colour \(t?.colour.map(String.init) ?? "-") \(t?.moved ?? 0)/\(t?.armies ?? 0)"), walk \(t?.walk.map { "\($0.hero.name) at (\($0.hero.x),\($0.hero.y)) shown \($0.shown) \($0.hero.animState ?? "-")" } ?? "none"), battle \(game.pendingHeroBattle != nil)")
    }
    if let target = inspectAt {   // the status line, then a right click on that cell's centre
        let (sx, sy) = scene.screen(x: target.0, y: target.1)
        let m = SIMD2(Float(sx), Float(sy))
        let canvas = (m - renderer.pan) * renderer.zoom / renderer.uiScale
        if let text = renderer.statusText(mapPoint: m) { renderer.hover = (text, Int(canvas.x), Int(canvas.y)); print("status: \(text)") }
    }
    if let target = inspectAt {   // a right click on that cell's centre
        let (sx, sy) = scene.screen(x: target.0, y: target.1)
        let m = SIMD2(Float(sx), Float(sy))
        let canvas = (m - renderer.pan) * renderer.zoom / renderer.uiScale
        renderer.inspect(mapPoint: m, canvas: (canvas.x, canvas.y))
        let popupText: String? = renderer.popup.map { "\($0.title) | " + $0.lines.joined(separator: " / ") }
        let dialogText: String? = renderer.creatureDialog.map { "dialog: \($0.count) \($0.creature.plural)" }
        let armyText: String? = renderer.armyPopup.flatMap { renderer.armyPopupContent($0) }.map { c -> String in
            let slots: [String] = c.slots.map { m -> String in
                switch m { case .hero(let h)?: return h.name; case .stack(let d, let n)?: return "\(n) \(d.plural)"; case nil: return "-" }
            }
            return "army window \"\(c.title)\" level \(c.level): " + slots.joined(separator: ", ")
        }
        print("inspect (\(target.0),\(target.1)): \(popupText ?? dialogText ?? armyText ?? "nothing")")
    }
    func render(to out: String) {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        let target = device.makeTexture(descriptor: td)!
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        // H4PREFRAMES=n: n frames first (a loaded combat save's battle starts a frame or two in)
        for _ in 0..<(ProcessInfo.processInfo.environment["H4PREFRAMES"].flatMap { Int($0) } ?? 0) { renderer.encode(rpd: rpd, present: nil, time: snapTime) }
        renderer.encode(rpd: rpd, present: nil, time: snapTime)
        lap("frame rendered")
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        target.getBytes(&pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let img = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        print("wrote \(out)")
    }
    if let spec = ProcessInfo.processInfo.environment["H4ANIM"], let cs = combatScreen, let hero = game.heroes.first {
        // snapshot: a staged battle, the actions of H4ANIMACT played on a fixed clock, a frame at each time of H4ANIMT
        runAnimationTest(spec, game: game, cs: cs, hero: hero, out: out, renderer: renderer) { render(to: $0) }
        exit(0)
    }
    render(to: out)
    exit(0)
}

/// The game's animated mouse pointers (layers.cursor.<name>: frames "1".."4" and a hot_spot
/// layer whose rectangle marks the hot spot; single-frame files hold "Layer 1").
#if os(macOS)
final class GameCursors {
    struct Set { let frames: [NSCursor] }
    var sets: [String: Set] = [:]
    let archive: H4Archive

    init(archive: H4Archive) { self.archive = archive }

    static func image(_ bm: Bitmap) -> NSImage? {
        guard let provider = CGDataProvider(data: Data(bm.pixels) as CFData),
              let img = CGImage(width: bm.width, height: bm.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bm.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: img, size: NSSize(width: bm.width, height: bm.height))
    }

    func set(_ name: String) -> Set? {
        if let s = sets[name] { return s }
        let file = name == "normal" ? "layers.cursor.combat.normal.h4d" : "layers.cursor.\(name).h4d"
        if name == "combat.normal" { return set("normal") }
        guard let d = try? archive.payload(file), let f = try? LayerFile(data: d) else { return nil }
        let hot = f.layers.first { $0.name.lowercased() == "hot_spot" }.map { NSPoint(x: $0.x, y: $0.y) } ?? NSPoint(x: 0, y: 0)
        var frames: [NSCursor] = []
        for l in f.layers where l.name.lowercased() != "hot_spot" && l.width > 0 {
            if let img = GameCursors.image(l.bitmap) { frames.append(NSCursor(image: img, hotSpot: hot)) }
        }
        guard !frames.isEmpty else { return nil }
        let s = Set(frames: frames)
        sets[name] = s
        return s
    }
}
#else
/// No pointer on a touch screen: the cursor sets are empty.
final class GameCursors {
    struct Frame { func set() {} }
    struct Set { let frames: [Frame] }
    init(archive: H4Archive) {}
    func set(_ name: String) -> Set? { nil }
}
#endif

final class MapView: MTKView {
    var renderer: Renderer!
    var dragged: Float = 0
    /// A press that ended a Window of the Magi's playback: its release does nothing else.
    var swallowMouseUp = false
#if os(iOS)
    /// A quantity bar the finger holds (iOSSliderDrag.swift).
    var sliderGrab: SliderGrab?
#endif
    var cursors: GameCursors?
    var cursorName = "normal"
    var cursorFrame = 0
    var cursorTimer: Timer?
#if os(macOS)
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        startTicking()
    }
    // the mouse, handed to the shared handlers below (the iPhone's touches: iOSApp.swift)
    override func mouseMoved(with e: NSEvent) { pointerMoved(PointerEvent(e, in: self)) }
    override func mouseDown(with e: NSEvent) { pointerDown(PointerEvent(e, in: self, clicks: true)) }
    override func mouseDragged(with e: NSEvent) { pointerDragged(PointerEvent(e, in: self, deltas: true)) }
    override func mouseUp(with e: NSEvent) { pointerUp(PointerEvent(e, in: self, clicks: true)) }
    override func rightMouseDown(with e: NSEvent) { rightPointerDown(PointerEvent(e, in: self)) }
    override func rightMouseUp(with e: NSEvent) { rightPointerUp(PointerEvent(e, in: self)) }
#endif
    /// The pointer's animation and the status line's rest timer.
    func startTicking() {
        if cursorTimer == nil {
            cursorTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.tickCursor() }
        }
    }
    func tickCursor() {
        tickHover()
        guard renderer.cursorFrameIndex == nil, let s = cursors?.set(cursorName) else { return }   // a days / turns pointer does not animate
        cursorFrame = (cursorFrame + 1) % s.frames.count
        s.frames[cursorFrame].set()
    }
    /// Pick the pointer for what is under the mouse: the plain arrow over the panel, the
    /// town screen and open boxes; on the map, what a click there would do.
    func pointerMoved(_ e: PointerEvent) {
        guard let g = renderer.game, g.heroes.first != nil else { return }
        let p = e.location
        let scale = Float(window?.backingScaleFactor ?? 1)
        let mouse = SIMD2(Float(p.x) * scale, Float(bounds.height - p.y) * scale)
        let cx = mouse.x / renderer.uiScale
        renderer.pointerCanvas = (cx, mouse.y / renderer.uiScale)
        var name = "normal"
        renderer.cursorFrameIndex = nil
        if renderer.inCombat {
            name = renderer.combatCursor(x: cx, y: mouse.y / renderer.uiScale)
            if let cs = renderer.combat, let b = cs.battle { cs.hover(renderer.unitUnder(b, x: cx, y: mouse.y / renderer.uiScale)?.id, now: Date()) }
        }
        else if renderer.townOpen == nil, renderer.popup == nil, renderer.creatureDialog == nil, renderer.adventureDialog == nil, renderer.ui == nil || cx < Float(AdventureUI.mapViewportWidth) {
            name = renderer.cursorKind(mapPoint: renderer.pan + mouse / renderer.zoom)
        }
        renderer.townHover = renderer.townOpen != nil && renderer.townDialog == nil ? renderer.townBuildingAt(cx, mouse.y / renderer.uiScale)?.name : nil
        renderer.townBalloon = renderer.townOpen != nil ? ((cx, mouse.y / renderer.uiScale), Date()) : nil   // the help balloon waits for the pointer to rest
        if let i = renderer.cursorFrameIndex, let s = cursors?.set(name) {
            cursorName = name; cursorFrame = min(i, s.frames.count - 1); s.frames[cursorFrame].set()
        } else if name != cursorName { cursorName = name; cursorFrame = 0; cursors?.set(name)?.frames.first?.set() }
        // the status line appears once the pointer rests on the map for a moment
        renderer.hover = nil
        hoverPending = (name == "normal" && (renderer.ui == nil || cx >= Float(AdventureUI.mapViewportWidth))) || (renderer.inCombat && renderer.combat?.info == nil && !name.hasPrefix("combat.melee") && name != "combat.shoot") ? (renderer.abilityAt(x: cx, y: mouse.y / renderer.uiScale) != nil ? (mouse, Date()) : nil) : (mouse, Date())
    }
    var hoverPending: (mouse: SIMD2<Float>, since: Date)?
    func tickHover() {
        guard let p = hoverPending, Date().timeIntervalSince(p.since) > 0.4, renderer.hover == nil, renderer.townOpen == nil, renderer.abilityPopup == nil else { return }
        // a creature ability's icon: its name (t_skill_icon's help balloon; the town's: townBalloonText)
        if renderer.spellBook == nil, let a = renderer.abilityAt(x: p.mouse.x / renderer.uiScale, y: p.mouse.y / renderer.uiScale) {
            renderer.hover = (renderer.abilityName(a.keyword), Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
            return
        }
        if let tip = renderer.dialogTip(x: p.mouse.x / renderer.uiScale, y: p.mouse.y / renderer.uiScale) {   // the object dialogs' balloons
            renderer.hover = (tip, Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
            return
        }
        if renderer.spellBook != nil {
            if let tip = renderer.spellBookTip(x: p.mouse.x / renderer.uiScale, y: p.mouse.y / renderer.uiScale) {
                renderer.hover = (tip, Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
            }
            return
        }
        if renderer.inCombat {
            if renderer.combat?.info != nil {
                if let tip = renderer.combatInfoTip(x: p.mouse.x / renderer.uiScale, y: p.mouse.y / renderer.uiScale) {
                    renderer.hover = (tip, Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
                }
                return
            }
            if let text = renderer.combatStatusText(x: p.mouse.x / renderer.uiScale, y: p.mouse.y / renderer.uiScale) {
                renderer.hover = (text, Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
            }
            return
        }
        if renderer.game?.levelUp != nil {
            if let tip = renderer.levelUpTip(x: p.mouse.x / renderer.uiScale, y: p.mouse.y / renderer.uiScale) {
                renderer.hover = (tip, Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
            }
            return
        }
        if renderer.adventureDialog != nil || renderer.armyPopup != nil {   // skills and artifacts on the hero windows
            if let tip = renderer.heroWindowTip(x: p.mouse.x / renderer.uiScale, y: p.mouse.y / renderer.uiScale) {
                renderer.hover = (tip, Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
            }
            return
        }
        if let text = renderer.statusText(mapPoint: renderer.pan + p.mouse / renderer.zoom) {
            renderer.hover = (text, Int(p.mouse.x / renderer.uiScale), Int(p.mouse.y / renderer.uiScale))
        }
    }
#if os(macOS)
    override func mouseExited(with e: NSEvent) { NSCursor.arrow.set(); cursorName = ""; renderer.hover = nil; hoverPending = nil }
#endif
    func pointerDown(_ e: PointerEvent) {
        if renderer.skipMagiView() { swallowMouseUp = true; return }   // a Window of the Magi playing: any press ends it
        if renderer.endGameClick(e, in: self) { swallowMouseUp = true; return }   // the win / lose window and what follows it
        dragged = 0; renderer.hover = nil; hoverPending = nil
        renderer.abilityPopup = nil   // an ability's help goes with any left press (0x7e6180)
        let p = e.location
        let scale = Float(window?.backingScaleFactor ?? 1)
        renderer.pressSound(x: Float(p.x) * scale / renderer.uiScale, y: Float(bounds.height - p.y) * scale / renderer.uiScale)
        if renderer.cheatBoxClick(x: Float(p.x) * scale / renderer.uiScale, y: Float(bounds.height - p.y) * scale / renderer.uiScale) { return }
        if renderer.game?.booty != nil, !renderer.inCombat { renderer.bootyPress(x: Float(p.x) * scale / renderer.uiScale, y: Float(bounds.height - p.y) * scale / renderer.uiScale); return }   // the spoils dialog
        if armySession != nil { renderer.armyScreenPress(x: Float(p.x) * scale / renderer.uiScale, y: Float(bounds.height - p.y) * scale / renderer.uiScale); return }
        if renderer.caravanUI != nil { renderer.caravanPress(x: Float(p.x) * scale / renderer.uiScale, y: Float(bounds.height - p.y) * scale / renderer.uiScale); return }
        if renderer.townOpen != nil { renderer.townPress(x: Float(p.x) * scale / renderer.uiScale, y: Float(bounds.height - p.y) * scale / renderer.uiScale); return }
        renderer.panelPress(x: Float(p.x) * scale / renderer.uiScale, y: Float(bounds.height - p.y) * scale / renderer.uiScale, shift: e.modifierFlags.contains(.shift))   // a stack of the army panel
    }
    func pointerDragged(_ e: PointerEvent) {
        dragged += abs(Float(e.deltaX)) + abs(Float(e.deltaY))
        if splitDialog != nil {   // the split dialog's scrollbar follows the pointer
            let p = e.location, sc = Float(window?.backingScaleFactor ?? 1)
            renderer.splitClick(x: Float(p.x) * sc / renderer.uiScale, y: Float(bounds.height - p.y) * sc / renderer.uiScale, drag: true)
            return
        }
        if renderer.game?.booty != nil, !renderer.inCombat {   // an artifact carried out of the spoils dialog
            if dragged >= 4 {
                let p = e.location, sc = Float(window?.backingScaleFactor ?? 1)
                renderer.bootyDragged(x: Float(p.x) * sc / renderer.uiScale, y: Float(bounds.height - p.y) * sc / renderer.uiScale)
            }
            return
        }
        if armySession != nil {   // a stack lifted in the army screen
            if dragged >= 4 {
                let p = e.location, sc = Float(window?.backingScaleFactor ?? 1)
                renderer.armyScreenDragged(x: Float(p.x) * sc / renderer.uiScale, y: Float(bounds.height - p.y) * sc / renderer.uiScale, shift: e.modifierFlags.contains(.shift))
            }
            return
        }
        if renderer.caravanUI != nil {   // a ring lifted in a caravan dialog
            if dragged >= 4 {
                let p = e.location, sc = Float(window?.backingScaleFactor ?? 1)
                renderer.caravanDragged(x: Float(p.x) * sc / renderer.uiScale, y: Float(bounds.height - p.y) * sc / renderer.uiScale)
            }
            return
        }
        if renderer.townOpen != nil {
            if dragged >= 4 {
                let p = e.location, sc = Float(window?.backingScaleFactor ?? 1)
                renderer.townDragged(x: Float(p.x) * sc / renderer.uiScale, y: Float(bounds.height - p.y) * sc / renderer.uiScale, split: e.modifierFlags.contains(.shift))
            }
            return
        }
        if panelDrag != nil {   // a stack lifted from the army panel
            if dragged >= 4 {
                let p = e.location, sc = Float(window?.backingScaleFactor ?? 1)
                _ = renderer.panelDragged(x: Float(p.x) * sc / renderer.uiScale, y: Float(bounds.height - p.y) * sc / renderer.uiScale, shift: e.modifierFlags.contains(.shift))
            }
            return
        }
        renderer.pan -= SIMD2(Float(e.deltaX), Float(e.deltaY)) / renderer.zoom
    }
    func pointerUp(_ e: PointerEvent) {
        if swallowMouseUp { swallowMouseUp = false; return }
        let p0 = e.location, sc = Float(window?.backingScaleFactor ?? 1)
        renderer.clickCount = e.clickCount
        if renderer.game?.booty != nil, !renderer.inCombat { renderer.bootyRelease(x: Float(p0.x) * sc / renderer.uiScale, y: Float(bounds.height - p0.y) * sc / renderer.uiScale); return }
        if armySession != nil, splitDialog == nil, renderer.armyScreenRelease(x: Float(p0.x) * sc / renderer.uiScale, y: Float(bounds.height - p0.y) * sc / renderer.uiScale, shift: e.modifierFlags.contains(.shift)) { return }
        if renderer.caravanUI != nil, renderer.caravanDrag != nil {   // a drop in a caravan dialog's rows
            let x = Float(p0.x) * sc / renderer.uiScale, y = Float(bounds.height - p0.y) * sc / renderer.uiScale
            if dragged >= 4 { renderer.caravanDrop(x: x, y: y, shift: e.modifierFlags.contains(.shift)); return }
            renderer.caravanDrag = nil
        }
        if renderer.townOpen != nil, renderer.townDrag != nil {   // a drop in the town's army rows
            let x = Float(p0.x) * sc / renderer.uiScale, y = Float(bounds.height - p0.y) * sc / renderer.uiScale
            if dragged >= 4 { renderer.townDrop(x: x, y: y, split: e.modifierFlags.contains(.shift) || renderer.townDragSplit); return }
            renderer.townDrag = nil
        }
        if panelDrag != nil, renderer.panelRelease(x: Float(p0.x) * sc / renderer.uiScale, y: Float(bounds.height - p0.y) * sc / renderer.uiScale, shift: e.modifierFlags.contains(.shift)) { return }
        guard dragged < 4, let g = renderer.game else { return }
        // (with every hero in a garrison there is no army to act for: a stand-in)
        let hero = g.heroes.first ?? Hero(actor: "", x: -1, y: -1, movement: 0)
        // window point -> map pixel -> cell (rounding x and y separately picks the diamond under the cursor)
        let p = e.location
        let scale = Float(window?.backingScaleFactor ?? 1)
        let mouse = SIMD2(Float(p.x) * scale, Float(bounds.height - p.y) * scale)
        if splitDialog != nil { renderer.splitClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.puzzle != nil { renderer.puzzleClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.thievesGuildOpen { renderer.thievesGuildClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.shop != nil { renderer.shopClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.sanctuary != nil { renderer.sanctuaryClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.hire != nil { renderer.hireClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.mapRecruit != nil { renderer.mapRecruitClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.optionsOpen != nil { renderer.optionsClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.spellBook != nil { renderer.spellBookClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.inCombat, renderer.prompt == nil {   // the combat options, its Quit question, the save / load dialog
            if renderer.saveDialogClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale, double: e.clickCount >= 2) { return }
            if renderer.combatOptionsClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale) { return }
        }
        if renderer.inCombat {
            renderer.combatClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale)
            return
        }
        if renderer.computerTurnBusy { return }   // the computer players' turns: the map and the panel wait
        if renderer.menuClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale) { return }
        if renderer.saveDialogClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale, double: e.clickCount >= 2) { return }
        if renderer.messageBoxClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale) { return }   // a script message: only OK
        if renderer.caravanUI != nil, renderer.townOpen == nil { renderer.caravanClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.choiceClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale, double: e.clickCount >= 2) { return }
        if renderer.charmDialogClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale) { return }
        if renderer.enemyRunsClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale) { return }
        if renderer.heroPickClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale) { return }
        if renderer.skillDialogClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale) { return }
        if renderer.teleporterClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale, double: e.clickCount >= 2) { return }
        if renderer.levelUpClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale, double: e.clickCount >= 2) { return }
        if renderer.market != nil { renderer.marketClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.overview != nil { renderer.overviewClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.armyPopup != nil { renderer.armyPopupClick(x: mouse.x / renderer.uiScale, y: mouse.y / renderer.uiScale); return }
        if renderer.popup != nil {   // an open right-click box: a left click outside it closes it, and does nothing else
            let cx = mouse.x / renderer.uiScale, cy = mouse.y / renderer.uiScale
            if !renderer.onPopup(cx, cy) { renderer.popup = nil }
            return
        }
        if renderer.adventureDialog != nil {
            let cx = mouse.x / renderer.uiScale, cy = mouse.y / renderer.uiScale
            _ = renderer.adventureDialogClick(x: cx, y: cy)
            return
        }
        if renderer.creatureDialog != nil {   // the creature dialog: Close, or a click outside it
            let cx = mouse.x / renderer.uiScale, cy = mouse.y / renderer.uiScale
            let hit = renderer.onDialog(cx, cy)
            if hit.close || !hit.inside { renderer.creatureDialog = nil }
            return
        }
        if let ui = renderer.ui {   // the panel: only its buttons react
            let cx = mouse.x / renderer.uiScale, cy = mouse.y / renderer.uiScale
            if renderer.townOpen != nil, armySession != nil { renderer.armyScreenClick(x: cx, y: cy); return }   // the town's army screen
            if renderer.townOpen != nil { renderer.townScreenClick(x: cx, y: cy); return }
            if cx >= Float(AdventureUI.mapViewportWidth) {
                if ui.hit("end_turn", x: cx, y: cy) { renderer.endTurn() }
                else if ui.hit("System_menu_button", x: cx, y: cy) { renderer.openSystemMenu() }
                else if ui.hit("Game_menu_button", x: cx, y: cy) { renderer.openGameMenu() }
                else if ui.hit("move_army_button", x: cx, y: cy) { g.continueMoving(hero) }   // the horse: go on along the kept route
                else if ui.hit("overview_button", x: cx, y: cy) { renderer.overview = KingdomOverview() }
                else if ui.hit("Marketplace_button", x: cx, y: cy) { renderer.market = MarketState(k: 3) }
                else if ui.hit("spell_button", x: cx, y: cy) {   // the hero's book, adventure spells first
                    let all = hero.spells.union(hero.artifactSpells.withSkill).union(hero.artifactSpells.free)
                    renderer.spellBook = SpellBookState(spells: Array(all), castable: Set(g.adventureSpells(hero)), points: g.spellPoints(hero), combat: false,
                                                        costs: Dictionary(all.map { ($0, hero.spellCost($0)) }, uniquingKeysWith: { a, _ in a }), items: hero.artifactSpells.withSkill.union(hero.artifactSpells.free))
                }
                else if (ui.hit("underground_button", x: cx, y: cy) || ui.hit("surface_button", x: cx, y: cy)), g.map.levels > 1 {
                    g.level = 1 - g.level   // look at the other level (the hero stays where he is)
                }
                else if ui.hit("mini_map", x: cx, y: cy), let mm = ui.hotspot("mini_map") {   // the minimap: bring the view there
                    let n = Float(g.map.size)
                    let col = (cx - Float(mm.x)) / Float(mm.width) * n - n / 2, row = (cy - Float(mm.y)) / Float(mm.height) * n + n / 2
                    renderer.centre(onCell: (Int(((row - col) / 2).rounded()), Int(((row + col) / 2).rounded())))
                }
                else if let list = ui.hotspot("Town_list"), cx >= Float(list.x), cx < Float(list.x + 136), cy >= Float(list.y), cy < Float(list.y + list.height) {
                    // a town card: one click brings the map to the town, a double click opens it
                    let owned = g.towns.indices.filter { g.towns[$0].owned }
                    let row = Int((cy - Float(list.y)) / 72)
                    if row >= 0, row < min(3, owned.count) {
                        let i = owned[row]
                        if e.clickCount >= 2 { renderer.townOpen = i } else { renderer.centre(onTown: i) }
                    }
                }
                else if e.clickCount >= 2, let k = renderer.panelRing(at: cx, cy), let a = g.heroes.first, (g.armySlots(a)[safe: k] ?? nil) != nil {
                    // a stack of the selected army: the army screen on it (0x4af170)
                    renderer.openArmyScreen(a, slot: k)
                }
                else if ui.hit("Hero_List", x: cx, y: cy) {   // a portrait: one click selects the army and centres the map on it, a double click opens the army screen
                    let armies = g.armyList
                    for (i, (hx, hy)) in AdventureUI.heroSlots.enumerated() where i < armies.count && abs(cx - Float(hx)) < 30 && abs(cy - Float(hy)) < 30 {
                        let a = armies[i]
                        if e.clickCount >= 2 { renderer.openArmyScreen(a) }
                        else { g.select(a); renderer.centre(onCell: (Int(a.position.x.rounded()), Int(a.position.y.rounded()))) }
                    }
                }
                return
            }
        }
        renderer.click(mapPoint: renderer.pan + mouse / renderer.zoom)
    }
    /// Right click: opens a box describing what is under the cursor; it stays until a left
    /// click lands outside it (as in the game).
    func rightPointerUp(_ e: PointerEvent) { renderer.messageItemHelp = nil; renderer.abilityPopup = nil; heldHelp = nil }
    func rightPointerDown(_ e: PointerEvent) {
        if renderer.skipMagiView() { return }
        if renderer.endGame != nil { _ = renderer.endGameClick(e, in: self); return }
        if renderer.computerTurnBusy { return }
        let p = e.location
        let scale = Float(window?.backingScaleFactor ?? 1)
        let mouse = SIMD2(Float(p.x) * scale, Float(bounds.height - p.y) * scale)
        let cx = mouse.x / renderer.uiScale, cy = mouse.y / renderer.uiScale
        // an artifact's text while the button is held: the army screen's doll and backpack, a blacksmith's goods
        if renderer.game?.booty != nil, !renderer.inCombat, renderer.bootyRightDown(x: cx, y: cy) { return }
        if armySession != nil, renderer.armyScreenRightDown(x: cx, y: cy) { return }
        if renderer.shop != nil, renderer.shopRightDown(x: cx, y: cy) { return }
        // a creature ability's icon in a creature window (any screen): its help while the button is held
        if renderer.spellBook == nil, renderer.abilityPress(x: cx, y: cy) { renderer.hover = nil; return }
        if renderer.townOpen != nil {   // the town screen: a building's description
            if armySession == nil { renderer.townScreenRightClick(x: cx, y: cy) }
            return
        }
        if renderer.spellBook != nil { renderer.spellBook = nil; return }
        // a found artifact in a message: its help while the button is held
        if let r = renderer.itemRect(), cx >= Float(r.x), cx < Float(r.x + r.w), cy >= Float(r.y), cy < Float(r.y + r.h),
           let a = renderer.messageBox()?.artifact, a & 0xffff < RuleTables.artifactIds.count {
            renderer.messageItemHelp = renderer.game?.tables?.artifacts[RuleTables.artifactIds[a & 0xffff]]?.help ?? ""
            return
        }
        if renderer.casting != nil { renderer.casting = nil; return }   // a right click puts the spell away
        if renderer.inCombat { renderer.combatInspect(x: cx, y: cy); return }
        if renderer.onPopup(cx, cy) || renderer.onDialog(cx, cy).inside { return }
        if renderer.armyPopup != nil { renderer.armyPopup = nil; return }
        if renderer.ui != nil, cx >= Float(AdventureUI.mapViewportWidth) {
            renderer.popup = nil; renderer.creatureDialog = nil
            // a hero in the list: the army's right-click window
            if let g = renderer.game, renderer.adventureDialog == nil {
                let armies = g.armyList
                for (i, (hx, hy)) in AdventureUI.heroSlots.enumerated() where i < armies.count && abs(cx - Float(hx)) < 30 && abs(cy - Float(hy)) < 30 {
                    renderer.armyPopup = ArmyPopup(army: armies[i])
                }
            }
            return
        }
        renderer.inspect(mapPoint: renderer.pan + mouse / renderer.zoom, canvas: (cx, cy))
    }
#if os(macOS)
    override func scrollWheel(with e: NSEvent) {
        if armySession != nil { renderer.armyScreenScroll(e.scrollingDeltaY); return }   // the backpack scrolls
        if renderer.townOpen != nil {   // the build list pages with the wheel
            if case .buildList? = renderer.townDialog, abs(e.scrollingDeltaY) > 2 { renderer.buildPage = max(0, renderer.buildPage + (e.scrollingDeltaY < 0 ? 1 : -1)) }
            return
        }
        if renderer.adventureDialog != nil { return }
        if renderer.prompt != nil || !(renderer.game?.scripts.messages.isEmpty ?? true) {   // a long message scrolls
            if abs(e.scrollingDeltaY) > 1 { renderer.messageScroll += e.scrollingDeltaY < 0 ? 2 : -2 }
            return
        }
        renderer.pan -= SIMD2(Float(e.scrollingDeltaX), Float(e.scrollingDeltaY)) / renderer.zoom
    }
#endif
#if os(macOS)
    override func magnify(with e: NSEvent) {
        let z = max(0.25, min(4, renderer.zoom * Float(1 + e.magnification)))
        let p = convert(e.locationInWindow, from: nil)
        let scale = Float(window?.backingScaleFactor ?? 1)
        let mouse = SIMD2(Float(p.x) * scale, Float(bounds.height - p.y) * scale)
        renderer.pan += mouse / renderer.zoom - mouse / z
        renderer.zoom = z
    }
#endif
#if os(macOS)
    override func keyDown(with e: NSEvent) {
        if renderer.skipMagiView() { return }
        if renderer.endGameKey(e) { return }
        if renderer.computerTurnBusy { return }
        if renderer.cheatBoxKey(e) { return }   // Tab opens the cheat box; while it is active it takes the keys
        if renderer.saveDialogKey(e) { return }
        if renderer.armyScreenKey(e.keyCode, chars: e.charactersIgnoringModifiers ?? "") { return }   // the army screen: S split, Enter / Esc done
        if renderer.dialogKey(e.keyCode) { return }   // the spell book's and the object dialogs' hot keys
        if renderer.townKey(e.charactersIgnoringModifiers ?? "") { return }   // the town screen's hot keys (M marketplace)
        let step: Float = 64 / renderer.zoom
        // the original's hot keys on the map: S save, L load
        if !renderer.inCombat, renderer.townOpen == nil, renderer.prompt == nil {
            if e.keyCode == 1 { renderer.openSaveDialog(.save); return }
            if e.keyCode == 31 { renderer.optionsOpen = renderer.settings; return }   // O: the options
            if e.keyCode == 2, let g = renderer.game, let h = g.heroes.first { g.dig(h); return }   // D: dig for the obelisks' treasure
            if e.keyCode == 35, let g = renderer.game {   // P: the puzzle map
                renderer.puzzle = Renderer.obeliskColours.first { (g.obeliskVisits[$0] ?? 0) > 0 }
                if renderer.puzzle == nil { renderer.prompt = (renderer.text("no_obelisks_visited.dialog", "You have not visited any obelisks."), false, nil) }
                return
            }
            if e.keyCode == 37 { renderer.openSaveDialog(.load); return }
            if e.keyCode == 5 { renderer.thievesGuildOpen = true; return }   // G: the Thieves Guild (thieves_guild.hot_keys, 0x4bedc5)
            if e.keyCode == 0, renderer.caravanUI == nil { renderer.openCaravanView(nil); return }   // A: View Caravans (view_caravan.hot_keys)
        }
        switch e.keyCode {
        case 123, 124:   // arrows pan the map, or page the build list
            if case .buildList? = renderer.townDialog { renderer.buildPage = max(0, renderer.buildPage + (e.keyCode == 124 ? 1 : -1)) }
            else { renderer.pan.x += e.keyCode == 124 ? step : -step }
        case 125: renderer.pan.y += step
        case 126: renderer.pan.y -= step
        case 36, 76: if renderer.townOpen == nil, !renderer.inCombat { renderer.buttonClick(); renderer.endTurn() }   // Return / Enter (end_turn.hot_keys on the button: its click)
        case 14: if renderer.townOpen == nil, !renderer.inCombat { renderer.buttonClick(); renderer.endTurn() }       // E
        // the battlefield's hot keys (0x6335c0): F10 (key 0x79) toggles the movement shadow, G
        // (combat_grid_toggle.hot_keys) the grid; each change is kept at once, as the exe's setters do
        case 31:   // O: the combat options (combat_options.hot_keys), when its button is enabled
            if renderer.inCombat, renderer.prompt == nil, renderer.combatOptions == nil, renderer.saveDialog == nil, let cs = renderer.combat, let b = cs.battle,
               renderer.combatButtons(cs, b).contains(where: { $0.key == "options" && $0.enabled }) { renderer.buttonClick(); renderer.openCombatOptions() }
        case 109: if renderer.inCombat { renderer.settings.showMovementShading = !renderer.showMovementShading; renderer.settings.save() }
        case 5: if renderer.inCombat, renderer.prompt == nil { renderer.settings.showCombatGrid = !renderer.showCombatGrid; renderer.settings.save() }
        case 1: if renderer.inCombat, renderer.prompt == nil, let b = renderer.combat?.battle, !(renderer.combat?.busy ?? true), b.finished == nil { renderer.buttonClick(); b.wait(); renderer.combat?.pump() }   // S = wait (the button's hot key: its click)
        case 2: if renderer.inCombat, renderer.prompt == nil, let b = renderer.combat?.battle, !(renderer.combat?.busy ?? true), b.finished == nil { renderer.buttonClick(); b.defend(); renderer.combat?.pump() } // D = defend
        case 53:   // Escape closes a dialog, then leaves the town
            if renderer.townDialog != nil { renderer.townDialog = nil }
            else if renderer.townOpen != nil { renderer.closeTown() }
            else if case .hero? = renderer.adventureDialog { renderer.closeArmyScreen() }
        default: break
        }
    }
#endif
}

AppController.shared.initialArgs = args
AppController.shared.initialCentre = center
#if os(macOS)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.delegate = AppController.shared
app.run()
#else
_ = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(IOSAppDelegate.self))
#endif
