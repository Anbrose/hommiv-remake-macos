import Foundation

/// Which cells a hero can walk on, and what a step costs, for one map level.
public struct Passability {
    public let size: Int
    public private(set) var blocked: [Bool]     // [x * size + y]
    public private(set) var cost: [Float]       // movement points to enter the cell
    /// Pixels a creature standing on the cell is raised: bridge decks are drawn about 56 px above
    /// the river cells they span, their ramps half that.
    public private(set) var elevation: [Float]
    /// 0 = not a bridge, 1 = bridge running along x, 2 = along y: on a bridge you can only walk
    /// along it, and you get on and off at its ends.
    public private(set) var bridgeAxis: [UInt8]
    /// Road type on the cell (0 none, 1 stone, 2 dirt, 3 cobble); road-to-road moves cost the road's rate.
    public private(set) var roadType: [UInt8]
    /// Open sea: water terrain (0, or 9) that is not land by its overlays (heroes4.exe 0x405350,
    /// TransitionMasks.isLand): where ships sail.
    public private(set) var water: [Bool]
    /// Cells blocked by the ground itself (water, rivers, the map's edge); `blocked` adds what stands there.
    var terrainBlocked: [Bool]

    /// Decorative categories that do not block movement even though their footprint says so.
    static let walkable: Set<String> = ["flowers", "moss", "Mushrooms", "Cracks-Holes", "Dunes", "Lava flows-mud", "Stumps", "Logs", "Skeletons"]

    /// Movement cost per tile by terrain type, from the game's terrain descriptions
    /// (grass/dirt/subterranean 1, rough/volcanic 1.25, sand 1.5, snow 1.75, swamp 2, ice river 1.5).
    public static func terrainCost(_ type: UInt8) -> Float {
        switch type {
        case 2, 4, 15, 16, 18: return 1.25   // heroes4.exe's table 0x985378 (100 for the rest)
        case 6, 9, 11: return 1.5
        case 5: return 1.75
        case 3: return 2
        default: return 1
        }
    }
    /// Movement rate of a road type for road-to-road moves.
    public static func roadRate(_ type: UInt8) -> Float { type == 2 ? 1 : 0.75 }

    public init(map: MapFile, level: Int, objects: [MapScene.Placed], transitions: TransitionMasks) {
        size = map.size
        blocked = [Bool](repeating: true, count: size * size)
        cost = [Float](repeating: 1, count: size * size)
        elevation = [Float](repeating: 0, count: size * size)
        bridgeAxis = [UInt8](repeating: 0, count: size * size)
        roadType = MapScene.roadTypes(map: map, level: level)
        water = [Bool](repeating: false, count: size * size)
        occupied = [Bool](repeating: false, count: size * size)
        edgeBlocked = [Bool](repeating: false, count: size * size)
        terrainBlocked = [Bool](repeating: true, count: size * size)
        entry = [UInt8](repeating: 0, count: size * size)
        trigger = [Int32](repeating: -1, count: size * size)
        let cells = map.cells[level]
        for x in 0..<size {
            for y in 0..<size {
                guard let c = cells[x * size + y] else { continue }
                let i = x * size + y
                // the exe's one medium test (0x405350, both for a ship's and a land army's step,
                // 0x4fea80 / 0x4ff70b): water (0, and type 9) whose land overlays close the
                // cell is land, walked at its base terrain's cost (0x63fe30: water 100)
                if transitions.isLand(c) {
                    if c.type == 10 || c.type == 11 { continue }   // other rivers (need a bridge)
                    cost[i] = Passability.terrainCost(c.type)
                } else {
                    water[i] = true; continue
                }
                blocked[i] = false; terrainBlocked[i] = false
            }
        }
        let debug = ProcessInfo.processInfo.environment["H4DEBUG"] != nil
        for p in objects where !Passability.walkable.contains(p.category) {
            if debug, p.sprite.footprint.w * p.sprite.footprint.h > 1 || p.category == "mine" {
                print("footprint \(p.name) @(\(p.cellX),\(p.cellY)) \(p.sprite.footprint) blocked \(p.sprite.blocked) visitable \(p.sprite.visitable)")
            }
            // pickups block too: the hero stops next to them and takes them from there
            for b in p.sprite.blocked {
                let x = p.cellX + b.x, y = p.cellY + b.y
                if x >= 0, x < size, y >= 0, y < size { blocked[x * size + y] = true; occupied[x * size + y] = true; edgeBlocked[x * size + y] = true }
            }
        }
        // the objects' entry edges and trigger cells (0x4d6150): towns at their gates, piles on
        // every side (wandering stacks and armies are opened all round where GameState places them)
        for (k, p) in objects.enumerated() { if let e = p.sprite.entryEdges { addEntries(e, at: p.cellX, p.cellY, object: k) } }
        // bridges (and their ramps) are walkable over the river they span: their whole footprint is a deck
        for p in objects where p.category == "movement modifiers" && p.name.lowercased().contains("bridge") {
            let raise: Float = p.name.lowercased().contains("ramp") ? 28 : 56
            for i in 0..<p.sprite.footprint.w {
                for j in 0..<p.sprite.footprint.h {
                    let x = p.cellX + i, y = p.cellY + j
                    if x >= 0, x < size, y >= 0, y < size {
                        blocked[x * size + y] = false; terrainBlocked[x * size + y] = false; cost[x * size + y] = 1; elevation[x * size + y] = raise
                        edgeBlocked[x * size + y] = false
                        bridgeAxis[x * size + y] = 3   // axis decided below
                    }
                }
            }
        }
        for x in 0..<size {
            for y in 0..<size where bridgeAxis[x * size + y] == 3 {
                let alongX = (x > 0 && bridgeAxis[(x - 1) * size + y] != 0) || (x + 1 < size && bridgeAxis[(x + 1) * size + y] != 0)
                bridgeAxis[x * size + y] = alongX ? 1 : 2
            }
        }
    }

    /// A hand-made level (tests): terrain types by cell [x * size + y] (nil: off the map),
    /// road types by cell; nothing stands on it.
    init(size: Int, terrain: [UInt8?], roads: [UInt8] = []) {
        self.size = size
        let n = size * size
        blocked = [Bool](repeating: true, count: n); cost = [Float](repeating: 1, count: n)
        elevation = [Float](repeating: 0, count: n); bridgeAxis = [UInt8](repeating: 0, count: n)
        roadType = roads.count == n ? roads : [UInt8](repeating: 0, count: n)
        water = [Bool](repeating: false, count: n); occupied = [Bool](repeating: false, count: n)
        edgeBlocked = [Bool](repeating: false, count: n); terrainBlocked = [Bool](repeating: true, count: n)
        entry = [UInt8](repeating: 0, count: n); trigger = [Int32](repeating: -1, count: n)
        for i in 0..<n {
            guard let t = terrain[i] else { continue }
            if [0, 9, 10, 11].contains(t) { water[i] = t == 0; continue }
            cost[i] = Passability.terrainCost(t); blocked[i] = false; terrainBlocked[i] = false
        }
    }
    /// An object on a hand-made level (tests): its footprint cells block (and their edges, as
    /// an object's do), its entry edges open it.
    mutating func place(at x0: Int, _ y0: Int, blocked cells: [(x: Int, y: Int)], entries: Sprite.EntryEdges?) {
        for c in cells { block(x0 + c.x, y0 + c.y); if x0 + c.x < size, y0 + c.y < size { edgeBlocked[(x0 + c.x) * size + y0 + c.y] = true } }
        if let e = entries { addEntries(e, at: x0, y0, object: 0) }
    }
    /// A bridge deck cell (tests).
    mutating func makeBridge(_ x: Int, _ y: Int, axis: UInt8) {
        let i = x * size + y
        blocked[i] = false; terrainBlocked[i] = false; bridgeAxis[i] = axis
    }

    /// May a hero step from one cell to a neighbouring one? Bridges only allow moves along their axis.
    public func canStep(from x0: Int, _ y0: Int, to x1: Int, _ y1: Int) -> Bool {
        guard isFree(x1, y1) else { return false }
        let dx = x1 - x0, dy = y1 - y0
        // no cutting a corner past an object's cell (0x4d79d0: its edges are blocked)
        if dx != 0, dy != 0, edgeAt(x1, y0) || edgeAt(x0, y1) { return false }
        for i in [x0 * size + y0, x1 * size + y1] {
            switch bridgeAxis[i] {
            case 1: if dy != 0 { return false }
            case 2: if dx != 0 { return false }
            default: break
            }
        }
        return true
    }

    public func elevation(_ x: Int, _ y: Int) -> Float {
        x >= 0 && x < size && y >= 0 && y < size ? elevation[x * size + y] : 0
    }

    /// An object's footprint covers the cell (its four edges are blocked: no corner cutting past it).
    public var edgeBlocked: [Bool] = []
    func edgeAt(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < size && y < size && edgeBlocked[x * size + y] }
    /// Forced exits of the route planner (heroes4.exe 0x4ff856, adventure_guards_spec.md): in a
    /// cell of the zone of a stack the player sees, the one direction a route may go on in
    /// (toward the stack). Set per army by GameState.preparePlanner.
    public var forcedExit: [Int: Int] = [:]
    /// Bumped whenever what stands on the level changes (the guard floods depend on it).
    public internal(set) var revision = 0
    /// Entry edges by cell (as the exe's cell bytes +0x1a / +0x1f): bit 0 the cell's -y edge,
    /// bit 1 its -x edge may be crossed into an object (Sprite.EntryEdges).
    public var entry: [UInt8] = []
    /// The object a trigger cell belongs to (index into the placed list), -1 for none.
    public var trigger: [Int32] = []
    /// Something stands on the cell (an object, a monster, an army, a ship).
    public private(set) var occupied: [Bool] = []
    public mutating func free(_ x: Int, _ y: Int) {
        revision &+= 1
        if x >= 0, x < size, y >= 0, y < size {
            occupied[x * size + y] = false; blocked[x * size + y] = terrainBlocked[x * size + y]; edgeBlocked[x * size + y] = false
            if !trigger.isEmpty { trigger[x * size + y] = -1 }   // nothing left there to enter
        }
    }
    public mutating func block(_ x: Int, _ y: Int) {
        revision &+= 1
        if x >= 0, x < size, y >= 0, y < size { occupied[x * size + y] = true; blocked[x * size + y] = true }
    }
    public func isWater(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < size && y < size && water[x * size + y] }
    /// Open water nothing stands on.
    public func isFreeWater(_ x: Int, _ y: Int) -> Bool { isWater(x, y) && !occupied[x * size + y] }

    /// Free edges through gateways, portals and ferries: approach cell -> the destinations'
    /// approach cells (GameState.refreshJumps); a jump costs the one step onto the object.
    public var jumps: [Int: [Int]] = [:]
    /// Pathfinding's relief on rough terrain for the army being routed (GameState sets it).
    public var relief: Float = 0

    /// Make a free cell a stop or free it again (a border gate's passage: Keymasters.swift);
    /// what stands there and its entry edges stay.
    public mutating func setStop(_ x: Int, _ y: Int, _ stop: Bool) {
        guard x >= 0, x < size, y >= 0, y < size else { return }
        let i = x * size + y, v = stop || terrainBlocked[i]
        if blocked[i] != v { blocked[i] = v; revision &+= 1 }
    }

    public func isFree(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && x < size && y >= 0 && y < size && !blocked[x * size + y]
    }

    /// Cost of stepping from (x0, y0) onto (x1, y1): the target cell's terrain cost, or the
    /// road's rate when both cells have a road ("road-to-road moves, regardless of the
    /// terrain"); x1.5 diagonally (0x4ff180: cost += cost >> 1).
    public func stepCost(from x0: Int, _ y0: Int, to x1: Int, _ y1: Int) -> Float {
        Float(stepCost100(from: x0, y0, to: x1, y1)) / 100
    }

    /// The planner (heroes4.exe 0x4ff180, adventure_pathing_spec.md; Pathing.swift): the route
    /// from one cell to another, excluding the start and including the goal, or nil. A goal
    /// that is an object's cell is reached by a step through one of its entry edges.
    public func path(from start: (Int, Int), to goal: (Int, Int), afloat: Bool = false) -> [(x: Int, y: Int)]? {
        guard start != goal, goal.0 >= 0, goal.1 >= 0, goal.0 < size, goal.1 < size,
              isFree(goal.0, goal.1) || trigger[goal.0 * size + goal.1] >= 0 || afloat && isFreeWater(goal.0, goal.1) else { return nil }
        let t = goal.0 * size + goal.1
        return route(to: t, in: search(from: start, goals: [t], afloat: afloat), from: start)
    }
    /// A step's cost in hundredths (the planner's integers): diagonal cost += cost >> 1.
    func stepCost100(from x0: Int, _ y0: Int, to x1: Int, _ y1: Int) -> Int {
        let i = x1 * size + y1
        // onto a bridge's deck 75 whatever lies under it or runs over it (0x4ffa44)
        if bridgeAxis[i] != 0 { return x0 != x1 && y0 != y1 ? 75 + 37 : 75 }
        let base = roadType[i] > 0 && roadType[x0 * size + y0] > 0 ? Passability.roadRate(roadType[i]) : cost[i] > 1 ? max(1, cost[i] - relief) : cost[i]
        let c = Int((base * 100).rounded())
        return x0 != x1 && y0 != y1 ? c + c >> 1 : c
    }
}

/// A hero on the adventure map.
public final class Hero {
    /// adv_actor name without prefix, e.g. "hero.life_might_male"; a heroless army's strongest creature ("Gold Golem").
    public var actor: String
    /// An army without a hero (heroes4.exe: a t_army whose creature array holds no hero, made by
    /// splitting an army or leaving a town without one, army_split_spec.md): this object only carries
    /// the army on the map; its own hero fields are unused.
    public var heroless = false
    /// The army's place in the player's army list (new armies go to the end).
    public var listRank = 0
    /// The army's heroes: the leader and its companions, none for a heroless army.
    public var members: [Hero] { heroless ? [] : [self] + companions }
    public var name = "Hero"
    public var keyword = ""           // heroes table keyword, also the portrait layer name
    public var alignment = "life"
    /// The army travelling with the hero (the hero is a stack of his own, drawn first).
    public struct Stack {
        public var creature: String; public var count: Int
        /// The adventure spells on the stack (heroes4.exe's army-member bitset +0x84, 0x652ee0 /
        /// 0x652f20): Guardian Angel from Immortality stays until it saves the stack in a battle.
        public var adventureEffects: Set<Int> = []
        public init(creature: String, count: Int, adventureEffects: Set<Int> = []) { self.creature = creature; self.count = count; self.adventureEffects = adventureEffects }
    }
    public var army: [Stack] = []
    public static let armySlots = 7   // the hero plus six stacks
    /// Secondary skills by family keyword ("stealth", "scouting", "tactics", ...) at level
    /// 1 basic ... 5 grandmaster (table.skills: <family>_<basic|advanced|expert|master|grandmaster>).
    public var skills: [String: Int] = [:]
    public func skill(_ family: String) -> Int { skills[family] ?? 0 }
    public var experience = 0
    /// The hero's level: raised a step at a time as experience allows (Hero.levelUp).
    public var level = 1
    /// The level at which Combat was last offered (heroes4.exe hero+0x69c).
    public var lastCombatOffer = 0
    /// Experience needed for a level: 0, 1000, 2000, then each step grows by 100 x trunc(the
    /// previous step x 0.012) (heroes4.exe 0x72b4e0; levels up to 70).
    public static let experienceTable: [Int] = {
        var e = [0, 0, 1000, 2000]   // index = level
        while e.count <= 70 { let n = e.count; e.append(e[n - 1] + 100 * Int(Double(e[n - 1] - e[n - 2]) * 0.012)) }
        return e
    }()
    /// Worn artifacts by slot (RuleTables.equipSlots order; artifact ids of RuleTables.artifactIds), and the backpack.
    public var equipped: [Int?] = Array(repeating: nil, count: 14)
    public var backpack: [Int] = []
    /// Other heroes travelling in this army (a map can put several heroes in one army).
    public var companions: [Hero] = []
    /// The hero's class (0...47, table.skill_weights order), -1 unknown.
    public var heroClass = -1
    public var home: (x: Int, y: Int) = (0, 0)   // where a beaten hero regroups
    /// The army's patrol (creature array +0x40 type, +0x44 radius, +0x30 home: the cell it was
    /// placed on, 0x640ae0). nil: the constructor's (0x63f42b) type 0, radius 255 -- no limit.
    public var patrol: Patrol? = nil
    public struct Patrol: Equatable {
        /// 0 none, 1 guard (always radius 3), 2 patrol (the map's radius) [names inferred].
        public var type: Int
        /// Cells; 255 = no limit (0x642110 tests the byte against 0xff, else signed).
        public var radius: Int
        public var home: (x: Int, y: Int)
        public init(type: Int, radius: Int, home: (x: Int, y: Int)) { self.type = type; self.radius = radius; self.home = home }
        /// A placed army's: the record's type and radius (MapObject.patrol), its home the cell it
        /// is placed on (0x640ae0 at placement: the home is still unset, -1).
        public init?(placed o: MapObject) {
            guard let p = o.patrol else { return nil }
            self.init(type: p.type, radius: p.radius, home: (o.x, o.y))
        }
        public static func == (a: Patrol, b: Patrol) -> Bool { a.type == b.type && a.radius == b.radius && a.home == b.home }
        /// 0x642110: a destination is the army's when it lies within the radius of its home
        /// (dx² + dy² <= r², the level not compared); radius 255 allows any.
        public func allows(_ x: Int, _ y: Int) -> Bool {
            guard radius != 255 else { return true }
            let r = Int(Int8(truncatingIfNeeded: radius)), dx = x - home.x, dy = y - home.y
            return dx * dx + dy * dy <= r * r
        }
    }
    public var z = 0                              // map level (0 surface, 1 underground)
    /// Aboard a ship: the ship's alignment (it draws the hero as adv_actor.ships.<alignment>).
    public var boat: String? = nil
    /// The player (colour) the hero serves.
    public var owner = 0
    /// A ship this hero is walking to, to board.
    public var boardTarget: (Int, Int)? = nil
    /// An enemy hero this hero is on its way to attack.
    public var attackTarget: Hero? = nil
    /// A friendly army this army is on its way to meet (the trade, army_split_spec.md §0).
    public var tradeTarget: Hero? = nil
    // What adventure objects gave the hero (heroes4.exe's bonus array at hero+0x10: attack,
    // defense, speed and spell points; the Dream Teachers visited at +0x7a0)
    public var attackBonus = 0, defenseBonus = 0, speedBonus = 0, spellPointBonus = 0
    public var dreamTeachers = 0
    /// The spells the hero knows (spell ids, RuleTables.spells; heroes4.exe's bitset at hero+0x780).
    public var spells: Set<Int> = []
    /// Spell points now (nil: full), and the percent mana sources restored today (hero+0x7e8).
    public var spellPoints: Int? = nil
    public var manaRestoredToday = 0
    /// Once-per-hero objects this hero has used ("z|x|y" keys).
    public var visitedObjects: Set<String> = []
    /// The wandering armies the hero has sneaked past and been paid for (hero +0x620, a set of
    /// t_army +0x2c ids: 0x733e20), by Monster.uid.
    public var eluded: Set<Int> = []
    /// What the heroes of this army gained by sneaking past armies on the move under way (the
    /// mover's list +0x9c, 0x546050), shown and cleared when the move ends (0x546720).
    public var eludedGains: [(hero: Hero, amount: Int)] = []
    /// What the hero took at a university, by "z|x|y|slot": [skill, level] (hero+0x7c4, 0x840770).
    public var universitySlots: [String: [Int]] = [:]
    /// The adventure spells on the hero himself (the army-member bitset +0x84, as on a stack).
    public var adventureEffects: Set<Int> = []
    /// Until the next battle: fountain effects on the hero ("strength", "speed", "vigor").
    public var fountainEffects: Set<String> = []
    /// Until the next battle, for the army: luck and morale by object type, and a temple's alignment.
    public var armyLuck: [String: Int] = [:], armyMorale: [String: Int] = [:]
    public var templeAlignment: String? = nil
    /// Timed army effects by object type (movement boosters, lodges): days left.
    public var timedEffects: [String: Int] = [:]
    public var x: Int, y: Int         // current cell
    public var facing = "s"
    public var movement: Float
    /// Movement per day: the slowest of the hero and the creatures travelling with it.
    public var maxMovement: Float
    /// A hero's own movement (the recording: a level 15 hero shows 22, a low one 20).
    /// A hero's own movement per day: 2256 points, 100 to a cell (heroes4.exe 0x72a260:
    /// 1200 + 11 x 2400 / 25; the recording shows a hero with 22).
    public static let baseMovement: Float = 22.56
    /// Remaining path (next cell first) while walking, and progress 0..1 to its first cell.
    public var path: [(x: Int, y: Int)] = []
    /// The walk under way was checked as it began (GameState.cutWalk, 0x5439e0).
    var walkChecked = false
    /// The walk was cut or stopped short of its route: what its end would have used is not used.
    var walkCut = false
    /// Where each hero and stack of the army stands in its row's seven places (TownArmies).
    public var rowKeys: [String?] = []
    /// The cell the player clicked for the planned route (it may end short, at a gateway).
    public var planGoal: (Int, Int)? = nil
    public var progress: Float = 0
    /// Cells walked so far (fractional; the --walk snapshot hook stops on it).
    public var distance: Float = 0
    /// The walk's animation while walking (heroes4.exe t_army_mover, re/adventure_walk_spec.md).
    public var walkAnim: ArmyWalk? = nil
    /// The actor state to draw and its frame: "prewalk" / "walk" / "postwalk" while walking,
    /// "attack" held as the army reaches an enemy army (0x522560); nil standing ("wait").
    public var animState: String? = nil
    public var animFrame = 0
    /// The adv_actor model the army is drawn with: its ship at sea (adv_actor.ships.<alignment>).
    public var model: String {
        boat.map { "ships.\(["life", "order", "death", "chaos", "nature", "might"].contains($0) ? $0 : "generic")" } ?? actor
    }
    /// A path shown but not yet confirmed (HoMM style: click once to see, again to go).
    public var plan: [(x: Int, y: Int)] = []
    /// The object the current plan/path leads to (a pickup taken on arrival), by cell and name.
    public var target: (x: Int, y: Int, name: String)?
    /// The object's cell the planned route enters it by (the route's last cell, 0x500160).
    public var targetCell: (x: Int, y: Int)?

    public init(actor: String, x: Int, y: Int, movement: Float = 20) {
        self.actor = actor; self.x = x; self.y = y; self.movement = movement; maxMovement = movement
    }

    public var isWalking: Bool { !path.isEmpty }

    /// Fractional map position while walking.
    public var position: (x: Float, y: Float) {
        guard let next = path.first else { return (Float(x), Float(y)) }
        return (Float(x) + (Float(next.x) - Float(x)) * progress, Float(y) + (Float(next.y) - Float(y)) * progress)
    }

    /// The cell the army is sorted by on the map (heroes4.exe t_army_mover 0x545560 / 0x545d90):
    /// it moves onto the next cell when half the step is walked, while its picture moves smoothly.
    public var drawCell: (x: Int, y: Int) {
        guard let next = path.first, progress >= 0.5 else { return (x, y) }
        return (next.x, next.y)
    }

    /// Pixels the hero is raised at its current (fractional) position.
    public func elevation(in p: Passability) -> Float {
        let here = p.elevation(x, y)
        guard let next = path.first else { return here }
        return here + (p.elevation(next.x, next.y) - here) * progress
    }

    public static func facing(dx: Int, dy: Int) -> String {
        switch (dx.signum(), dy.signum()) {
        case (1, 0): return "sw"
        case (-1, 0): return "ne"
        case (0, 1): return "se"
        case (0, -1): return "nw"
        case (1, 1): return "s"
        case (-1, -1): return "n"
        case (1, -1): return "w"
        case (-1, 1): return "e"
        default: return "s"
        }
    }
}

/// Turn state of a scenario in progress.
public final class GameState {
    public let map: MapFile
    /// The map level in play (0 surface, 1 underground): the active hero's, or the one viewed.
    public var level: Int { didSet { dangerCache = nil; zoneCache = [:] } }
    /// Each level's scene and passability; `scene` and `passability` are the current level's.
    public let scenes: [MapScene]
    public internal(set) var passabilities: [Passability]
    public var scene: MapScene { scenes[min(level, scenes.count - 1)] }
    public internal(set) var passability: Passability {
        get { passabilities[min(level, passabilities.count - 1)] }
        set { passabilities[min(level, passabilities.count - 1)] = newValue }
    }
    public var heroes: [Hero] = []
    /// The computer players' treasuries by colour.
    public var aiResources: [Int: [String: Int]] = [:]
    /// A computer player's resource weights (player +0x10c, from the start of its turn) and
    /// building budget (+0x28), material order (AIEconomy.swift).
    public var aiWeights: [Int: [Float]] = [:]
    public var aiBudget: [Int: [Int]] = [:]
    /// The pending battle with an enemy army was started by the computer (the player defends).
    public var aiAttacking = false
    /// The player acting now (the human, or a computer player during its turn).
    public var acting: Int? = nil
    public var actingColour: Int { acting ?? map.humanColour }
    public var isHumanActing: Bool { acting == nil || acting == map.humanColour }
    /// The other players' heroes on the map (armies led by heroes; companions travel with them).
    public var enemyHeroes: [Hero] = []
    /// Obelisks: visits per colour, the treasures' places once found ([x, y, level]), the colours dug.
    public var obeliskVisits: [String: Int] = [:]
    public var digSites: [String: [Int]] = [:]
    public var dug: Set<String> = []
    /// The puzzle to show (an obelisk just visited).
    public var puzzleOpen: String?
    /// Towers, cartographers and Windows of the Magi: the players (colours) that have visited each
    /// (object key), for the first / re-visit texts and the computer's interest (ShroudRemovers.swift).
    public var shroudVisits: [String: [Int]] = [:]
    /// A Window of the Magi's eyes being shown to the player (the view plays it).
    public var magiView: MagiView?
    /// Empty ships on the water.
    public var boats: [Boat] = []
    /// A script's fight: what runs when it is won and when it is lost.
    public var scriptBattle: (win: ScriptNode?, lose: ScriptNode?, context: ScriptContext)?
    /// A siege waiting for the combat screen: the hero and the town.
    public var pendingSiege: (hero: Hero, town: Int)?
    /// A battle with an enemy hero army waiting for the combat screen.
    public var pendingHeroBattle: (hero: Hero, enemy: Hero)?
    /// A computer army's attack on one of the player's towns (TownBattles.swift): waiting for the
    /// combat screen, and being fought (until finishTownDefence).
    public var pendingTownDefence: TownDefence?
    public var townDefence: TownDefence?
    /// A town's garrison gathered into one army for a battle (gatherGarrison): the town, the
    /// army's leader and what the leader had of its own before.
    var gatheredGarrison: (town: Int, lead: Hero, companions: [Hero], army: [Hero.Stack], rowKeys: [String?])?
    /// The "Spoils of War" dialog after a won battle (Booty.swift): open while non-nil.
    public var booty: Booty?
    /// Two of the player's armies met (the trade): the army screen of the two waits for the UI.
    public var pendingTrade: (hero: Hero, other: Hero)?
    /// Each adventure object's rolled contents and state, by "level|x|y".
    public var objectStates: [String: ObjectState] = [:]
    /// Artifacts already handed out by the random picker (it avoids repeats).
    public var usedArtifacts: Set<Int> = []
    /// A yes/no question an object asks (the UI shows it; yes runs the action).
    public var question: (text: String, yes: () -> Void)?
    /// A choice an object offers: the question, the options, what picking one does.
    public var choice: (text: String, options: [String], pick: (Int) -> Void)?
    /// An altar's or a magic gem's hero pick (the UI shows it; OK runs `ok` with the chosen hero).
    public var heroPick: HeroPick?
    /// A hut's, school's, university's, library's or the Tree of Knowledge's selection dialog.
    public var skillDialog: SkillDialog?
    /// A gateway's destinations when there are two or more (t_dialog_teleporter_entrance): the
    /// object's name and text, each destination as "level|x|y" with its label.
    public var teleportChoice: (title: String, text: String, dests: [String], labels: [String], pick: (Int) -> Void)?
    /// A hire dialog to open (a tavern visited, a town's tavern).
    public var hireOpen: HireOffer?
    /// A map dwelling's recruit dialog to open: the dwelling and the visiting hero.
    public var dwellingOpen: (dwelling: Int, hero: Hero)?
    /// Each player's keys from keymaster's tents (player +0xec: the tents' colour subtypes).
    public var keys: [Int: Set<String>] = [:]
    /// The border gates' passage cells (Keymasters.swift), found once.
    var borderGateCache: [(z: Int, x: Int, y: Int, colour: String)]?
    /// A hero went through a portal (the view should follow).
    public var jumped = false
    /// The player's shroud and fog per map level (Fog.swift): 0 unexplored, 1 explored, 2 seen, and
    /// the vision level of seen cells; off, everything shows.
    public var fog: [[UInt8]] = []
    public var fogLevel: [[Int8]] = []
    public var fogEnabled = true
    /// A cheat code was used (heroes4.exe game +0xe0, Cheats.swift): a victory's high score is "Cheater".
    public var cheated = false
    /// Auto Play (nwcGoSolo, global 0xac1178): the computer plays the human's turns while on;
    /// `autoPlayPending`: the turn to end and play next.
    public var autoPlay = false, autoPlayPending = false
    /// The shroud changed (the view redraws it).
    public var visionChanged = false
    /// The planner's gateway edges and which object each approach cell leads through.
    var jumpSources: [Int: MapScene.Placed] = [:]
    var jumpsLevel = -1
    var waterBodies: [[Int]] = []
    /// A blacksmith's or conservatory's shop to open, a sanctuary's dialog.
    public var shopOpen: ShopOffer?
    public var sanctuaryOpen: SanctuaryOffer?
    /// Armies hidden in sanctuaries (by object key), and the sanctuaries paid for today.
    public var sanctuaryGuests: [String: Hero] = [:]
    public var sanctuaryPaid: Set<String> = []
    /// The marketplace to open (its rate class: 3 the panel's Marketplace, 2 a Trading Post).
    public var marketOpen: Int?
    /// Things that happened this frame, for the UI (e.g. "picked up Resources.Gold").
    public var log: [String] = []
    /// Sounds the last actions call for (names under "sound.", e.g. miscellaneous.flag_mine), for the UI to play.
    public var sounds: [String] = []
    /// The map's scripted events and their state.
    public let scripts = ScriptState()
    /// The player's difficulty chosen on the new-game screen (heroes4.exe game +0x64c, 0 easy ..
    /// 4 impossible; written by the scenario dialog 0x677910, clamped to 0...4). Not the map's
    /// rated difficulty: the starting treasuries, the computer's income, its fight predictions
    /// and the wandering monsters' size all read this one.
    public var difficulty = 1
    /// The player's treasury (set from the starting table for the difficulty, AIEconomy.swift).
    public var resources: [String: Int] = GameState.startingResources(difficulty: 1, computer: false)
    public var tables: RuleTables?
    public struct Town {
        public let x: Int, y: Int
        public var name: String
        public let alignment: String
        public var owned: Bool
        /// The owning player (0 = the human), nil when neutral.
        public var owner: Int? = nil
        public var buildings: Set<String> = []          // building keywords, as in the buildings table
        /// Buildings the map allows (the editor's town settings); nil = all.
        public var allowed: Set<String>? = nil
        public var available: [String: Int] = [:]      // creature keyword -> recruits waiting
        /// The part of a recruit not grown yet, in 700ths (the exe keeps the population x 700, town +0x130).
        public var growthRemainder: [String: Int] = [:]
        public var builtToday = false
        public var terrain: UInt8 = 1
        public var z = 0                                // map level
        /// The mage guild's spells by guild level (1...5), drawn at the start of the game.
        public var guildSpells: [[Int]] = []
        /// Days before the tavern has a hero to hire again (heroes4.exe town+0x18c).
        public var tavernDays = 0
        /// The treasury's gold interest of yesterday (heroes4.exe town+0x128 >> 8; not yet earned here).
        public var treasuryInterest = 0
        /// The town's garrison: the creatures that defend it.
        public var garrison: [Hero.Stack] = []
        /// Heroes stationed in the town (they take garrison slots and defend it).
        public var garrisonHeroes: [Hero] = []
        /// What the garrison's creature stacks carry (t_stack_with_backpack: the spoils a heroless
        /// garrison wins, 0x7fb560's first creature stack with a backpack), kept together as a
        /// heroless army's backpack stands in for its stacks' (Booty.swift).
        public var garrisonBackpack: [Int] = []
        /// Where each garrison stack and hero stands in the row's seven places (TownArmies).
        public var rowKeys: [String?] = []
        /// The town's prison (town+0x158): each held hero with the player it was taken from
        /// (the 8-byte entry {hero, player} 0x89deb0 appends).
        public var prisoners: [Prisoner] = []
        /// 0 no walls, 1 fort, 2 citadel, 3 castle (the siege layout).
        public var castleLevel: Int { buildings.contains("castle") ? 3 : buildings.contains("citadel") ? 2 : buildings.contains("fort") ? 1 : 0 }
    }
    public struct Mine {
        public let x: Int, y: Int, name: String, resource: String, amount: Int; public var owned: Bool; public var z = 0
        /// The player (colour) the mine works for, nil unflagged.
        public var owner: Int? = nil
        /// The troops left in it (t_mine +0x54, the map record's creature array, 0x7d3fb0).
        public var guards: [Hero.Stack] = []
    }
    /// A creature dwelling on the map: a week's growth waits at the start; once owned it grows by
    /// the weekly growth in fourteenths each day (heroes4.exe 0x43cdb0: half a week's growth a week).
    /// Unowned ones of level 2..4 are guarded (Dwellings.swift).
    public struct Dwelling {
        public let x: Int, y: Int, name: String, creature: String; public var available: Int; public var z = 0
        public var owned = false, fourteenths = 0
        /// The player (colour) that flagged it, nil unowned; its guards and their growth in 256ths.
        public var owner: Int? = nil
        public var guards = 0, guardFraction = 0
        /// The players (colours) that have visited it: their right click tells what waits.
        public var visited: Set<Int> = []
    }
    public struct Monster {
        public var x: Int, y: Int
        public var z = 0   // map level
        /// The guards of a creature bank being fought (its object key), not a wandering stack.
        public var bank: String? = nil
        public let name: String, creature: String; public var count: Int
        /// The lower-level stack spending what is left of the monster's value (heroes4.exe 0x7f32b0).
        /// The army's other stacks: a random monster's escort, or a placed army's further stacks.
        public var extra: [(creature: String, count: Int)] = []
        /// What a placed army's stacks carry (their backpacks, t_stack_with_backpack): the spoils.
        public var artifacts: [Int] = []
        /// What a month-spawned stack carries over from its spawn record (t_army +0xec..+0xf8,
        /// +0xb4, +0xb8); nil for every other stack (the exe's -1s, re/month_events_spec.md).
        public var origin: MonthOrigin? = nil
        /// The way the stack was turned on the map (0x41ac80, an army reaching it); nil: as placed.
        public var facing: String? = nil
        /// Its adv_actor model, from the placed sequence's name ("actor_sequence.<model>.<state>.<facing>.h4d").
        public var model: String? {
            guard name.hasPrefix("actor_sequence.") else { return nil }
            let parts = name.dropFirst("actor_sequence.".count).replacingOccurrences(of: ".h4d", with: "").split(separator: ".")
            return parts.count > 2 ? parts.dropLast(2).joined(separator: ".") : nil
        }
        /// The army's identity (t_army +0x2c): what a hero who sneaked past it remembers (Hero.eluded).
        public var uid: Int
        /// The last identity handed out; a load moves it past the saved ones.
        public static var lastUID = 0
        public init(x: Int, y: Int, name: String, creature: String, count: Int, extra: [(creature: String, count: Int)] = []) {
            self.x = x; self.y = y; self.name = name; self.creature = creature; self.count = count; self.extra = extra
            Monster.lastUID += 1; uid = Monster.lastUID
        }
    }

    /// Wandering monster value per level (heroes4.exe 0x7f4530: 155 x 2, 310 x 2.5, 620 x 3, 1240 x 4)
    /// and the difficulty factor (0x7f4520 of game +0x64c: easy 2/3 ... impossible x3).
    public static let monsterBudget = [0, 310, 775, 1860, 4960]
    public static let difficultyFactor = [0.6667, 1.0, 1.5, 2.0, 3.0]
    static let seaCreatures: Set<String> = ["mermaid", "sea monster", "pirate"]

    /// The creature picker (heroes4.exe 0x7f3380): walks the creatures in the exe's id order and
    /// draws one uniformly among those of the alignment (nil: any), between the levels, allowed
    /// by the map's expansion, costing at most `cap` experience, living on water exactly when the
    /// stack stands on water (mermaid, sea monster, pirate); when `exclude` is given, the other
    /// creatures costing exactly `cap` are left out (the excluded one itself stays in).
    func pickCreature(alignment: String?, water: Bool, cap: Int, exclude: String?, levels: ClosedRange<Int>, rng: inout GameRandom) -> CreatureDef? {
        guard let t = tables else { return nil }
        let expansion = max(0, min(2, map.version - 27))
        var pick: CreatureDef? = nil, seen = 0
        for id in RuleTables.creatureIds {
            guard let d = t.creature(id), d.expansion <= expansion, d.experience <= cap else { continue }
            if let ex = exclude, d.keyword.lowercased() != ex.lowercased(), d.experience == cap { continue }
            guard GameState.seaCreatures.contains(d.keyword.lowercased()) == water, levels ~= d.level else { continue }
            if let a = alignment, d.alignment != a { continue }
            seen += 1
            if rng.next() % seen == 0 { pick = d }
        }
        return pick
    }

    /// The escort picker (heroes4.exe 0x7f32b0, re/monster_escort_spec.md): one draw (0x7f3380)
    /// among the leader's alignment, the leader's level and the one below, costing at most
    /// min(E, left) -- the leader itself included, others costing exactly that cap left out --
    /// buying left / cost of it. Drawing the leader merges into its own stack (0x6410d0), so the
    /// result is either extra leaders or one escort stack; never a second alignment or a third stack.
    func escort(for c: CreatureDef, water: Bool, left: Int, rng: inout GameRandom) -> (merged: Int, stack: (creature: String, count: Int)?) {
        let e = max(1, c.experience)
        guard left > 0, let p = pickCreature(alignment: c.alignment, water: water, cap: min(e, left), exclude: c.keyword,
                                            levels: (c.level - 1)...c.level, rng: &rng), p.experience > 0, left / p.experience > 0 else { return (0, nil) }
        if p.keyword.lowercased() == c.keyword.lowercased() { return (left / p.experience, nil) }
        return (0, (p.keyword, left / p.experience))
    }

    /// A wandering monster's army (heroes4.exe 0x7f3910): a value between 0.8 and 1.2 times the
    /// level's budget (or the editor's range in peasants), times the difficulty factor; about two
    /// thirds of it buys the creature ((2V + 3E - 1) / 3E, E its experience; sea monsters and
    /// mermaids spend it all). What is left goes to the escort picker (`escort`, 0x7f32b0).
    public func monsterArmy(_ c: CreatureDef, level: Int, range: (min: Int, max: Int)?, water: Bool = false, rng: inout GameRandom) -> (count: Int, escort: (creature: String, count: Int)?) {
        guard let t = tables else { return (1, nil) }
        let lo: Int, hi: Int
        if let r = range, let peasant = t.creature("peasant") {
            lo = r.min * peasant.experience; hi = r.max * peasant.experience
        } else {
            let base = Double(GameState.monsterBudget[min(4, max(1, level))])
            lo = Int(base * 0.8); hi = Int(base * 1.2)
        }
        let raw = hi > lo ? rng.next() % (hi - lo + 1) + lo : lo
        let value = Int(Double(raw) * GameState.difficultyFactor[min(4, max(0, difficulty))])   // game +0x64c (0x7f39d2)
        let e = max(1, c.experience)
        let sea = c.keyword.lowercased() == "sea monster" || c.keyword.lowercased() == "mermaid"
        let count = max(1, sea ? value / e : (2 * value + 3 * e - 1) / (3 * e))
        guard !sea else { return (count, nil) }   // 0x7f3bc2: no escort for ids 0x34 / 0x26
        let x = escort(for: c, water: water, left: value - count * e, rng: &rng)
        return (count + x.merged, x.stack)
    }
    public var towns: [Town] = []
    /// Every player's caravans on their way or camped outside their town (Caravans.swift).
    public var caravans: [Caravan] = []
    /// The next caravan's id (map+0x39c).
    public var nextCaravanId = 1
    public var mines: [Mine] = []
    public var dwellings: [Dwelling] = []
    public var monsters: [Monster] = [] { didSet { dangerCache = nil; zoneCache = [:]; monsterRevision &+= 1 } }
    var monsterRevision = 0
    /// The last guard map built (GuardZones.swift) and the key it was built for.
    var guardCache: (key: Int, map: GuardMap)?
    /// Armies whose move ended, to be checked for a hostile army falling on them (0x4f81e0).
    var pendingGuardChecks: [Hero] = []

    /// A wandering stack's guard zone (heroes4.exe 0x4979f0, GameState.flood): the cells its
    /// flood marks for an army without stealth, its own cell left out.
    var zoneCache: [Int: Set<Int>] = [:]
    public func zone(of i: Int) -> Set<Int> {
        if let z = zoneCache[i] { return z }
        var marks = [GuardMark?](repeating: nil, count: map.size * map.size)
        flood(from: (monsters[i].x, monsters[i].y), scouting: scouting(of: monsters[i]), stealth: -1, into: &marks, passability)
        var out = Set<Int>()
        for (k, m) in marks.enumerated() where m != nil && m!.dist > 0 { out.insert(k) }
        zoneCache[i] = out
        return out
    }
    var dangerCache: Set<Int>?
    /// Cells inside some wandering stack's guard zone.
    public var dangerCells: Set<Int> {
        if let d = dangerCache { return d }
        var out = Set<Int>()
        for i in monsters.indices where monsters[i].z == level && monsters[i].bank == nil { out.formUnion(zone(of: i)) }
        dangerCache = out
        return out
    }
    public func isDangerous(_ x: Int, _ y: Int) -> Bool { dangerCells.contains(x * map.size + y) }

    /// The movement an army gets per day: the slowest of the hero and its creatures.
    public func armyMovement(_ h: Hero) -> Float {
        if h.boat != nil { return seaMovement(h) }
        var m = h.heroless && !h.army.isEmpty ? Float.greatestFiniteMagnitude : Hero.baseMovement
        for s in h.army { if let c = tables?.creature(s.creature), c.move > 0 { m = min(m, Float(c.move)) } }
        if m == .greatestFiniteMagnitude { m = Hero.baseMovement }
        // Master / Grandmaster Pathfinding: the whole army +25% / +50% on land (0x6426c0)
        // Master / Grandmaster Pathfinding (125 / 150) and Boots of Speed style items add up
        // (0x6426c0: max(1, 0.01 x (PATH[pathfinding] + items)), the best hero of the army)
        let best = h.members.map { hh -> Int in
            [100, 100, 100, 100, 125, 150][hh.skill("pathfinding")] + hh.artifactEffects.filter { $0.type == 0x00 && $0.land }.reduce(0) { $0 + $1.amount }
        }.max() ?? 100
        return m * max(1, Float(best) / 100)
    }
    /// How much Pathfinding takes off rough terrain (in cells: 0.25, 0.5, then all of it; never
    /// below the plain cost; heroes4.exe's table [0, 25, 50, 100, 100, 100] of 100 a cell).
    public static func terrainRelief(_ h: Hero) -> Float {
        if h.timedEffects["spell.pathfinding"] != nil { return 100 }   // the Pathfinding spell: no penalty at all
        let pf = h.members.map { $0.skill("pathfinding") }.max() ?? 0
        return [0, 0.25, 0.5, 1, 1, 1][pf]
    }
    /// Recompute a hero's daily movement after its army changed (spent points stay spent).
    public func refreshMovement(_ h: Hero) {
        let spent = h.maxMovement - h.movement
        h.maxMovement = armyMovement(h)
        h.movement = max(0, h.maxMovement - spent)
    }
    /// Income per day from everything the player owns.
    public var income: [String: Int] {
        var out: [String: Int] = [:]
        for t in towns where t.owned { out["Gold", default: 0] += hallIncome(t) }
        for m in mines where m.owned { out[m.resource, default: 0] += m.amount }
        for (r, n) in artifactIncome { out[r, default: 0] += n }   // bags of gold, carts of ore...
        // Estates: 100 gold a day per level of the skill, plus 10% per level of the hero (table.skills)
        for h in heroes.flatMap({ $0.members }) where h.skill("estates") > 0 {
            out["Gold", default: 0] += 100 * h.skill("estates") * (10 + h.level) / 10
        }
        return out
    }
    public var day = 1
    public var week: Int { (day - 1) / 7 % 4 + 1 }
    public var month: Int { (day - 1) / 28 + 1 }
    public var dayOfWeek: Int { (day - 1) % 7 + 1 }
    /// Walk speeds in percent (heroes4.exe 0x7c91d0 defaults): the player's armies 150
    /// ([0xa75648]), the others 200 ([0xa75654]); a frame lasts 100 x (1000 / speed byte) / percent ms.
    public static var armySpeedPercent = SpeedOption.defaultArmy, otherArmySpeedPercent = SpeedOption.defaultEnemy
    /// show_enemy_moves ([0xa7565d], the enemy speed below "Off"): the computer players' armies
    /// walk on the map while the player sees them (0x544c93); otherwise they move at once.
    public static var showEnemyMoves = true
    /// The computer players' turns under way (End Turn until the new day), ComputerTurn.swift.
    public internal(set) var computerTurn: ComputerTurn? = nil
    /// The walk model of an adv_actor model (the renderer reads the files); defaults without it.
    public var gaitProvider: ((String) -> ArmyGait)? = nil
    func gait(_ model: String?) -> ArmyGait { model.flatMap { gaitProvider?($0) } ?? ArmyGait() }
    /// The adv_actor model an army is drawn with (0x72e080): its ship at sea, else a hero's custom
    /// model (Hero.adventureModel), else its class model; a custom model the archive lacks falls back
    /// to the class model (the caller checks).
    public func armyModel(_ h: Hero) -> String { h.boat == nil ? h.adventureModel(tables: tables) : h.model }
    /// An army's walking gait: its drawn model's.
    func armyGait(_ h: Hero) -> ArmyGait { gait(armyModel(h)) }
    /// The combat screen is open: the map waits (the exe's battle is modal, 0x521780).
    public var battleUnderway = false

    public convenience init(map: MapFile, level: Int, scene: MapScene) {
        self.init(map: map, level: level, scenes: [scene])
    }
    /// A game over the map's levels (scenes in level order); `level` is the one in play first.
    public init(map: MapFile, level: Int, scenes: [MapScene]) {
        self.map = map
        self.scenes = scenes
        self.level = min(level, scenes.count - 1)
        // (event triggers add nothing: no blocked cell, and their trigger cells neither stop routes nor
        // are entered -- 0x4cbc10 / 0x4d7580 ask vtable +0x18 / +0x4c, false for them)
        passabilities = scenes.map { Passability(map: map, level: $0.level, objects: $0.placed, transitions: $0.transitions) }
        // the map's empty ships (t_army records with a ship and no creatures)
        for o in map.objects where o.type == "boat" {
            guard let b = o.boat else { continue }
            boats.append(Boat(x: o.x, y: o.y, z: o.level, alignment: Battle.alignments[b], owner: o.owner))
            if o.level < passabilities.count { passabilities[o.level].block(o.x, o.y) }
        }
    }

    /// A 1x1 object with a "step here to use" mask: resources, chests, artifacts, campfires.
    public func isPickup(_ p: MapScene.Placed) -> Bool {
        p.sprite.footprint.w * p.sprite.footprint.h == 1 && !p.sprite.visitable.isEmpty && !p.sprite.blocked.isEmpty
    }

    /// The mine record for a placed object, if it is a working mine.
    public func mine(for p: MapScene.Placed) -> Int? {
        mines.firstIndex { $0.x == p.cellX && $0.y == p.cellY && $0.name == p.name && $0.z == level }
    }

    public func dwelling(for p: MapScene.Placed) -> Int? {
        dwellings.firstIndex { $0.x == p.cellX && $0.y == p.cellY && $0.name == p.name && $0.z == level }
    }

    public func monster(for p: MapScene.Placed) -> Int? {
        monsters.firstIndex { $0.x == p.cellX && $0.y == p.cellY && $0.name == p.name && $0.z == level && $0.bank == nil }
    }
    public func town(for p: MapScene.Placed) -> Int? {
        p.category == "castle" ? towns.firstIndex { $0.x == p.cellX && $0.y == p.cellY && $0.z == level } : nil
    }

    /// Objects a hero walks up to and uses: pickups, mines, dwellings, monsters and towns.
    public func isVisitable(_ p: MapScene.Placed) -> Bool {
        // a border gate the player has the key of is open ground (0x439400)
        if p.type == "border_gate", hasKey(map.humanColour, p.subtype) { return false }
        return hasVisit(p) || isPickup(p) || mine(for: p) != nil || dwelling(for: p) != nil || monster(for: p) != nil || town(for: p) != nil
    }

    /// The town screen to open, set when a hero enters a town; the UI clears it.
    public var enteredTown: Int?
    /// A message's title banner and the artifact it hands over (by the message's text).
    public var messageTitles: [String: String] = [:], messageArtifacts: [String: Int] = [:]
    /// Pictures a message shows under its text (a learned skill and the hero, ...), by the message.
    public var messagePictures: [String: [MessagePicture]] = [:]
    /// The cell an object's message box stands above (the visiting army's, 0x8760f0), by the message;
    /// messages without one are centred. The same for the object's yes / no question.
    public var messageAnchors: [String: (x: Int, y: Int)] = [:]
    public var questionAnchor: (x: Int, y: Int)? = nil
    /// The question's title banner (a guarded mine's name), nil none.
    public var questionTitle: String? = nil
    /// The campaign being played (its standard id and this scenario's index).
    public var campaign: (id: Int, index: Int)?
    /// The army that walked into the town now on screen (it is the visiting row, 0x8ac0c0's army).
    public var townVisitor: (town: Int, hero: Hero)?

    /// The last name component of a sprite entry: "adv_object.castle.Haven.Village R.h4d" -> "Village".
    static func shortName(_ entry: String) -> String {
        var parts = entry.split(separator: ".").map(String.init)
        if parts.last?.lowercased() == "h4d" { parts.removeLast() }
        var s = parts.last ?? entry
        if s.lowercased().hasSuffix(" r") { s.removeLast(2) }
        return s
    }

    /// What a right click on an object shows: a title and paragraphs, from the Adventure Object
    /// table (by the map record's type, or by name for resolved random objects), the artifact
    /// table, or the creature table; decorations get their name only.
    public func describe(_ p: MapScene.Placed) -> (title: String, body: [String]) {
        let short = GameState.shortName(p.name)
        guard let t = tables else { return (short, []) }
        func capitalised(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
        if let i = monster(for: p), let c = t.creature(monsters[i].creature) {
            let n = monsters[i].count
            return ("\(n) \(n == 1 ? c.name : c.plural)", ["Level \(c.level) \(capitalised(c.alignment)) creature", "Attack \(c.attack), Defense \(c.defense), Damage \(c.damageLow)-\(c.damageHigh), Hit Points \(c.hitPoints)"])
        }
        if p.type == "keymaster_tent" { return keymasterInfo(p) }
        if let i = town(for: p) {
            let town = towns[i]
            let kind = t.objectText("town", town.alignment, "name") ?? capitalised(town.alignment)
            let names = t.buildings(for: town.alignment).filter { town.buildings.contains($0.keyword) }.map { $0.name }
            return (town.name, ["\(kind) (\(town.owned ? "yours" : "unowned"))", "Buildings: " + (names.isEmpty ? "none" : names.joined(separator: ", "))])
        }
        if p.category.lowercased() == "artifacts" || p.type == "artifact" || p.type == "random_artifact" {
            let a = t.artifacts[p.subtype.lowercased()] ?? t.artifacts.values.first { $0.name.lowercased() == short.lowercased() }
            guard let a = a else { return (short, ["An artifact."]) }
            return (a.name, [a.help, "\(a.level) artifact" + (a.slot.isEmpty ? "" : ", worn as \(a.slot.lowercased())")])
        }
        var major = p.type, minor = p.subtype
        if major.isEmpty || major.hasPrefix("random") || major == "nothing", let byName = t.objectNames[short.lowercased()] { (major, minor) = byName }
        if major == "random_shrine" { major = "shrine" }
        if major == "random_monster" || major == "random_town" { return (short, []) }
        var title = t.objectText(major, minor, "name") ?? short
        var body: [String] = []
        if let i = dwelling(for: p) { body.append(t.objectText(major, minor, dwellingHelpKey(i)) ?? "") }   // 0x43e0e0
        else if let help = t.objectText(major, minor, "help") { body.append(help) }
        // fill the table's placeholders with what we know
        var creature: CreatureDef? = nil
        var count = 0
        if let i = dwelling(for: p) { creature = t.creature(dwellings[i].creature); count = dwellings[i].available }
        let level = minor.hasPrefix("level_") ? String(minor.dropFirst(6)) : p.subtype.hasPrefix("level_") ? String(p.subtype.dropFirst(6)) : "1"
        func fill(_ s: String) -> String {
            var s = s
            let subs: [(String, String)] = [("%object_name", title), ("%material_name", title), ("%Creature_name", creature?.plural ?? "creatures"),
                                            ("%creature_name", creature?.plural.lowercased() ?? "creatures"), ("%the_creatures", "the " + (creature?.plural.lowercased() ?? "creatures")),
                                            ("%Creatures", "\(count) " + (creature?.plural.lowercased() ?? "creatures")), ("%creatures", "\(count) " + (creature?.plural.lowercased() ?? "creatures")),
                                            ("%the_guards", dwelling(for: p).map { i in let n = dwellings[i].guards; return "\(n) " + (n == 1 ? creature?.name ?? "" : creature?.plural ?? "") } ?? ""), ("%spell_level", level), ("%magic_type ", ""), ("%magic_type", "Magic"), ("%skill_type", "primary"), ("%skill_name", "a skill"), ("%spell_name", "a spell")]
            for (k, v) in subs { s = s.replacingOccurrences(of: k, with: v) }
            return s
        }
        title = fill(title)
        body = body.map(fill)
        if let i = mine(for: p) { body.append(mines[i].owned ? "Owned by you." : "Not owned by anyone.") }
        if p.type == "decorative", body.isEmpty { body = [] }
        return (title, body)
    }

    /// What a right click on bare ground shows: the road there, else the terrain, with the
    /// strings table's description (movement cost per tile).
    public func describe(cellX x: Int, cellY y: Int) -> (title: String, body: [String])? {
        guard x >= 0, x < map.size, y >= 0, y < map.size, let c = map.cells[level][x * map.size + y], let t = tables else { return nil }
        let road = passability.roadType[x * map.size + y]
        if road > 0, let r = t.roadText(road) { return (r.name, r.description.isEmpty ? [] : [r.description]) }
        guard let tt = t.terrainText(type: c.type, variant: c.variant) else { return nil }
        return (tt.name, tt.description.isEmpty ? [] : [tt.description])
    }

    /// A hero's combat numbers as the hero screen shows them (the quick-combat formulas).
    public func heroStats(_ h: Hero) -> (attack: Int, defense: Int, damage: String, hitPoints: Int, speed: Int, move: Int, ranged: Int, shots: Int, spellPoints: Int) {
        let c = heroCombatant(h)
        // spell points: 10, and 10 per level of Healing, Enchantment, Occultism, Conjuration and Herbalism (0x729ff0)
        let sp = maxSpellPoints(h)
        return (c.attack, c.defense, "\(c.damageLow)-\(c.damageHigh)", c.hitPoints, c.speed, Int(h.maxMovement), c.rangedAttack ?? c.attack, c.shots, sp)
    }

    /// What a right click on a hero shows.
    public func describe(hero h: Hero) -> (title: String, body: [String]) {
        var body = ["Level \(h.level) " + (RuleTables.classes[h.alignment]?.might.capitalized ?? "Hero"), "Movement \(Int(h.movement.rounded()))/\(Int(h.maxMovement)), Experience \(h.experience)"]
        for s in h.army {
            let c = tables?.creature(s.creature)
            body.append("\(s.count) \(s.count == 1 ? (c?.name ?? s.creature) : (c?.plural ?? s.creature))")
        }
        return (h.name, body)
    }

    /// Daily gold of a town (0x89a2b0): its hall, and 3000 more with the grail built (building 11).
    public func hallIncome(_ t: Town) -> Int {
        (t.buildings.contains("city hall") ? 1000 : t.buildings.contains("town hall") ? 750 : 500) + (t.buildings.contains("grail") ? 3000 : 0)
    }

    /// Can the town build this now? One building per day; halls and walls in order; mage guilds in order.
    public func canBuild(_ b: RuleTables.BuildingDef, in t: Town) -> Bool {
        guard let id = buildingId(t.alignment, b.keyword) else { return false }
        return buildState(t, id) == 6
    }

    public func build(_ b: RuleTables.BuildingDef, in i: Int) {
        guard canBuild(b, in: towns[i]) else { return }
        for (r, v) in b.cost { resources[r, default: 0] -= v }
        towns[i].buildings.insert(b.keyword)
        towns[i].builtToday = true
        if let c = b.creature, let def = tables?.creature(c) { dwellingBuilt(i, c, def) }
        sounds.append("miscellaneous.town_build")
        log.append("built \(b.name) in \(towns[i].name)")
    }

    /// Recruit from a town's dwelling into the hero's army: as many as available and affordable.
    public func recruit(_ creature: String, in i: Int, to hero: Hero) {
        guard let c = tables?.creature(creature) else { return }
        let n = min(towns[i].available[creature, default: 0], c.gold > 0 ? resources["Gold", default: 0] / c.gold : 0)
        if n <= 0 { log.append("no \(c.plural) to recruit / not enough gold"); return }
        guard add(c.keyword, n, to: hero) else { log.append("no room in the army for \(c.plural)"); return }
        towns[i].available[creature, default: 0] -= n
        resources["Gold", default: 0] -= n * c.gold
        log.append("recruited \(n) \(n == 1 ? c.name : c.plural) for \(n * c.gold) gold")
    }

    /// The game's random numbers for rules ported from the exe.
    public var random = H4Random()
    /// This month's creature (game +0x650), next month's (+0x3a0, drawn a month ahead) and the
    /// places stacks may come back to (+0x678) (Months.swift, re/month_events_spec.md).
    public var monthCreature = "peasant", nextMonthCreature = "peasant"
    public var monthSpawns: [MonthSpawnRecord] = []
    /// A hero as a fighter: its level and skills, what objects gave it (attack, defense, speed:
    /// the bonus array, shown 1:1), and until the next battle the fountains' +20% damage (effect
    /// 0x99), +2 speed (0x92) and more hit points (0x39).
    public func heroCombatant(_ h: Hero) -> Combatant {
        var c = Combatant(hero: h.name, level: h.level, skills: h.skills)
        c.mageHero = h.isMageClass
        c.attack += h.attackBonus; c.rangedAttack = c.rangedAttack.map { $0 + h.attackBonus }
        c.defense += h.defenseBonus
        c.speed = max(1, c.speed + h.speedBonus + (h.fountainEffects.contains("speed") ? 2 : 0))
        if h.fountainEffects.contains("strength") { c.damageLow += c.damageLow / 5; c.damageHigh += c.damageHigh / 5 }
        if h.fountainEffects.contains("vigor") { c.hitPoints += c.hitPoints / 5 }
        // worn artifacts (tenths of shown points for attack and defense; HP in percent)
        var hpPct = 0, resist = [0, 30, 50, 70, 80, 100][min(5, h.skill("resistance"))]
        for e in h.artifactEffects where e.target == 0 || e.target == 5 {
            switch e.type {
            case 0x37:
                if e.melee { c.attack += e.amount / 10 }
                if e.ranged { c.rangedAttack = (c.rangedAttack ?? c.attack) + e.amount / 10 }
            case 0x0a: c.defense += e.amount / 10
            case 0x10: hpPct += e.amount
            case 0x09:
                let extra = e.amount + e.perLevel * h.level / max(1, e.divisor)
                c.damageLow += extra; c.damageHigh += extra
            case 0x2a: c.speed = max(1, c.speed + e.amount)
            case 0x17: resist += (100 - resist) * e.amount / 100
            case 0x38:
                c.abilities.insert(e.ability)
                if e.ability == "ranged" { c.shooter = true; if c.shots == 0 { c.shots = 12 } }
            case 0x2b: if e.spell >= 0 { c.effects.insert(e.spell) }
            case 0x3a: if e.spell >= 0 { c.castAtStart.append((e.spell, e.amount)) }
            case 0x31: if e.spell >= 0 { c.spellsOnHit.append((e.spell, e.melee, e.ranged)) }
            default: break
            }
        }
        c.hitPoints = c.hitPoints * (100 + hpPct) / 100
        c.magicResistance = min(100, resist)
        return c
    }

    /// Experience for an army: each of its heroes gains it, learning a skill per level reached.
    public func giveExperience(_ n: Int, to hero: Hero) {
        share(n, among: hero.members)   // by level + 2 (0x641310)
    }

    /// The player's heroes still to take levels: each level is a choice in the level-up dialog
    /// (layers.dialog.choose_skill), the offer made by Hero.levelUpOffer (heroes4.exe 0x72bca0's
    /// interactive path); a level with nothing to offer is taken at once. Each dialog opening plays
    /// dialogue.level_up (so once per level, per hero); choosing a skill plays nothing of its own.
    public var levelUpQueue: [Hero] = []
    /// The level-up waiting for the player's choice.
    public var levelUp: (hero: Hero, offer: [(skill: Int, level: Int)])?
    public func nextLevelUp() {
        guard levelUp == nil else { return }
        while let h = levelUpQueue.first {
            guard h.level < min(70, Hero.level(for: h.experience)) else { levelUpQueue.removeFirst(); continue }
            let offer = h.levelUpOffer(weights: tables?.skillWeights[h.classKeyword] ?? [:], random: &random)
            if offer.isEmpty { h.level += 1; continue }
            levelUp = (h, offer)
            dialogueSound(5)   // dialogue.level_up: t_skill_choice_dialog's constructor plays it (0x84e869/0x84e893), every dialog, music left on
            return
        }
    }
    /// The class a choice would make the hero (for the dialog's "will become a level ..." line).
    public func classAfter(_ h: Hero, choosing e: (skill: Int, level: Int)) -> Int {
        let saved = (h.skills, h.heroClass)
        h.learn(e.skill, level: e.level); h.reconsiderClass()
        let c = h.heroClass
        h.skills = saved.0; h.heroClass = saved.1
        return c
    }
    /// The player picked offer k: the level is gained, the skill learned, the class reconsidered.
    public func chooseSkill(_ k: Int) {
        guard let lu = levelUp, lu.offer.indices.contains(k) else { return }
        let h = lu.hero, e = lu.offer[k]
        h.level += 1
        h.learn(e.skill, level: e.level)
        h.grantSchoolSpells(random: &random)
        h.reconsiderClass()
        let k2 = RuleTables.skillIds[e.skill], lv = RuleTables.skillLevelNames[e.level]
        log.append("\(h.name) reaches level \(h.level): \(tables?.skillTexts["\(k2)_\(lv)"]?.name ?? k2)")
        levelUp = nil
        nextLevelUp()
    }

    /// The hero's army as combatants, its heroes first.
    func combatants(of hero: Hero) -> [Combatant] {
        var out = hero.members.map { heroCombatant($0) }
        for s in hero.army { if let c = tables?.creature(s.creature) { out.append(Combatant(creature: c, count: s.count)) } }
        return out
    }
    /// The army after a quick battle of `fought` (combatants(of: hero), in its order): the living
    /// stacks, each with its member's adventure spells as a battle leaves them -- the combat ones
    /// went as it started (0x5eb835), Guardian Angel stays (the quick rules play no spells). The
    /// heroes' own are left so too.
    func quickSurvivors(of hero: Hero, _ fought: [Combatant]) -> [Hero.Stack] {
        func kept(_ e: Set<Int>) -> Set<Int> { e.filter { $0 == 53 || $0 >= RuleTables.spells.count || !RuleTables.spells[$0].has("Cmb") } }
        for hh in hero.members { hh.adventureEffects = kept(hh.adventureEffects) }
        let stacks = hero.army.filter { tables?.creature($0.creature) != nil }
        return zip(fought.dropFirst(hero.members.count), stacks).filter { $0.0.alive }.map { c, s in Hero.Stack(creature: s.creature, count: c.count, adventureEffects: kept(s.adventureEffects)) }
    }

    /// A battle waiting for the combat screen: the hero, the monster and its map object.
    public var pendingBattle: (hero: Hero, monster: Int, placed: MapScene.Placed)?
    /// A loaded combat save waiting for the combat screen to start its battle and lay this over it.
    public var resumeCombat: SaveGame.SavedCombat? = nil
    /// Use the quick-combat rules instead of the combat screen: the player's Quick Combat option
    /// ([0xac117b], 0x7c9100), the computer's turns, tests and --walk snapshots.
    public var quickCombatOnly = false
    /// A screen that shows a quick battle's results dialog (0x848770 for a local human side): the
    /// player's own quick battles wait for it as battles (pendingBattleQuick) instead of being
    /// settled out of sight; off for tests.
    public var quickCombatDialog = false
    /// The waiting battle is to be fought by the quick rules (its results dialog only).
    public var pendingBattleQuick = false
    /// The quick rules' seed for a battle of this army.
    public func quickSeed(_ h: Hero) -> Int { day * 131 + h.x * 17 + h.y }

    /// Fight a wandering monster stack next to the hero: hand it to the combat screen, or
    /// resolve it at once with the quick-combat rules.
    func fight(hero: Hero, monsterAt i: Int, _ p: MapScene.Placed) {
        guard tables?.creature(monsters[i].creature) != nil else { return }
        hero.target = nil
        if offerJoin(hero: hero, monsterAt: i, p) { return }     // Charm / Diplomacy sway some of it (0x521780)
        if offerFlight(hero: hero, monsterAt: i, p) { return }   // a weak wandering stack turns to flee (0x52272c)
        startBattle(hero: hero, monsterAt: i, p, quick: quickCombatOnly)
    }
    /// A wandering stack's question (t_dialog_enemy_runs, re/neutral_encounter_spec.md): the
    /// hero, the stack and its map object, waiting for resolveFlee.
    public var pendingFlee: (hero: Hero, monster: Int, placed: MapScene.Placed)?
    /// A Charm / Diplomacy offer waiting for resolveJoin.
    public var pendingJoin: JoinOffer?

    /// The battle itself (0x80a080): the combat screen, or the quick-combat rules.
    func startBattle(hero: Hero, monsterAt i: Int, _ p: MapScene.Placed, quick: Bool) {
        guard let t = tables, let c = t.creature(monsters[i].creature) else { return }
        if !quick || (quickCombatDialog && acting == nil && heroes.contains(where: { $0 === hero })) {
            pendingBattle = (hero, i, p); pendingBattleQuick = quick; return
        }
        let result = QuickCombat.fight(attackers: combatants(of: hero), defenders: [Combatant(creature: c, count: monsters[i].count)],
                                       seed: quickSeed(hero))
        if ProcessInfo.processInfo.environment["H4DEBUG"] != nil { for l in result.log.prefix(12) { print("  " + l) } }
        let survivors = quickSurvivors(of: hero, result.attackers)
        finishBattle(hero: hero, monsterAt: i, p, won: result.attackerWon, army: survivors, monstersLeft: result.defenders.first?.count ?? 0, experience: result.experience, rounds: result.rounds)
    }

    /// Apply a battle's outcome to the map: the army's survivors, the monster removed or
    /// thinned, experience, a beaten hero sent home.
    public func finishBattle(hero: Hero, monsterAt i: Int, _ p: MapScene.Placed, won: Bool, army: [Hero.Stack], monstersLeft: Int, experience: Int, rounds: Int) {
        guard let t = tables, i < monsters.count, let c = t.creature(monsters[i].creature) else { return }
        clearBattleEffects(hero)
        if won {   // the score's battle counters (0x809d0c), the armies as they started
            let m = monsters[i]
            let foe = ([(m.creature, m.count)] + m.extra.map { ($0.creature, $0.count) }).reduce(0) { $0 + (t.creature($1.0)?.experience ?? 0) * $1.1 }
            recordBattleWin(colour: map.humanColour, winnerValue: armyValue(hero), loserValue: foe)
        }
        hero.army = army
        refreshMovement(hero)
        var waits = false
        if monsters[i].bank == "script", let sb = scriptBattle {   // a script's fight: its win or lose action
            monsters.remove(at: i)
            scriptBattle = nil
            if won { giveExperience(experience, to: hero) }
            else { hero.x = hero.home.x; hero.y = hero.home.y; hero.movement = 0; hero.path = []; hero.plan = [] }
            var r = false
            if let a = won ? sb.win : sb.lose { exec(a, sb.context, &r) }
            hero.target = nil; pendingBattle = nil
            return
        }
        if let d = guardedDwelling(monsters[i]) {   // a dwelling's guards: beaten, it is flagged and offers (0x43d8a0)
            monsters.remove(at: i)
            if won { giveExperience(experience, to: hero); dwellings[d].guards = 0; dwellingRecruitFlow(hero: hero, d, p) }
            else {
                dwellings[d].guards = max(1, monstersLeft)
                hero.x = hero.home.x; hero.y = hero.home.y; hero.movement = 0; hero.path = []; hero.plan = []
            }
        } else if let key = monsters[i].bank, key.hasPrefix(GameState.minePrefix), let k = Int(key.dropFirst(GameState.minePrefix.count)) {
            monsters.remove(at: i)   // a mine's guards (0x79cdf0): claimed with `defeat`, or what is left holds it
            if won { giveExperience(experience, to: hero) }
            else { hero.x = hero.home.x; hero.y = hero.home.y; hero.movement = 0; hero.path = []; hero.plan = [] }
            mineBattleOver(hero, k, p, won: won, leadLeft: monstersLeft)
        } else if let key = monsters[i].bank, key.hasPrefix(GameState.garrisonPrefix) {   // a garrison: taken, or it holds
            let real = String(key.dropFirst(GameState.garrisonPrefix.count))
            if won { giveExperience(experience, to: hero); takeGarrison(real) }
            else {
                garrisonHeld(real, leadLeft: monstersLeft)
                hero.x = hero.home.x; hero.y = hero.home.y; hero.movement = 0; hero.path = []; hero.plan = []
            }
            monsters.remove(at: i)
        } else if let key = monsters[i].bank {   // a creature bank: the object stays
            if won { giveExperience(experience, to: hero); bankDefeated(hero, p, key: key) }
            else {
                objectStates[key]?.guardCounts[0] = max(1, monstersLeft)
                hero.x = hero.home.x; hero.y = hero.home.y; hero.movement = 0; hero.path = []; hero.plan = []
            }
            monsters.remove(at: i)
        } else if won {
            giveExperience(experience, to: hero)
            // a placed army's stacks carried artifacts: the spoils (0x7fde50 on the beaten army)
            waits = awardSpoils(monsters[i].artifacts, to: hero, human: true, heroBattle: false)
            rememberMonthSpawn(monsters[i])   // a beaten neutral stack's place (0x522f3a)
            scene.remove(p)
            passability.free(p.cellX, p.cellY)
            monsters.remove(at: i)
            log.append("Victory over \(c.plural) after \(rounds) rounds: +\(experience) experience (level \(hero.level))")
        } else {
            monsters[i].count = max(1, monstersLeft)
            hero.x = hero.home.x; hero.y = hero.home.y; hero.movement = 0; hero.path = []; hero.plan = []
            log.append("Defeated by \(c.plural) after \(rounds) rounds; \(hero.name) limps home")
        }
        if !won && hero.heroless { heroes.removeAll { $0 === hero } }   // a beaten army without a hero is gone
        hero.target = nil
        pendingBattle = nil
        if waits { return }   // the post-battle step follows the spoils dialog (closeBooty)
        afterStackBattle()
    }
    func afterStackBattle() {
        runContinuous()
        checkScenario()
    }

    /// Where a hero retreats to: the player's nearest town (none: the hero cannot retreat,
    /// "no_town_after_retreat.combat").
    public func retreatTown(for hero: Hero) -> Int? {
        return towns.indices.filter { towns[$0].owned }.min { a, b in
            let da = (towns[a].x - hero.x) * (towns[a].x - hero.x) + (towns[a].y - hero.y) * (towns[a].y - hero.y)
            let db = (towns[b].x - hero.x) * (towns[b].x - hero.x) + (towns[b].y - hero.y) * (towns[b].y - hero.y)
            return da < db
        }
    }
    /// The hero left the battle ("wish_to_retreat.combat": all the troops are lost) and stands
    /// at the gate of the town; the monsters keep what they lost.
    public func retreat(hero: Hero, monsterAt i: Int, monstersLeft: Int, to town: Int) {
        hero.army = []
        if i < monsters.count, let d = guardedDwelling(monsters[i]) { dwellings[d].guards = max(1, monstersLeft); monsters.remove(at: i) }
        else if i < monsters.count, let key = monsters[i].bank { objectStates[key]?.guardCounts[0] = max(1, monstersLeft); monsters.remove(at: i) }
        else if i < monsters.count { monsters[i].count = max(1, monstersLeft) }
        if let p = scene.placed.first(where: { self.town(for: $0) == town }) {
            let gate = gateCells(p).first { passability.isFree($0.0, $0.1) } ?? gateCells(p)[0]
            hero.x = gate.0; hero.y = gate.1
        }
        hero.movement = 0; hero.path = []; hero.plan = []; hero.target = nil
        refreshMovement(hero)
        pendingBattle = nil
        log.append("\(hero.name) retreats to \(towns[town].name)")
        runContinuous()
        checkScenario()
    }

    /// Give a hero the usual starting army: the two cheapest level-1 creatures of his alignment,
    /// half a week's growth each.
    public func giveStartingArmy(_ hero: Hero) {
        guard let t = tables else { return }
        let l1 = t.creatures.filter { $0.level == 1 && $0.alignment == hero.alignment }.sorted { $0.gold < $1.gold }
        hero.army = l1.prefix(2).map { Hero.Stack(creature: $0.keyword, count: max(1, $0.growth / 2)) }
        hero.maxMovement = armyMovement(hero); hero.movement = hero.maxMovement
    }

    /// Add creatures to a hero's army, merging with a stack of the same kind.
    public func add(_ creature: String, _ count: Int, to hero: Hero) -> Bool {
        if let i = hero.army.firstIndex(where: { $0.creature == creature }) { hero.army[i].count += count; return true }
        guard hero.army.count < Hero.armySlots - 1 else { return false }
        hero.army.append(Hero.Stack(creature: creature, count: count))
        refreshMovement(hero)
        return true
    }

    /// Register the towns and mines on the map (names from the rule tables).
    public func registerObjects(townFactions: [String: String]) {
        let playing = level
        var townIndex = 0
        for l in scenes.indices {
            level = l
            let counts = (towns.count, mines.count, monsters.count, dwellings.count)
            registerObjects(townFactions: townFactions, townIndex: &townIndex)
            for i in counts.0..<towns.count { towns[i].z = l }
            for i in counts.1..<mines.count { mines[i].z = l }
            for i in counts.2..<monsters.count { monsters[i].z = l }
            for i in counts.3..<dwellings.count { dwellings[i].z = l }
        }
        level = playing
    }
    /// The towns, mines, monsters and dwellings of the current level.
    private func registerObjects(townFactions: [String: String], townIndex: inout Int) {
        for p in scene.placed {
            if p.category == "castle" {
                let faction = townFactions[p.name] ?? "life"
                let list = tables?.names["\(faction.prefix(1).uppercased() + faction.dropFirst())_Town"] ?? []
                let custom = map.objects.first { ($0.type == "town" || $0.type == "random_town") && $0.x == p.cellX && $0.y == p.cellY && $0.level == level }?.customName
                let name = custom ?? (list.isEmpty ? "Town" : list[(p.cellX * 7 + p.cellY * 13 + townIndex) % list.count])
                var town = Town(x: p.cellX, y: p.cellY, name: name, alignment: faction, owned: false)
                let record = map.objects.first { ($0.type == "town" || $0.type == "random_town") && $0.x == p.cellX && $0.y == p.cellY && $0.level == level }
                let settings = record?.town
                let ids = RuleTables.buildingIds[faction] ?? [:]
                if let built = settings?.built {
                    town.buildings = RuleTables.buildings(built, alignment: faction)
                } else {
                    // heroes4.exe 0x89a8bb: with a fort the first two dwellings (and mage guild 1 in an owned
                    // town that has guilds), without one a single dwelling; an owned town has a tavern
                    let owned = settings?.owner != nil
                    let last = GameState.shortName(p.name).lowercased()
                    let fort = settings?.hasFort ?? ["fort", "citadel", "castle"].contains(last)
                    var b: Set<Int> = []
                    if fort { b.formUnion([3, 12, 13]); if owned && faction != "might" { b.insert(20) } }
                    else { b.insert(12 + (p.cellX + p.cellY) % 2) }
                    if owned { b.insert(9) }
                    town.buildings = Set(b.compactMap { ids[$0] })
                    // walls beyond the fort follow the sprite ("castle.Haven.Citadel R" -> citadel)
                    if last == "citadel" || last == "castle" { town.buildings.formUnion(["fort", "citadel"]) }
                    if last == "castle" { town.buildings.insert("castle") }
                }
                town.buildings.formUnion(["village hall", "prison"])   // always (0x89a97b)
                town.owner = settings?.owner
                town.owned = settings?.owner == map.humanColour
                // the garrison the editor set (a count of 0: the creature's level budget, as for placed armies)
                if let g = settings?.garrison, let t = tables {
                    var rng = GameRandom(seed: p.cellX * 4481 + p.cellY * 7907)
                    for case let (id, n)? in g where id < RuleTables.creatureIds.count {
                        guard let c = t.creature(RuleTables.creatureIds[id]) else { continue }
                        var count = n
                        if count <= 0 {
                            let base = Double(GameState.monsterBudget[min(4, max(1, c.level))])
                            count = max(1, (rng.next() % (Int(base * 0.4) + 1) + Int(base * 0.8)) / max(1, c.experience))
                        }
                        town.garrison.append(Hero.Stack(creature: c.keyword, count: count))
                    }
                }
                town.allowed = settings?.allowed.map { RuleTables.buildings($0, alignment: faction) }
                // the garrison's heroes the editor placed
                for mh in settings?.garrisonHeroes ?? [] {
                    let h = Hero.fromMap(mh, alignment: faction, x: p.cellX, y: p.cellY, tables: tables, random: &random)
                    h.owner = settings?.owner ?? h.owner; h.z = level
                    town.garrisonHeroes.append(h)
                }
                if let t = tables {
                    for b in t.buildings(for: faction) where town.buildings.contains(b.keyword) {
                        if let c = b.creature, let def = t.creature(c) { town.available[c] = def.growth }
                    }
                }
                if ProcessInfo.processInfo.environment["H4DEBUG"] != nil {
                    print("town \(name) (\(faction)) owner \(settings?.owner.map(String.init) ?? "none"): \(town.buildings.sorted()) allowed \(town.allowed.map { "\($0.count)" } ?? "all")")
                }
                // the town screen's landscape follows the terrain most of the footprint stands on
                var counts: [UInt8: Int] = [:]
                for i in 0..<p.sprite.footprint.w { for j in 0..<p.sprite.footprint.h {
                    if let c = map.cells[level][(p.cellX + i) * map.size + p.cellY + j] { counts[c.type, default: 0] += 1 }
                } }
                town.terrain = counts.max { $0.value < $1.value }?.key ?? 1
                towns.append(town)
                townIndex += 1
            } else if p.category == "mine" {
                let short = p.name.replacingOccurrences(of: "adv_object.mine.", with: "").replacingOccurrences(of: ".h4d", with: "").replacingOccurrences(of: " R", with: "")
                if let (res, amount) = RuleTables.mineIncome[short] {
                    // a mine the map gives a player (its record's owner byte)
                    let rec = map.objects.first { $0.type == "mine" && $0.x == p.cellX && $0.y == p.cellY && $0.level == level }
                    var mine = Mine(x: p.cellX, y: p.cellY, name: p.name, resource: res, amount: amount, owned: rec?.owner == map.humanColour, owner: rec?.owner)
                    for case let (id, n)? in rec?.army ?? [] where n > 0 && id < RuleTables.creatureIds.count {
                        mine.guards.append(Hero.Stack(creature: RuleTables.creatureIds[id], count: n))
                    }
                    mines.append(mine)
                }
            } else if p.category == "Random creatures", let t = tables, p.name.hasPrefix("actor_sequence.") {
                // "actor_sequence.<creature>.wait.<facing>.h4d" -> the creature; the stack size follows its level
                let parts = p.name.dropFirst("actor_sequence.".count).split(separator: ".")
                if let kw = parts.first, let c = t.creature(String(kw)) {
                    let record = map.objects.first { $0.type == "random_monster" && $0.x == p.cellX && $0.y == p.cellY && $0.level == level }
                    var rng = GameRandom(seed: p.cellX * 7919 + p.cellY * 104729 + level * 1299709)
                    let water = map.cells[level][p.cellX * map.size + p.cellY]?.type == 0
                    let army = monsterArmy(c, level: RandomResolver.level(p.subtype), range: record?.monsterRange, water: water, rng: &rng)
                    monsters.append(Monster(x: p.cellX, y: p.cellY, name: p.name, creature: c.keyword, count: army.count, extra: army.escort.map { [$0] } ?? []))
                    let count = army.count
                    passability.block(p.cellX, p.cellY); passability.openTrigger(p.cellX, p.cellY, object: Int.max)
                    if ProcessInfo.processInfo.environment["H4DEBUG"] != nil { print("monster: \(count) \(c.plural) at (\(p.cellX),\(p.cellY)) escort: \(army.escort.map { "\($0.count) \($0.creature)" } ?? "none")") }
                }
            } else if p.type == "army", let t = tables,
                      let record = map.objects.first(where: { $0.type == "army" && $0.x == p.cellX && $0.y == p.cellY && $0.level == level }) {
                // a placed army (t_army): its stacks; a count of 0 is the game's random size for the
                // creature's level (0x63e1d7: 0.8-1.2 x the level budget / experience, at least 1)
                var rng = GameRandom(seed: p.cellX * 6151 + p.cellY * 92821 + level * 3079)
                var stacks: [(creature: String, count: Int)] = []
                for case let (id, n)? in record.army ?? [] where id < RuleTables.creatureIds.count {
                    guard let c = t.creature(RuleTables.creatureIds[id]) else { continue }
                    var count = n
                    if count <= 0 {
                        let base = Double(GameState.monsterBudget[min(4, max(1, c.level))])
                        let lo = Int(base * 0.8), hi = Int(base * 1.2)
                        count = max(1, (rng.next() % (hi - lo + 1) + lo) / max(1, c.experience))
                    }
                    stacks.append((c.keyword, count))
                }
                // the one shown on the map leads (the highest level, as the resolver drew it)
                let shown = stacks.max { (t.creature($0.creature)?.level ?? 0) < (t.creature($1.creature)?.level ?? 0) }
                if let lead = shown, let k = stacks.firstIndex(where: { $0.creature == lead.creature }) {
                    var rest = stacks; rest.remove(at: k)
                    var m = Monster(x: p.cellX, y: p.cellY, name: p.name, creature: lead.creature, count: lead.count, extra: rest)
                    m.artifacts = record.armyArtifacts
                    monsters.append(m)
                    passability.block(p.cellX, p.cellY); passability.openTrigger(p.cellX, p.cellY, object: Int.max)
                    if ProcessInfo.processInfo.environment["H4DEBUG"] != nil { print("army: \(stacks) at (\(p.cellX),\(p.cellY))") }
                }
            } else if p.category == "creature generators", let t = tables {
                var short = p.name.replacingOccurrences(of: "adv_object.creature generators.", with: "").replacingOccurrences(of: ".h4d", with: "").lowercased()
                if short.hasSuffix(" r") { short.removeLast(2) }
                if let kw = t.dwellingCreature[short], let c = t.creature(kw) {
                    var dw = Dwelling(x: p.cellX, y: p.cellY, name: p.name, creature: c.keyword, available: c.growth)
                    dw.owner = map.objects.first { $0.type == "creature_dwelling" && $0.x == p.cellX && $0.y == p.cellY && $0.level == level }?.owner
                    dw.owned = dw.owner != nil && dw.owner == map.humanColour
                    if dw.owner == nil { dw.guards = GameState.dwellingGuards(c) }   // 0x43c88c
                    dwellings.append(dw)
                }
            }
        }
    }

    /// Use an object the hero stands next to.
    func interact(hero: Hero, _ p: MapScene.Placed) {
        if isPickup(p) { take(hero: hero, p); return }
        if visitObject(hero: hero, p) { return }
        if let i = monster(for: p) { armyReached(hero, monster: i); fight(hero: hero, monsterAt: i, p); return }
        if let i = town(for: p) {
            // another side's town (0x896480): its garrison -- heroes or creatures (0x63fcb0) --
            // defends it in a siege; an empty one is taken (0x896830)
            let foreign = townOwner(towns[i]) != actingColour
            if foreign, townGarrisoned(i) {
                runTownEvent(i, slot: 0, hero: hero)                            // "attacked"
                pendingSiege = (hero, i)
                hero.target = nil
                return
            }
            if foreign {
                let previous = towns[i].owner, lost = towns[i].owned
                towns[i].owner = actingColour; towns[i].owned = actingColour == map.humanColour
                if towns[i].owned { log.append("\(towns[i].name) is yours") }
                if lost, !towns[i].owned { log.append(text("town_lost_town.misc", "The enemy has taken the town of %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name)) }
                caravansAtCapture(town: i, newOwner: actingColour)
                runTownEvent(i, slot: 1, previousOwner: previous, hero: hero)   // "captured"
                freePrisonersAtCapture(i)
                checkScenario()
            } else {
                runTownEvent(i, slot: 3, hero: hero)                            // "visited"
            }
            learnFromGuild(hero, town: i)
            enteredTown = i; townVisitor = (i, hero)
            hero.target = nil
            return
        }
        if let i = mine(for: p) { visitMine(hero, i, p) }
        if let i = dwelling(for: p) { visitDwelling(hero: hero, i, p) }
    }

    static func adjacent(_ a: (Int, Int), _ b: (Int, Int)) -> Bool { max(abs(a.0 - b.0), abs(a.1 - b.1)) == 1 }

    /// Is the cell next to any cell of the object's footprint?
    /// Next to an object to use it: straight beside one of its cells (0x4fe990: objects are visited
    /// by an orthogonal step; armies and wandering stacks may be met diagonally too).
    func nextTo(_ c: (Int, Int), _ p: MapScene.Placed) -> Bool {
        let diagonalOK = monster(for: p) != nil
        for i in 0..<p.sprite.footprint.w { for j in 0..<p.sprite.footprint.h {
            let dx = abs(c.0 - p.cellX - i), dy = abs(c.1 - p.cellY - j)
            if diagonalOK ? max(dx, dy) == 1 : dx + dy == 1 { return true }
        } }
        return false
    }

    /// The three cells in front of a town's gate, the middle one first. The gate is in the
    /// middle of the lower-right wall of a right-facing (" R") town, of the lower-left wall
    /// otherwise; a hero enters the town from these cells only.
    public func gateCells(_ p: MapScene.Placed) -> [(Int, Int)] {
        let w = p.sprite.footprint.w, h = p.sprite.footprint.h
        if p.name.lowercased().hasSuffix(" r.h4d") {
            let mid = w / 2
            return [(p.cellX + mid, p.cellY + h), (p.cellX + mid - 1, p.cellY + h), (p.cellX + mid + 1, p.cellY + h)]
        }
        let mid = h / 2
        return [(p.cellX + w, p.cellY + mid), (p.cellX + w, p.cellY + mid - 1), (p.cellX + w, p.cellY + mid + 1)]
    }

    /// The object's trigger cells: the cells of its footprint a route may end on (entered
    /// across one of the model's entry edges, Pathing.swift); empty for models without them.
    public func entryCells(_ p: MapScene.Placed) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        for j in 0..<p.sprite.footprint.h { for i in 0..<p.sprite.footprint.w where passability.isTrigger(p.cellX + i, p.cellY + j) {
            out.append((p.cellX + i, p.cellY + j))
        } }
        return out
    }

    /// Can a hero standing on the cell use the object? When one step from there enters it
    /// through an entry edge (0x4d7300: a town by its gate, a mine by its door, a pile or a
    /// stack from any side, diagonally too when either edge facing the hero is open); models
    /// without entry edges from any neighbouring cell.
    func canUse(from c: (Int, Int), _ p: MapScene.Placed) -> Bool {
        let cells = entryCells(p)
        if cells.isEmpty { return town(for: p) != nil ? gateCells(p).contains { $0 == c } : nextTo(c, p) }
        return cells.contains { GameState.adjacent(c, $0) && passability.enters(from: c.0, c.1, to: $0.0, $0.1) }
    }

    /// Is the cell free to stand on: passable on the army's medium (open water for a ship) and no other hero on it?
    func isVacant(_ c: (Int, Int), for hero: Hero) -> Bool {
        (hero.boat != nil ? passability.isFreeWater(c.0, c.1) : passability.isFree(c.0, c.1)) && !heroes.contains { $0 !== hero && $0.z == level && standingCell($0) == c }
    }

    /// Click on a visitable object (heroes4.exe 0x4f5c80, adventure_guards_spec §6): the first
    /// click plans the route into it (shown by the arrows), a click on the object the route
    /// already leads to walks it and the object is used from the cell before it -- an object next
    /// to the hero too, its route being the one step into it. A click while walking only stops.
    /// A town is entered through the middle gate cell; when that is taken, through the nearer of
    /// the other two.
    public func click(hero: Hero, pickup p: MapScene.Placed) {
        if hero.isWalking { stopWalk(hero); return }
        preparePlanner(for: hero)
        let from = standingCell(hero)
        let isTown = town(for: p) != nil
        var candidates: [(Int, Int)] = []
        if isTown {
            let gate = gateCells(p)
            candidates = isVacant(gate[0], for: hero) ? [gate[0]] : Array(gate.dropFirst())
        } else {
            let fw = p.sprite.footprint.w, fh = p.sprite.footprint.h
            let corners = monster(for: p) != nil   // (only stacks are met across a corner)
            for dx in -1...fw { for dy in -1...fh where (dx == -1 || dy == -1 || dx == fw || dy == fh) && (corners || !((dx == -1 || dx == fw) && (dy == -1 || dy == fh))) { candidates.append((p.cellX + dx, p.cellY + dy)) } }
        }
        let cells = entryCells(p)
        if let t = hero.target, t.x == p.cellX, t.y == p.cellY {   // the destination the route has: go
            if !hero.plan.isEmpty { hero.path = hero.plan; hero.plan = []; hero.progress = 0; return }
            if cells.isEmpty ? candidates.contains(where: { $0 == from }) && canUse(from: from, p) : canUse(from: from, p) {
                face(hero, toward: entryCell(of: p, for: hero))   // an empty walk list still ends facing it (0x544ce0)
                hero.target = nil; hero.targetCell = nil
                interact(hero: hero, p)
                moveEnded(hero)
                return
            }
        }
        if !cells.isEmpty {
            // the exe's route ends on the object's cell, entered through an entry edge (0x4ff180 /
            // 0x4fe990); the hero walks to the cell before it and uses the object from there
            if let r = passability.routeInto(cells, from: from, afloat: hero.boat != nil), let last = r.route.last {
                hero.plan = Array(r.route.dropLast())
                hero.target = (p.cellX, p.cellY, p.name); hero.targetCell = (last.x, last.y)
            } else { hero.plan = []; hero.target = nil; hero.targetCell = nil }   // no way in: no route (0x500160 fails)
            return
        }
        var best: [(x: Int, y: Int)]? = nil
        var bestCost = Float.infinity
        for c in candidates {
            guard isVacant(c, for: hero) else { continue }
            if c == from { best = []; bestCost = 0; continue }
            guard let path = passability.path(from: from, to: c, afloat: hero.boat != nil) else { continue }
            var cost: Float = 0
            var px = from.0, py = from.1
            for s in path { cost += passability.stepCost(from: px, py, to: s.x, s.y); px = s.x; py = s.y }
            if cost < bestCost { bestCost = cost; best = path }
        }
        hero.plan = best ?? []
        hero.target = best == nil ? nil : (p.cellX, p.cellY, p.name)
    }

    func take(hero: Hero, _ p: MapScene.Placed) {
        guard hero.movement >= 1 else { log.append("no movement left to pick up \(p.name)"); return }
        if hasVisit(p) { hero.movement -= 1; visitObject(hero: hero, p); return }
        scene.remove(p)
        passability.free(p.cellX, p.cellY)
        hero.movement -= 1
        hero.target = nil
        // what a pile is worth (rough HoMM IV amounts; the real tables come later)
        let kind = p.name.replacingOccurrences(of: "adv_object.Resources.", with: "").replacingOccurrences(of: ".h4d", with: "")
        func gain(_ r: String, _ n: Int) { resources[r, default: 0] += n; floaters.append(("+\(n) \(r.lowercased())", hero.x, hero.y)) }
        switch kind {
        case "Gold": gain("Gold", 750)
        case "Wood", "Ore": gain(kind, 8)
        case "Mercury", "Sulfur", "Crystal", "Gems": gain(kind, 4)
        case "Treasure Chest":   // the choice comes in a dialog: 1000/1500/2000 gold or 500/1000/1500 experience
            let tier = (p.cellX * 7 + p.cellY * 3) % 3
            chestOffer = (hero, 1000 + tier * 500, 500 + tier * 500)
        case "Campfire": gain("Gold", 500); gain("Wood", 5)
        default: break
        }
        sounds.append("miscellaneous.pick_up.0\((p.cellX + p.cellY) % 6 + 1)")
        log.append("picked up \(p.name) at (\(p.cellX),\(p.cellY))")
    }

    /// Short texts floating up over a cell (resources picked up), for the renderer to show.
    public var floaters: [(text: String, x: Int, y: Int)] = []
    /// A treasure chest waiting for the gold-or-experience choice (the UI resolves it).
    public var chestOffer: (hero: Hero, gold: Int, experience: Int)?
    public func resolveChest(gold: Bool) {
        guard let c = chestOffer else { return }
        if gold { resources["Gold", default: 0] += c.gold }   // (no floating text: 0x8c7260)
        else {   // shared equally by the army's heroes (0x641310 with the equal split)
            let hs = c.hero.members
            for h in hs { giveExperience(c.experience / hs.count, toOnly: h) }
        }
        chestOffer = nil
    }

    /// The first free cell at or around (x, y), searching outward.
    public func freeCell(near x: Int, _ y: Int) -> (Int, Int)? {
        for r in 0..<8 {
            for dx in -r...r {
                for dy in -r...r where max(abs(dx), abs(dy)) == r {
                    if passability.isFree(x + dx, y + dy) { return (x + dx, y + dy) }
                }
            }
        }
        return nil
    }

    /// Where the hero will stand once its current step ends.
    func standingCell(_ hero: Hero) -> (Int, Int) { hero.path.first.map { ($0.x, $0.y) } ?? (hero.x, hero.y) }

    /// Click handling: first click plans a path to the cell, a second click on the same cell walks
    /// it; a click while walking only stops (0x4f5c80).
    public func click(hero: Hero, x: Int, y: Int) {
        if hero.isWalking { stopWalk(hero); return }
        preparePlanner(for: hero)
        // an army reached (0x522560, whatever the media: a land army steps onto a ship's cell,
        // 0x4fee2d, a ship onto an army's land cell, 0x4feb64 -> t_army vtable+0x34 true): the
        // owner's or an ally's (the same team, +0x2b8) opens the army screen, any other a battle
        if let e = enemyAt(x, y) { if team(of: e.owner) == team(of: hero.owner) { meet(e, with: hero) } else { attack(e, with: hero) }; return }
        if let f = heroes.first(where: { $0 !== hero && $0.z == level && standingCell($0) == (x, y) }) { meet(f, with: hero); return }
        hero.attackTarget = nil; hero.tradeTarget = nil
        if hero.boat != nil, let b = boat(at: x, y) { sailToEmptyShip(hero, b); return }   // an empty ship: taken, then met (0x524610)
        if hero.boat != nil {   // at sea: the planner afloat sails over water; a coast cell is the landing
            hero.boardTarget = nil
            let from = standingCell(hero)
            guard let r = passability.path(from: from, to: (x, y), afloat: true) else { return }
            if let last = hero.plan.last, last.x == x, last.y == y, hero.target == nil { hero.path = hero.plan; hero.plan = []; hero.progress = 0 }
            else { hero.plan = r; hero.target = nil; hero.targetCell = nil; hero.planGoal = nil }
            return
        }
        if let b = boat(at: x, y) {   // an empty ship: walk to the shore beside it, then board
            if GameState.adjacent((hero.x, hero.y), (x, y)) { board(hero, b); return }
            var best: [(x: Int, y: Int)]? = nil
            for dx in -1...1 { for dy in -1...1 where (dx != 0 || dy != 0) && isVacant((x + dx, y + dy), for: hero) {
                if let r = passability.path(from: (hero.x, hero.y), to: (x + dx, y + dy)), best == nil || r.count < best!.count { best = r }
            } }
            guard let r = best else { return }
            if hero.boardTarget.map({ $0 == (x, y) }) == true, !hero.plan.isEmpty { hero.path = hero.plan; hero.plan = []; hero.progress = 0 }
            else { hero.plan = r; hero.boardTarget = (x, y) }
            return
        }
        if jumpsLevel != level { refreshJumps(); jumpsLevel = level }
        // a route through a gateway, portal or ferry ends at it (it then asks where to go)
        func plan(from: (Int, Int)) {
            let r = passability.path(from: from, to: (x, y)) ?? []
            let cut = cutAtJump(r, from: from)
            hero.plan = cut.route
            hero.planGoal = (x, y)
            hero.target = cut.via.map { ($0.cellX, $0.cellY, $0.name) }
        }
        if let g = hero.planGoal, g == (x, y), !hero.plan.isEmpty || hero.target != nil {
            if hero.plan.isEmpty, let t = hero.target, let p = scene.placed.first(where: { $0.cellX == t.x && $0.cellY == t.y && $0.name == t.name }), canUse(from: (hero.x, hero.y), p) {
                face(hero, toward: entryCell(of: p, for: hero))
                interact(hero: hero, p); moveEnded(hero); return
            }
            hero.path = hero.plan
            hero.plan = []
            hero.progress = 0
        } else {
            plan(from: (hero.x, hero.y))
        }
    }

    /// Go on along the route kept from before (the panel's "Continue Moving Army").
    public func continueMoving(_ h: Hero) {
        guard !h.isWalking, !h.plan.isEmpty else { return }
        h.path = h.plan; h.plan = []; h.progress = 0
    }

    /// A wandering stack walking up to a hero it fell on (t_enemy_army_attack, 0x5472c0): a mover
    /// for the stack, walking its own route up to the cell before the hero with the prewalk /
    /// walk / postwalk fitting at the other armies' speed (re/adventure_walk_spec.md §6); the
    /// battle starts when it gets there.
    public struct Charge {
        public let monster: Int
        public let hero: Hero
        /// The cells it walks onto, up to the one before the army.
        public let path: [(x: Int, y: Int)]
        var walk: ArmyWalk
        /// Steps finished.
        var walked = 0
        public var facing = "s"
        public var animState = "prewalk", animFrame = 0
    }
    public var charge: Charge?
    /// A player's army walking up to an army it falls on (GuardZones.swift).
    public internal(set) var armyCharge: ArmyCharge?
    func finishCharge() {
        guard let c = charge else { return }
        charge = nil
        guard c.monster < monsters.count, let p = scene.placed.first(where: { monster(for: $0) == c.monster }) else { return }
        var placed = p
        if let end = c.path.last {
            passability.free(monsters[c.monster].x, monsters[c.monster].y)
            monsters[c.monster].x = end.x; monsters[c.monster].y = end.y
            passability.block(end.x, end.y); passability.openTrigger(end.x, end.y, object: Int.max)
            placed = scene.relocate(p, toX: end.x, y: end.y)
            dangerCache = nil; zoneCache = [:]
        }
        // the end of its walk faces the army it steps toward (0x544ce0), then the attack (0x5474d0)
        armyReached(c.hero, monster: c.monster)
        fight(hero: c.hero, monsterAt: c.monster, placed)
    }
    /// Where a charging stack is drawn now (fractional cell), for the renderer.
    public var chargePosition: (monster: Int, x: Float, y: Float)? {
        guard let c = charge, c.monster < monsters.count else { return nil }
        let m = monsters[c.monster]
        let pts = [(x: m.x, y: m.y)] + c.path
        guard c.walked < pts.count - 1 else { let e = pts[pts.count - 1]; return (c.monster, Float(e.x), Float(e.y)) }
        let a = pts[c.walked], b = pts[c.walked + 1], f = c.walk.stepProgress
        return (c.monster, Float(a.x) + Float(b.x - a.x) * f, Float(a.y) + Float(b.y - a.y) * f)
    }
    /// The cell a charging stack is sorted by: like a walking army (Hero.drawCell), the next cell
    /// from half the step on.
    public var chargeDrawCell: (x: Int, y: Int)? {
        guard let c = charge, c.monster < monsters.count else { return nil }
        let m = monsters[c.monster]
        let pts = [(x: m.x, y: m.y)] + c.path
        guard c.walked < pts.count - 1 else { return pts[pts.count - 1] }
        return c.walk.stepProgress >= 0.5 ? pts[c.walked + 1] : pts[c.walked]
    }

    /// An army reached an enemy army (0x522560): the arriving army takes its attack state, the
    /// one reached turns to face it; that frame is drawn once before the battle.
    func armyReached(_ h: Hero, monster i: Int) {
        guard i < monsters.count else { return }
        h.animState = "attack"; h.animFrame = 0
        monsters[i].facing = GameState.facing(from: (monsters[i].x, monsters[i].y), toward: (h.x, h.y))
    }
    func armyReached(_ h: Hero, enemy e: Hero) {
        h.animState = "attack"; h.animFrame = 0
        e.facing = GameState.facing(from: (e.x, e.y), toward: (h.x, h.y))
    }
    /// 0x51ee70 / 0x51edd0: round(atan2(to.y - from.y, from.x - to.x) / 45 degrees) & 7, in the
    /// facing order ne e se s sw w nw n.
    static func facing(from a: (Int, Int), toward b: (Int, Int)) -> String {
        let deg = atan2(Double(b.1 - a.1), Double(a.0 - b.0)) * 180 / Double.pi
        let d = Int((deg + 360 + 22.5) / 45) & 7
        return AdvActor.facings[d]
    }
    /// The end of a walk that enters an object (0x544ce0): the army turns toward it.
    func face(_ h: Hero, toward c: (Int, Int)) {
        guard c != (h.x, h.y) else { return }
        h.facing = Hero.facing(dx: c.0 - h.x, dy: c.1 - h.y)
    }
    /// The cell an object is entered by from where the hero stands (the route's last cell).
    func entryCell(of p: MapScene.Placed, for h: Hero) -> (Int, Int) {
        if let c = h.targetCell, GameState.adjacent((h.x, h.y), (c.x, c.y)) { return (c.x, c.y) }
        var best = (p.cellX, p.cellY), bestD = Int.max
        for i in 0..<p.sprite.footprint.w { for j in 0..<p.sprite.footprint.h {
            let d = max(abs(p.cellX + i - h.x), abs(p.cellY + j - h.y))
            if d < bestD { bestD = d; best = (p.cellX + i, p.cellY + j) }
        } }
        return best
    }

    /// The walk list's animation when a walk starts: the steps the army will take (it stops where
    /// its movement runs out, at sea before the landing step), 32 straight and 48 diagonal.
    func startWalk(_ h: Hero) {
        var left = h.movement, px = h.x, py = h.y
        var steps: [Int] = []
        passability.relief = GameState.terrainRelief(h)
        for c in h.path {
            let cost = passability.stepCost(from: px, py, to: c.x, c.y)
            if left + 0.001 < cost { break }
            if h.boat != nil, !passability.isWater(c.x, c.y) { break }
            left -= cost
            steps.append(ArmyWalk.distance(px, py, c.x, c.y))
            px = c.x; py = c.y
        }
        h.walkAnim = steps.isEmpty ? nil : ArmyWalk(steps: steps, gait: armyGait(h))
        h.animState = steps.isEmpty ? nil : "prewalk"; h.animFrame = 0
        h.progress = 0
    }

    /// Advance walking heroes by dt seconds.
    public func update(dt: Float) {
        if armyCharge != nil { advanceArmyCharge(dt: dt); return }   // an army walking up to another: nothing else moves meanwhile
        if let t = computerTurn { advanceComputerTurn(t, dt: dt); return }   // the computer players' turns (ComputerTurn.swift)
        if var c = charge {   // a stack walking up to a hero: nothing else moves meanwhile
            let g = gait(c.monster < monsters.count ? monsters[c.monster].model : nil)
            c.walked += c.walk.advance(dt, gait: g, percent: GameState.otherArmySpeedPercent)
            if c.monster < monsters.count, c.walked < c.path.count {
                let m = monsters[c.monster], a = c.walked == 0 ? (x: m.x, y: m.y) : c.path[c.walked - 1], b = c.path[c.walked]
                c.facing = Hero.facing(dx: b.x - a.x, dy: b.y - a.y)
            }
            c.animState = c.walk.state; c.animFrame = c.walk.frame(g)
            charge = c
            if c.walk.done { finishCharge() }
            return
        }
        runGuardChecks()
        if charge != nil { return }
        if !adventureBusy { for h in heroes where !h.isWalking && h.animState != nil { h.animState = nil } }   // the attack pose ends with the battle
        for h in heroes where !h.isWalking {
            h.walkChecked = false
            if h.walkAnim != nil { h.walkAnim = nil; if h.animState != "attack" { h.animState = nil }; finishEluded(h) }   // a walk ended elsewhere (a teleport, boarding)
        }
        for h in heroes where h.isWalking && h.z == level {
            if !h.walkChecked {
                // the mover cuts the walk as it starts (0x5439e0, GuardZones.cutWalk)
                h.walkChecked = true; h.walkCut = false
                cutWalk(h)
                if h.path.isEmpty { moveEnded(h); continue }
                startWalk(h)
            }
            let g = armyGait(h)
            if var w = h.walkAnim, !w.done {
                if let next = h.path.first { h.facing = Hero.facing(dx: next.x - h.x, dy: next.y - h.y) }
                var finished = w.advance(dt, gait: g, percent: GameState.armySpeedPercent)
                h.walkAnim = w
                h.animState = w.state; h.animFrame = w.frame(g)
                h.progress = finished > 0 ? 0 : w.stepProgress
                // each step finished: the army is on the next cell, pays for the step
                while finished > 0, let next = h.path.first {
                    finished -= 1
                    passability.relief = GameState.terrainRelief(h)
                    h.movement -= passability.stepCost(from: h.x, h.y, to: next.x, next.y)
                    h.x = next.x; h.y = next.y
                    h.path.removeFirst()
                    h.distance = Float(Int(h.distance) + 1)
                    stepped(h, onto: h.x, h.y)
                    markEluded(h)   // the mover's vtable +0x10 after each step (0x546300)
                    if let n = h.path.first { h.facing = Hero.facing(dx: n.x - h.x, dy: n.y - h.y) }
                }
                if !w.done { h.progress = w.stepProgress; h.distance = Float(Int(h.distance)) + h.progress; continue }
            }
            // the walk's animation is over (0x5469d0): the army stands; end_move tells what
            // sneaking past armies earned before anything the route led to is used (0x546720)
            h.walkAnim = nil; h.animState = nil; h.progress = 0
            finishEluded(h)
            if let next = h.path.first {
                // at sea, the step onto land is the landing; else the movement ran out: the rest
                // of the route stays (red) to go on with later
                if h.boat != nil, !passability.isWater(next.x, next.y) { land(h, at: (next.x, next.y)); moveEnded(h); continue }
                h.plan = h.path + h.plan; h.path = []; h.walkCut = true; moveEnded(h); continue
            }
            // no stack falls on the hero while he walks; the end of the move decides (0x546d50)
            defer { moveEnded(h) }
            if h.walkCut { continue }   // cut or stopped short: what the route led to is not used
            // the walk entered an object (0x544ce0): the army turns to face it, then uses it
            if let bt = h.boardTarget {
                h.boardTarget = nil
                if let b = boat(at: bt.0, bt.1), GameState.adjacent((h.x, h.y), bt) {
                    if h.boat != nil { takeOverEmptyShip(h, b) } else { face(h, toward: bt); board(h, b) }
                    continue
                }
            }
            if let f = h.tradeTarget {
                h.tradeTarget = nil
                if GameState.adjacent((h.x, h.y), (f.x, f.y)), heroes.contains(where: { $0 === f }) || enemyHeroes.contains(where: { $0 === f }) { face(h, toward: (f.x, f.y)); armiesMet(arriving: h, reached: f); continue }
            }
            if let e = h.attackTarget, GameState.adjacent((h.x, h.y), (e.x, e.y)) {
                h.attackTarget = nil
                face(h, toward: (e.x, e.y))
                armyReached(h, enemy: e)
                pendingHeroBattle = (h, e)
                continue
            }
            if let t = h.target,
               let p = scene.placed.first(where: { $0.cellX == t.x && $0.cellY == t.y && $0.name == t.name }), canUse(from: (h.x, h.y), p) {
                face(h, toward: entryCell(of: p, for: h))
                interact(hero: h, p)
            }
        }
        runGuardChecks()
    }

    /// The scenario's outcome: true won, false lost, nil still playing (game +0x32c once over).
    public var outcome: Bool? = nil
    /// The team that won (+0x330), for the score.
    public var winningTeam: Int? = nil
    /// Players eliminated (player +0xa8) and made to lose by a script (+0xa9).
    public var eliminatedPlayers: Set<Int> = []
    public var lostPlayers: Set<Int> = []
    /// The team holding every town (game +0xb08) and its days left (+0xaf4, 3 when it starts):
    /// EndSequence.swift.
    public var victoryTeam: Int? = nil
    public var victoryDays: Int? = nil
    /// The score's counters per colour: battles won and their points (player +0x70 / +0x6c),
    /// quests completed (+0x150).
    public var battlesWon: [Int: Int] = [:], battlePoints: [Int: Int] = [:], questsCompleted: [Int: Int] = [:]
    /// The campaign's carry-over this scenario started with (its earlier scenarios' scores).
    public var carriedIn: Carryover? = nil

    func text(_ key: String, _ fallback: String) -> String { tables?.strings[key] ?? fallback }

    public var dateText: String { "Month \(month), Week \(week), Day \(dayOfWeek)" }

    /// Screen directions clockwise, as the arrow sprites name them.
    static let compass = ["n", "ne", "e", "se", "s", "sw", "w", "nw"]

    /// The path arrows to draw for a hero's planned route: (cell, sprite name such as
    /// "green_arrow.left.ne"). Green while the hero can still afford the step this turn, red after;
    /// Days a hero needs to reach a cell (1 = today), as the path arrows split the route: a step
    /// is taken while its cost fits what is left, otherwise the next day starts with full
    /// movement. The adventure cursors show it (their frames are 1, 2, 3 and 4+ days). nil: no way there.
    public func daysToReach(_ h: Hero, _ goal: (Int, Int)) -> Int? {
        preparePlanner(for: h)
        if jumpsLevel != level { refreshJumps(); jumpsLevel = level }
        guard let route = passability.path(from: (h.x, h.y), to: goal, afloat: h.boat != nil) else { return nil }
        var left = h.movement, days = 1, px = h.x, py = h.y
        for c in route {
            let step = GameState.adjacent((px, py), (c.x, c.y)) ? passability.stepCost(from: px, py, to: c.x, c.y) : 1
            if left + 0.001 < step { days += 1; left = h.maxMovement }
            left -= step; px = c.x; py = c.y
        }
        return days
    }

    /// the last cell gets the destination marker.
    public func arrows(for h: Hero) -> [(x: Int, y: Int, name: String)] {
        preparePlanner(for: h)
        var plan = h.plan
        // a route of one step into an object or an army next to the hero: only the X on it
        if plan.isEmpty {
            if let e = h.attackTarget ?? h.tradeTarget, GameState.adjacent((h.x, h.y), (e.x, e.y)) {
                let onStack = monsters.indices.contains { monsters[$0].x == e.x && monsters[$0].y == e.y && monsters[$0].z == h.z && monsterSeen($0) }
                return [(e.x, e.y, "\((onStack || seenThreat(to: h, at: e.x, e.y) != nil) ? "yellow_arrow" : "green_arrow").dest")]
            }
            guard h.target != nil, !h.isWalking else { return [] }
        }
        // a route to an object ends on the object itself (as in the game), though the hero stops
        // on the cell before it: the last arrow points into it and the X sits on it
        // a route to an army (an enemy's to attack, one of ours or an ally's to meet) likewise
        // ends on the army's cell (0x4fe990 / 0x4fee2d): 0x4d8250 places the dest arrow at the
        // route's element 0, the army's point, not at the cell the walker stops on
        if let e = h.attackTarget ?? h.tradeTarget, let last = plan.last, GameState.adjacent((last.x, last.y), (e.x, e.y)) {
            plan.append((e.x, e.y))
        }

        if let t = h.target, let last = plan.last ?? (h.isWalking ? nil : (x: h.x, y: h.y)), let p = scene.placed.first(where: { $0.cellX == t.x && $0.cellY == t.y && $0.name == t.name }) {
            var cell = (x: t.x, y: t.y)
            if let c = h.targetCell, GameState.adjacent((last.x, last.y), (c.x, c.y)), passability.enters(from: last.x, last.y, to: c.x, c.y) {
                cell = c
            } else if let c = entryCells(p).first(where: { GameState.adjacent((last.x, last.y), $0) && passability.enters(from: last.x, last.y, to: $0.0, $0.1) }) {
                cell = (c.0, c.1)
            } else {
                var best = Int.max
                for i in 0..<p.sprite.footprint.w { for j in 0..<p.sprite.footprint.h {
                    let d = max(abs(p.cellX + i - last.x), abs(p.cellY + j - last.y))
                    if d < best { best = d; cell = (p.cellX + i, p.cellY + j) }
                } }
            }
            plan.append(cell)
        }
        var out: [(Int, Int, String)] = []
        var left = h.movement
        var px = h.x, py = h.y
        for (k, c) in plan.enumerated() {
            // the step into an object is costed like any other (the exe's route ends on it)
            let stepCost = passability.stepCost(from: px, py, to: c.x, c.y)
            // green while affordable, yellow inside a wandering stack's guard radius, red beyond this turn
            // the X on a seen wandering stack is in its danger too (as the original shows it)
            let onStack = k == plan.count - 1 && monsters.indices.contains { monsters[$0].x == c.x && monsters[$0].y == c.y && monsters[$0].z == h.z && monsterSeen($0) }
            let colour = left + 0.001 < stepCost ? "red_arrow" : (onStack || seenThreat(to: h, at: c.x, c.y) != nil) ? "yellow_arrow" : "green_arrow"
            left -= stepCost
            if k == plan.count - 1 { out.append((c.x, c.y, "\(colour).dest")); break }
            let n = plan[k + 1]
            let din = GameState.compass.firstIndex(of: Hero.facing(dx: c.x - px, dy: c.y - py)) ?? 0
            let dout = GameState.compass.firstIndex(of: Hero.facing(dx: n.x - c.x, dy: n.y - c.y)) ?? 0
            // 0x7dbc90: the table row is the turn (out - in) & 7, the column the way the route came
            // in: no turn straight, one step clockwise right, one back left (all named by the way
            // in); a sharper turn shows a straight arrow the way out
            let turn = (dout - din + 8) % 8
            let name = turn == 0 ? "straight.\(GameState.compass[din])" : turn == 1 ? "right.\(GameState.compass[din])"
                : turn == 7 ? "left.\(GameState.compass[din])" : "straight.\(GameState.compass[dout])"
            out.append((c.x, c.y, "\(colour).\(name)"))
            px = c.x; py = c.y
        }
        return out
    }
}
