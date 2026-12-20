import Foundation

// The guard zones of hostile armies and when they fall on an army, as heroes4.exe has them
// (re/adventure_guards_spec.md): the per-cell danger marks of the path finder (0x498460 "mark
// enemies": every army of another team -- wandering stacks, other players' heroes and their
// ships -- flooded by 0x4979f0), the route planner's forced exit inside a zone the player sees
// (0x4ff856), the walk cut as the mover starts (0x5439e0) and the attack at the end of every
// move (0x4f81e0).

/// An army whose zone marks the map (an entry of the map's army list, 0x498460): a wandering
/// stack (no owner) or a player's army (a hero's, or an army aboard a ship).
public enum ZoneArmy: Equatable {
    case stack(Int), army(Hero)
    public static func == (a: ZoneArmy, b: ZoneArmy) -> Bool {
        switch (a, b) {
        case let (.stack(i), .stack(j)): return i == j
        case let (.army(x), .army(y)): return x === y
        default: return false
        }
    }
}

/// One flood mark of a cell (the record's danger bits): the step toward the stack that marked it
/// (a direction of Passability.directions), the flood distance (2 a straight step, 3 a diagonal;
/// 0 on the stack's own cell) and whether the stack's way here is clean (no corner cut).
public struct GuardMark: Equatable {
    public var dir: Int, dist: Int, clean: Bool
}

/// The danger marks of a level for one army: `a` from every hostile army that notices it, `b`
/// from the ones its side sees (0x498460's two floods), indexed x * size + y; `armies` the
/// players' armies flooded (with the wandering stacks, the cells' attackers).
public struct GuardMap {
    public let size: Int
    public var a: [GuardMark?], b: [GuardMark?]
    var armies: [Hero] = []
    init(size: Int) { self.size = size; a = Array(repeating: nil, count: size * size); b = a }
    public func a(_ x: Int, _ y: Int) -> GuardMark? { x >= 0 && y >= 0 && x < size && y < size ? a[x * size + y] : nil }
    public func b(_ x: Int, _ y: Int) -> GuardMark? { x >= 0 && y >= 0 && x < size && y < size ? b[x * size + y] : nil }
}

extension GameState {
    // MARK: stealth and scouting

    static func isStealthy(_ creature: String) -> Bool {
        (RuleTables.creatureAbilities[creature.lowercased()] ?? []).contains("stealth")
    }
    /// A stack's stealth (0x6428a0): the least of its members', a creature 1 with the Stealth
    /// ability (bandits) else -1; at most 4.
    func stealth(of m: Monster) -> Int {
        var s = 4
        for c in [m.creature] + m.extra.filter({ $0.count > 0 }).map(\.creature) { s = min(s, GameState.isStealthy(c) ? 1 : -1) }
        return s
    }
    /// A stack's scouting (0x642860): the most of its creatures' level - 2.
    func scouting(of m: Monster) -> Int {
        var v = -1
        for c in [m.creature] + m.extra.filter({ $0.count > 0 }).map(\.creature) { v = max(v, (tables?.creature(c)?.level ?? 1) - 2) }
        return v
    }

    // MARK: the flood (0x4979f0)

    /// Flood one army's zone into `marks` as 0x4979f0 does with the functor of 0x498460: the
    /// army's own cell (distance 0); then, unless the mover's stealth beats the army's scouting
    /// by two (scouting + 1 < stealth), the 5 x 5 square around it outward over the ground the
    /// army stands on (land or water), cut by obstacles and objects.
    func flood(from c: (x: Int, y: Int), scouting: Int, stealth: Int, into marks: inout [GuardMark?], _ p: Passability) {
        let m = c, n = p.size
        guard m.x >= 0, m.y >= 0, m.x < n, m.y < n else { return }
        // the functor's test (0x4972e0 / 0x497380): a mark gives way to a clean one where it was
        // not clean, else only to a strictly nearer one, never a clean one to one that is not
        func refused(_ old: GuardMark?, _ new: GuardMark) -> Bool {
            guard let o = old else { return false }
            if o.clean != new.clean { return o.clean }
            return new.dist >= o.dist
        }
        struct Entry { var x: Int, y: Int, mark: GuardMark, parent: (Int, Int)? }
        marks[m.x * n + m.y] = GuardMark(dir: 0, dist: 0, clean: true)   // applied without the test
        guard scouting + 1 >= stealth else { return }
        let atSea = p.isSea(m.x, m.y)
        var local = [GuardMark?](repeating: nil, count: 25)
        local[12] = GuardMark(dir: 0, dist: 0, clean: true)
        // the open list, kept by distance with the largest first; the last entry is taken next
        var open = [Entry(x: m.x, y: m.y, mark: local[12]!, parent: nil)]
        while let e = open.popLast() {
            let reach = abs(e.y - m.y) + abs(e.x - m.x)
            for (d, step) in Passability.directions.enumerated() {
                let cx = e.x + step.dx, cy = e.y + step.dy
                guard cx >= 0, cy >= 0, cx < n, cy < n else { continue }
                // flagged as 0x497810 does: the step is refused or the cell stops routes
                // (at sea the step over water: the water's terrain is no stop, 0x4cbc10)
                let flagged = (atSea ? p.occupied[cx * n + cy] || (d % 2 == 1 && (p.edgeAt(cx, e.y) || p.edgeAt(e.x, cy)))
                                     : !p.canStep(from: e.x, e.y, to: cx, cy)) || p.isTrigger(cx, cy)
                var clean = true
                if flagged {
                    if d % 2 == 1, p.cornerBlocked(from: e.x, e.y, to: cx, cy) { clean = false }
                    if d % 2 == 0, !p.enters(from: e.x, e.y, to: cx, cy) { continue }
                }
                let ox = cx - m.x + 2, oy = cy - m.y + 2
                guard ox >= 0, ox < 5, oy >= 0, oy < 5, abs(cy - m.y) + abs(cx - m.x) >= reach else { continue }
                var c = Entry(x: cx, y: cy, mark: GuardMark(dir: (d + 4) & 7, dist: e.mark.dist + (d % 2 == 1 ? 3 : 2), clean: clean), parent: (e.x, e.y))
                if refused(local[ox * 5 + oy], c.mark) { continue }
                // the stack's own ground: at sea open water, else land or a bridge deck
                if atSea ? !p.isWater(cx, cy) : (p.isWater(cx, cy) && p.bridgeAxis[cx * n + cy] == 0) { continue }
                // a cell next to the stack reached straight from another next to it: it points
                // at the stack itself, diagonally, at distance 3 (0x498096)
                if clean, abs(cx - m.x) <= 1, abs(cy - m.y) <= 1, (e.x, e.y) != (m.x, m.y),
                   let par = e.parent, par == (m.x, m.y), d % 2 == 0 {
                    let cd = c.mark.dir, pd = e.mark.dir
                    if (cd + 2) & 7 == pd || (cd + 6) & 7 == pd {
                        c.parent = (m.x, m.y); c.mark.dist = 3
                        c.mark.dir = (cd + 6) & 7 == pd ? (cd + 7) & 7 : (cd + 1) & 7
                    }
                }
                let k = cx * n + cy
                if refused(marks[k], c.mark) { continue }
                local[ox * 5 + oy] = c.mark
                marks[k] = GuardMark(dir: c.mark.dir, dist: c.mark.dist & 31, clean: c.mark.clean)
                if flagged { continue }   // marked, not spread from
                // insert before the first entry not farther than it (0x49822a)
                var lo = 0, count = open.count
                while count > 0 {
                    let half = count / 2
                    if open[lo + half].mark.dist > c.mark.dist { lo += half + 1; count -= half + 1 } else { count = half }
                }
                open.insert(c, at: lo)
            }
        }
    }

    /// The wandering stacks of this level, in the map's order (not the guards of banks, dwellings
    /// and garrisons).
    var guardStacks: [Int] { monsters.indices.filter { monsters[$0].z == level && monsters[$0].bank == nil && monsters[$0].count > 0 } }

    /// The players' armies flooded against an army (0x498460: of another team `+0x2b8`, not empty
    /// 0x63fcb0, on this level): the other players' heroes and ships against the player's army;
    /// the player's against a computer's (the remake's computer armies do not fight each other).
    func zoneArmies(against h: Hero) -> [Hero] {
        let human = heroes.contains { $0 === h }
        return (human ? enemyHeroes : heroes).filter {
            $0 !== h && $0.z == level && team(of: $0.owner) != team(of: h.owner) && (!$0.army.isEmpty || !$0.members.isEmpty)
        }
    }
    /// The mover's side sees the army (0x4fae90 = its vtable+0x60(team), 0x526110): the player
    /// through his fog; a computer player sees every army (the remake keeps no fog for them).
    func zoneArmySeen(_ a: ZoneArmy, by h: Hero) -> Bool {
        switch a {
        case .stack(let i): return monsterSeen(i)
        case .army(let e): return heroes.contains { $0 === h } ? isVisible(e) : true
        }
    }
    func zonePosition(_ a: ZoneArmy) -> (Int, Int) {
        switch a {
        case .stack(let i): return monsters.indices.contains(i) ? (monsters[i].x, monsters[i].y) : (-1, -1)
        case .army(let e): return (e.x, e.y)
        }
    }
    /// An army's stealth (0x6428a0).
    func zoneStealth(_ a: ZoneArmy) -> Int {
        switch a {
        case .stack(let i): return stealth(of: monsters[i])
        case .army(let e): return stealth(of: e)
        }
    }

    /// The danger marks for an army: A over every hostile army, B over the ones its side sees.
    /// Wandering stacks mark only against the player's armies (a computer army meets them by its
    /// own choice, AI.swift). The stacks flood first, then the players' armies (the exe's single
    /// map list mixes them; ties between two armies could differ).
    public func guardMap(for h: Hero) -> GuardMap {
        let human = heroes.contains { $0 === h }
        let s = stealth(of: h), stacks = human ? guardStacks : [], armies = zoneArmies(against: h)
        let seen = stacks.filter { monsterSeen($0) }, armiesSeen = armies.map { zoneArmySeen(.army($0), by: h) }
        var hs = Hasher()
        hs.combine(s); hs.combine(level); hs.combine(h.x); hs.combine(h.y); hs.combine(passability.revision); hs.combine(monsterRevision); hs.combine(seen); hs.combine(human)
        for (e, v) in zip(armies, armiesSeen) { hs.combine(ObjectIdentifier(e)); hs.combine(visionLevel(of: e)); hs.combine(v) }
        let others = (heroes + enemyHeroes).filter { $0 !== h && $0.z == level }
        for e in others { hs.combine(e.x); hs.combine(e.y) }
        let key = hs.finalize()
        if let c = guardCache, c.key == key { return c.map }
        // every other army is a 1 x 1 trigger open on all sides (0x4cbc10 stops on it, 0x4d7300
        // enters it): marked, not spread from
        var p = passability
        for e in others { p.openTrigger(e.x, e.y, object: Int.max) }
        p.free(h.x, h.y)   // (the mover's own cell does not stop it)
        var g = GuardMap(size: p.size)
        g.armies = armies
        for i in stacks {
            let c = (monsters[i].x, monsters[i].y), sc = scouting(of: monsters[i])
            flood(from: c, scouting: sc, stealth: s, into: &g.a, p)
            if seen.contains(i) { flood(from: c, scouting: sc, stealth: s, into: &g.b, p) }
        }
        for (e, v) in zip(armies, armiesSeen) {   // 0x642860: the army's scouting
            let sc = visionLevel(of: e)
            flood(from: (e.x, e.y), scouting: sc, stealth: s, into: &g.a, p)
            if v { flood(from: (e.x, e.y), scouting: sc, stealth: s, into: &g.b, p) }
        }
        guardCache = (key, g)
        return g
    }

    /// The army whose zone holds the cell (0x4fdf80): follow the A marks toward their armies
    /// down to distance 0, the army standing there (not empty, hostile).
    func guardAttacker(at c: (Int, Int), _ g: GuardMap) -> ZoneArmy? {
        var x = c.0, y = c.1, steps = 0
        while let mk = g.a(x, y), mk.dist > 0 {
            let d = Passability.directions[mk.dir]
            x += d.dx; y += d.dy; steps += 1
            if steps > 64 { return nil }
        }
        guard g.a(x, y)?.dist == 0 else { return nil }
        if let i = monsters.indices.first(where: { monsters[$0].x == x && monsters[$0].y == y && monsters[$0].z == level && monsters[$0].bank == nil && monsters[$0].count > 0 }) { return .stack(i) }
        return g.armies.first { $0.x == x && $0.y == y }.map { .army($0) }
    }

    /// The army that falls on the mover when a move of his ends on the cell (0x4f81e0).
    public func threat(to h: Hero, at x: Int, _ y: Int) -> ZoneArmy? {
        let g = guardMap(for: h)
        guard let a = g.a(x, y), a.dist > 0 else { return nil }
        return guardAttacker(at: (x, y), g)
    }

    /// The army the player sees whose zone holds the cell (the B marks): the yellow arrows and
    /// the attack pointer over free ground.
    public func seenThreat(to h: Hero, at x: Int, _ y: Int) -> ZoneArmy? {
        let g = guardMap(for: h)
        guard let b = g.b(x, y), b.dist > 0, let a = guardAttacker(at: (x, y), g), zoneArmySeen(a, by: h) else { return nil }
        return a
    }

    /// The planner's forced exits for the army (0x4ff856): in a cell of the zone of an army the
    /// player sees, clean, the only way on is the step toward that army.
    func forcedExits(for h: Hero) -> [Int: Int] {
        let g = guardMap(for: h)
        var out: [Int: Int] = [:]
        for (k, b) in g.b.enumerated() { if let b = b, b.clean { out[k] = b.dir } }
        return out
    }
    /// Set the planner up for this army: its Pathfinding relief and the forced exits.
    func preparePlanner(for h: Hero) {
        passability.relief = GameState.terrainRelief(h)
        passability.forcedExit = forcedExits(for: h)
        applyBorderGates(for: h.owner)   // (0x4cbc10 asks a border gate with the army)
    }

    // MARK: the walk (0x5439e0)

    /// Cut a walk as the mover does when it starts (0x5439e0); what is cut stays as the route
    /// to go on with. An army the player does not see but the hero makes out (its stealth not
    /// above the army's scouting) stops the walk before its zone; a stack hidden from him, or a
    /// player's army one step too stealthy, lets him step in and the walk ends there (a player's
    /// army stealthier still does not stop it). In the zone of an army the player sees the walk
    /// goes on only straight toward it (each cell the one its predecessor points at, or the army).
    func cutWalk(_ h: Hero) {
        guard let k = walkCut(h, h.path), k < h.path.count else { return }
        h.plan = Array(h.path[k...]); h.path = Array(h.path[..<k])
        h.walkCut = true
    }
    /// Where 0x5439e0 cuts the army's walk over `path` (the cells from its first step on): the
    /// index of the first cell not walked, nil for the whole walk. The computer's movers cut
    /// theirs with the computer's danger path finder too (0x48051a: `[player+0x2b0]`).
    func walkCut(_ h: Hero, _ path: [(x: Int, y: Int)]) -> Int? {
        let g = guardMap(for: h), sc = visionLevel(of: h)
        var tracking: (army: ZoneArmy, expected: (Int, Int))? = nil
        var cut: Int? = nil
        for (k, c) in path.enumerated() {
            var stopAfter = false
            if let a = g.a(c.x, c.y), a.dist > 0 {
                let seenHere = g.b(c.x, c.y).map { $0.dir == a.dir && $0.dist == a.dist } ?? false
                if !seenHere, let a = guardAttacker(at: (c.x, c.y), g) {
                    let diff = zoneStealth(a) - sc
                    if diff <= 0 { cut = k; break }
                    if case .stack = a { stopAfter = true } else if diff == 1 { stopAfter = true }   // (a stack has no owner)
                }
            }
            let bClean = g.b(c.x, c.y)?.clean ?? false
            if bClean || tracking != nil {
                if let t = tracking {
                    let s = zonePosition(t.army)
                    guard (c.x, c.y) == t.expected || (c.x, c.y) == s else { cut = k; break }
                } else if let a = guardAttacker(at: (c.x, c.y), g) {
                    tracking = (a, (0, 0))
                }
                if tracking != nil {
                    let d = Passability.directions[g.a(c.x, c.y)?.dir ?? 0]
                    tracking!.expected = (c.x + d.dx, c.y + d.dy)
                }
            }
            if let a = g.a(c.x, c.y), a.dist == 0 { cut = k; break }   // an army's own cell
            if stopAfter { cut = k + 1; break }
        }
        return cut
    }

    // MARK: the end of a move (0x546d50 -> 0x4f81e0)

    /// A move of the army ended (its walk done, cut, stopped, or an object next to it used): once
    /// nothing waits for the player, an army whose zone holds its cell may fall on it.
    func moveEnded(_ h: Hero) {
        if !pendingGuardChecks.contains(where: { $0 === h }) { pendingGuardChecks.append(h) }
    }
    /// A battle with an army waits for the combat screen: the player's army against another
    /// army, or the player's town attacked (pendingTownDefence).
    var heroBattleWaiting: Bool { pendingHeroBattle != nil || pendingTownDefence != nil }
    /// Something waits for the player (a dialog, a battle, a stack charging).
    var adventureBusy: Bool {
        charge != nil || armyCharge != nil || pendingBattle != nil || pendingFlee != nil || pendingJoin != nil || heroBattleWaiting || pendingSiege != nil || pendingTrade != nil
            || chestOffer != nil || question != nil || choice != nil || teleportChoice != nil || hireOpen != nil
            || dwellingOpen != nil || heroPick != nil || skillDialog != nil || shopOpen != nil || sanctuaryOpen != nil || puzzleOpen != nil || levelUp != nil || booty != nil || battleUnderway
            || !scripts.messages.isEmpty
    }
    func runGuardChecks() {
        while !pendingGuardChecks.isEmpty, !adventureBusy {
            let h = pendingGuardChecks.removeFirst()
            guardAttack(h)
        }
    }
    /// 0x4f81e0, for any army whose move ended (the player's, or a computer's on its turn): the
    /// army whose zone holds its cell walks its own route (a plain one, no zones, 0x500160 type 1)
    /// up to it and the battle follows; no route, no attack. A stack (no owner) always attacks; a
    /// player's army only when the attacked army's side sees it (0x4f83c1: vtable+0x60(team)).
    func guardAttack(_ h: Hero) {
        guard heroes.contains(where: { $0 === h }) || enemyHeroes.contains(where: { $0 === h }), h.z == level, !h.isWalking,
              !h.army.isEmpty || !h.members.isEmpty, let a = threat(to: h, at: h.x, h.y) else { return }
        var p = passability
        p.forcedExit = [:]; p.relief = 0; p.jumps = [:]
        switch a {
        case .stack(let i):
            let afloat = p.isSea(monsters[i].x, monsters[i].y)   // a stack of sea creatures (0x642910)
            guard let r = p.path(from: (monsters[i].x, monsters[i].y), to: (h.x, h.y), afloat: afloat), !r.isEmpty else { return }
            log.append("\(tables?.creature(monsters[i].creature)?.plural ?? monsters[i].creature) attack \(h.name)!")
            h.target = nil
            // t_enemy_army_attack: the stack's walk list stops before the army (its cell is the stop)
            let path = Array(r.dropLast())
            var steps: [Int] = [], px = monsters[i].x, py = monsters[i].y
            for c in path { steps.append(ArmyWalk.distance(px, py, c.x, c.y)); px = c.x; py = c.y }
            charge = Charge(monster: i, hero: h, path: path, walk: ArmyWalk(steps: steps, gait: gait(monsters[i].model)),
                            facing: path.first.map { Hero.facing(dx: $0.x - monsters[i].x, dy: $0.y - monsters[i].y) } ?? "s")
            if path.isEmpty { finishCharge() }
        case .army(let e):
            guard zoneArmySeen(a, by: h) else { return }
            p.free(e.x, e.y); p.free(h.x, h.y)   // (the attacked army's cell is the route's last step)
            guard let r = p.path(from: (e.x, e.y), to: (h.x, h.y), afloat: e.boat != nil), !r.isEmpty else { return }
            log.append("\(e.name) attacks \(h.name)!")
            h.target = nil; h.attackTarget = nil; h.tradeTarget = nil
            startArmyCharge(e, at: h, path: Array(r.dropLast()))
        }
    }

    /// A player's army walking up to an army it falls on (t_enemy_army_attack 0x5472c0 over the
    /// attacker's mover: no movement limit, no danger check, the walk loop at that army's speed),
    /// then the attack (0x5474d0 -> 0x522560 with the attacked army: the attacker arrives).
    public struct ArmyCharge {
        public let attacker: Hero, target: Hero
        var walk: ArmyWalk
    }
    func startArmyCharge(_ e: Hero, at target: Hero, path: [(x: Int, y: Int)]) {
        var steps: [Int] = [], px = e.x, py = e.y
        for c in path { steps.append(ArmyWalk.distance(px, py, c.x, c.y)); px = c.x; py = c.y }
        if e.z < passabilities.count { passabilities[e.z].free(e.x, e.y) }
        e.path = path; e.progress = 0; e.animFrame = 0
        if let n = path.first { e.facing = Hero.facing(dx: n.x - e.x, dy: n.y - e.y) }
        armyCharge = ArmyCharge(attacker: e, target: target, walk: ArmyWalk(steps: steps, gait: gait(e.model)))
        // nothing shown (an unanimated computer turn) or nowhere to walk: at once
        if path.isEmpty || computerTurn.map({ !$0.animated }) == true {
            for c in path { e.x = c.x; e.y = c.y }
            finishArmyCharge()
        } else { e.animState = "prewalk" }
    }
    /// A frame of the charge: the attacker's steps as its walk finishes them.
    func advanceArmyCharge(dt: Float) {
        guard var c = armyCharge else { return }
        let e = c.attacker, g = gait(e.model)
        let percent = heroes.contains { $0 === e } ? GameState.armySpeedPercent : GameState.otherArmySpeedPercent
        var finished = c.walk.advance(dt, gait: g, percent: percent)
        e.animState = c.walk.state; e.animFrame = c.walk.frame(g)
        while finished > 0, let n = e.path.first {
            finished -= 1
            e.path.removeFirst(); e.x = n.x; e.y = n.y
            if let m = e.path.first { e.facing = Hero.facing(dx: m.x - e.x, dy: m.y - e.y) }
        }
        e.progress = e.path.isEmpty ? 0 : c.walk.stepProgress
        armyCharge = c
        if e.path.isEmpty || c.walk.done { finishArmyCharge() }
    }
    /// The charge is over: the attacker stands beside the army, turns to it in its attack pose
    /// and the battle opens, the attacker the army that walked (aiAttacking: a computer's).
    func finishArmyCharge() {
        guard let c = armyCharge else { return }
        armyCharge = nil
        let e = c.attacker, h = c.target
        if let n = e.path.last { e.x = n.x; e.y = n.y }
        e.path = []; e.progress = 0
        if e.z < passabilities.count { passabilities[e.z].block(e.x, e.y) }
        guardCache = nil
        face(e, toward: (h.x, h.y))
        armyReached(e, enemy: h)
        if heroes.contains(where: { $0 === h }) { pendingHeroBattle = (h, e); aiAttacking = true }
        else { pendingHeroBattle = (e, h); aiAttacking = false }
    }

    /// A click while the army walks only stops it (0x4f5d58 -> 0x546c20): it ends the step it is
    /// on; the rest of the route stays; nothing is used.
    func stopWalk(_ h: Hero) {
        guard h.isWalking else { return }
        h.plan = Array(h.path.dropFirst()) + h.plan
        h.path = [h.path[0]]
        h.walkCut = true
        h.walkAnim?.stopAfterCurrentStep(gait(h.model))
    }
}

extension Passability {
    /// The corner rule of 0x4d7950 for a diagonal step: one of the four edges around the corner
    /// is blocked (here: an object's footprint on one of the four cells, or the map's edge).
    func cornerBlocked(from x0: Int, _ y0: Int, to x1: Int, _ y1: Int) -> Bool {
        guard x0 != x1, y0 != y1 else { return false }
        for (x, y) in [(x1, y0), (x0, y1)] where x < 0 || y < 0 || x >= size || y >= size { return true }
        return edgeAt(x1, y0) || edgeAt(x0, y1) || edgeAt(x0, y0) || edgeAt(x1, y1)
    }
}
