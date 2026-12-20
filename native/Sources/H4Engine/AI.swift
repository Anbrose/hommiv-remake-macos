import Foundation

/// The computer players. Each takes its turn when the human ends his: its towns build and hire,
/// its heroes go for what is worth most for the way (resources, mines and generators, dwellings,
/// monsters it can beat, towns, the player's armies when it is the stronger). Its fights with
/// monsters and garrisons are resolved at once; an attack on the player's army opens the battle.
extension GameState {
    /// The computer players: the scenario's other colours that own a town or a hero.
    public var aiPlayers: [Int] {
        Set(towns.compactMap { $0.owner }).union(enemyHeroes.map { $0.owner }).filter { $0 != map.humanColour }.sorted()
    }

    /// Run with a computer player's treasury and ownership.
    func acting<T>(as colour: Int, _ body: () -> T) -> T {
        let saved = resources, savedQuick = quickCombatOnly
        resources = aiTreasury(colour)
        acting = colour; quickCombatOnly = true
        let r = body()
        aiResources[colour] = resources
        resources = saved; acting = nil; quickCombatOnly = savedQuick
        return r
    }

    /// An army's strength for comparing armies (the quick-combat threat of each stack).
    public func strength(_ h: Hero) -> Float {
        combatants(of: h).reduce(0) { $0 + QuickCombat.threat($1) + Float($1.hitPoints * $1.count) }
    }
    func strength(monster m: Monster) -> Float {
        guard let t = tables else { return 0 }
        var out: Float = 0
        for (c, n) in [(m.creature, m.count)] + m.extra.map({ ($0.creature, $0.count) }) {
            if let d = t.creature(c) { let s = Combatant(creature: d, count: n); out += QuickCombat.threat(s) + Float(s.hitPoints * n) }
        }
        return out
    }

    /// One computer player's day, in do_turn's order (0x47b720): the start of the turn (resource
    /// weights, the budget without income, the hero count, the town plans), the moves (each garrison
    /// buying -- creatures, a building, a hero -- as it leaves its town), the emergency defence of
    /// threatened towns, the reserve and budget with tomorrow's income, the buildings, the caravans.
    /// Queued on the computer turn (ComputerTurn.swift): the armies move one after another.
    func aiTurn(_ colour: Int) {
        guard let t = computerTurn else { return }
        var heroCount = 0
        t.next([
            { [unowned self] in
                t.colour = colour; t.moved = 0; t.armies = 1
                for k in passabilities.indices { passabilities[k].forcedExit = [:] }   // (the player's view of guard zones is not the computer's)
                playing(colour) {
                    caravanArrivals(for: colour)   // its turn starts (0x4b2ce0 -> 0x4b1010)
                    runOwnedTimedEvents(for: colour)   // its towns', armies' and heroes' timed events (0x7d5750, 0x523710, 0x7321a0)
                    // start_turn 0x47bd10 -> 0x7e2ee0, 0x47bfb0, 0x47c170
                    aiComputeWeights(colour)
                    aiComputeBudget(colour, withIncome: false)
                    heroCount = aiHeroCount(colour)
                    aiTownPlans(colour)
                }
            },
            { [unowned self] in
                // the move loop (0x47d0b0 / 0x47d340): the armies, then the garrisons that walk out
                let armies = enemyHeroes.filter { $0.owner == colour }
                t.armies = armies.count + 1   // (0x47be32: the progress bar's range)
                t.next(armies.map { h in { [unowned self] in
                    playing(colour) { h.maxMovement = armyMovement(h); h.movement = h.maxMovement }
                    aiMove(h, colour: colour) { t.moved += 1 }   // (0x47baeb: one more army moved)
                } } + [{ [unowned self] in
                    var leaving: [Hero] = []
                    playing(colour) { leaving = aiGarrisonDepartures(colour, heroCount: heroCount) }
                    t.next(leaving.map { h in { [unowned self] in if pendingHeroBattle == nil { aiMove(h, colour: colour) {} } } })
                }, { [unowned self] in
                    playing(colour) {
                        aiDefendTowns(colour)                        // 0x47c5e0
                        aiComputeBudget(colour, withIncome: true)    // 0x7e3440(day + 1)
                        aiBuild(colour)                              // 0x482c90
                        aiCaravans(colour)                           // 0x4838e0 (Caravans.swift: every 5th day)
                    }
                    t.colour = nil
                }])
            }])
    }

    /// A hero's moves for the day, at once (Auto Play moves the human's armies with it).
    func aiMove(_ h: Hero) {
        let saved = computerTurn
        let t = ComputerTurn(animated: false)
        computerTurn = t
        t.tasks = [{ [unowned self] in aiMove(h, colour: nil) {} }]
        runComputerTurn()
        computerTurn = saved
    }

    /// A computer hero's moves for the day: the best target by value per day of travel, walked
    /// to with the day's movement, used when reached; again while it has movement and targets.
    /// `colour`: the computer player playing (nil: the human's army under Auto Play); `done` runs
    /// when the army has finished.
    func aiMove(_ h: Hero, colour: Int?, step iteration: Int = 0, level z: Int? = nil, then done: @escaping () -> Void) {
        guard let t = computerTurn else { return }
        let z = z ?? h.z
        var goal: (path: [(x: Int, y: Int)], stand: (Int, Int), at: (Int, Int), use: () -> Void)?
        var cells: [(x: Int, y: Int)] = []
        var gateAhead: (key: String, cell: (Int, Int))? = nil   // a garrison the walk stopped before (the walk list's type-4 stop)
        playing(colour, on: z) {
            guard h.movement >= 1, iteration < 6, pendingHeroBattle == nil, armyCharge == nil, onMap(h), let g = aiTarget(h) else { return }
            goal = g
            // walk: the cells before the goal (the goal itself is the object, the army or the town gate),
            // as far as the movement and the armies in the way let it (the walk list, checked again
            // as each step is taken)
            passability.free(h.x, h.y)
            var left = h.movement, px = h.x, py = h.y
            for c in g.path {
                let cost = passability.stepCost(from: px, py, to: c.x, c.y)
                if colour != nil, let k = garrisonGate(at: c, z: h.z), let st = objectStates[k], garrisonStops(st, for: h.owner) { gateAhead = (k, (c.x, c.y)); break }
                if left + 0.001 < cost || !aiVacant(c, for: h) || enemyAt(c.x, c.y) != nil { break }
                left -= cost; px = c.x; py = c.y
                cells.append(c)
            }
            // the mover cuts the walk as it starts (0x5439e0): the zones of the player's armies
            if colour != nil, let k = walkCut(h, cells) { cells = Array(cells.prefix(k)) }
        }
        guard let g = goal else { t.next([done]); return }
        var moved = false
        walkAI(h, colour: colour, z: z, cells: cells, step: { [unowned self] c in
            let cost = passability.stepCost(from: h.x, h.y, to: c.x, c.y)
            if h.movement + 0.001 < cost { return false }
            if !aiVacant(c, for: h) || enemyAt(c.x, c.y) != nil { return false }
            h.movement -= cost; h.x = c.x; h.y = c.y; moved = true
            markEluded(h)   // 0x546300 after each step, the computer's armies too
            aiStepped(h)
            return pendingHeroBattle == nil && (h.x, h.y) == (c.x, c.y)   // a fight, or the event moved it
        }, finish: { [unowned self] in
            var again = false
            playing(colour, on: z) {
                finishEluded(h)     // end_move: the levels taken at once (0x642970)
                passability.block(h.x, h.y)
                if let ga = gateAhead, onMap(h), GameState.adjacent((h.x, h.y), ga.cell) {
                    aiAttackGarrison(h, ga.key)   // used from the cell before the gate (0x4423f0)
                    again = onMap(h)
                } else if (h.x, h.y) == (g.stand.0, g.stand.1) || GameState.adjacent((h.x, h.y), g.at) {
                    g.use(); again = true
                } else { again = moved }
                // the move is over (0x546d50 -> 0x4f81e0, a computer's army too): an army of the
                // player's whose zone holds its cell falls on it
                if colour != nil, pendingHeroBattle == nil, armyCharge == nil, onMap(h) { guardAttack(h) }
            }
            if armyCharge != nil || pendingHeroBattle != nil { again = false }
            if again { aiMove(h, colour: colour, step: iteration + 1, level: z, then: done) } else { t.next([done]) }
        })
    }

    /// What the computer hero goes for: (path to where it stands, the target cell, what it does there).
    func aiTarget(_ h: Hero) -> (path: [(x: Int, y: Int)], stand: (Int, Int), at: (Int, Int), use: () -> Void)? {
        let ours = strength(h), ourArmy = combatants(of: h)
        applyBorderGates(for: h.owner)   // its routes through the gates it has the keys of
        applyGarrisonGates(for: nil, planner: true)   // (type 7: no garrison stops its routes)
        defer { applyBorderGates(for: map.humanColour); applyGarrisonGates(for: map.humanColour) }
        var best: (score: Float, path: [(x: Int, y: Int)], stand: (Int, Int), at: (Int, Int), use: () -> Void)? = nil
        /// `feasible`: the fight it needs is one the battle prediction says it wins (0x479000).
        func consider(_ value: Float, at cell: (Int, Int), stand: [(Int, Int)], if feasible: () -> Bool = { true }, use: @escaping () -> Void) {
            guard value > 0 else { return }
            let d = abs(cell.0 - h.x) + abs(cell.1 - h.y)
            guard d < 40 else { return }
            // a rough first cut before the path search
            if let b = best, value / Float(1 + d / 20) <= b.score { return }
            guard feasible() else { return }
            for s in stand where (s.0 == h.x && s.1 == h.y) || isVacant(s, for: h) {
                let path: [(x: Int, y: Int)]
                if s.0 == h.x && s.1 == h.y { path = [] }
                else {
                    passability.free(h.x, h.y)
                    let p = passability.path(from: (h.x, h.y), to: s)
                    passability.block(h.x, h.y)
                    guard let pp = p else { continue }
                    path = pp
                }
                let days = 1 + Int(Float(path.count) / max(1, h.maxMovement))
                let score = value / Float(days)
                if score > (best?.score ?? 0) { best = (score, path, s, cell, use) }
                break
            }
        }
        func around(_ p: MapScene.Placed) -> [(Int, Int)] {
            var out: [(Int, Int)] = []
            for dx in -1...p.sprite.footprint.w { for dy in -1...p.sprite.footprint.h where dx == -1 || dy == -1 || dx == p.sprite.footprint.w || dy == p.sprite.footprint.h {
                let c = (p.cellX + dx, p.cellY + dy)
                if canUse(from: c, p) { out.append(c) }
            } }
            return out
        }
        for p in scene.placed {
            let cells = around(p)
            guard !cells.isEmpty else { continue }
            if let i = monster(for: p) {
                let m = monsters[i]
                consider(Float(m.count * (tables?.creature(m.creature)?.experience ?? 10)) + 200, at: (p.cellX, p.cellY), stand: cells,
                         if: { [unowned self] in predictWin(ourArmy, owner: h.owner, against: combatants(monster: m), owner: nil, seed: day * 131 + i) }) { [weak self] in self?.aiUse(h, p) }
            } else if let i = town(for: p), towns[i].owner == h.owner, !towns[i].garrison.isEmpty {
                // its own town's garrison: taken along
                let g = Float(towns[i].garrison.reduce(0) { $0 + (tables?.creature($1.creature)?.gold ?? 0) * $1.count })
                consider(g, at: (p.cellX, p.cellY), stand: [gateCells(p)[0]]) { [weak self] in
                    guard let self = self else { return }
                    for st in self.towns[i].garrison {
                        if let k = h.army.firstIndex(where: { $0.creature == st.creature }) { h.army[k].count += st.count }
                        else if h.army.count + h.members.count < Hero.armySlots { h.army.append(st) } else { continue }
                        self.towns[i].garrison.removeAll { $0.creature == st.creature }
                    }
                    self.refreshMovement(h)
                }
            } else if let i = town(for: p), towns[i].owner != h.owner {
                let gate = gateCells(p), owner = townColour(towns[i])
                consider(6000, at: (p.cellX, p.cellY), stand: [gate[0]],
                         if: { [unowned self] in predictWin(ourArmy, owner: h.owner, against: garrisonCombatants(i), owner: owner, seed: day * 37 + i) }) { [weak self] in self?.aiUse(h, p) }
            } else if let i = mine(for: p), mines[i].owner != h.owner {
                consider(mines[i].resource == "Gold" ? 1500 : 800, at: (p.cellX, p.cellY), stand: cells) { [weak self] in self?.aiUse(h, p) }
            } else if hasVisit(p) || isPickup(p) {
                let st = objectStates[objectKey(p)]
                var v: Float = 0
                switch p.type {
                case "material_pile", "random_material_pile": v = Float((st?.amount ?? 0) * GameState.materialValue[st?.material ?? 0])
                case "campfire", "flotsam": v = Float((st?.gold ?? 0) + (st?.amount ?? 0) * 125)
                case "treasure", "artifact", "random_artifact", "corpse", "shipwreck_survivor": v = Float(max(st?.gold ?? 0, 1200))
                case "windmill", "weekly_material_generator", "random_weekly_material_generator": v = st?.owner == h.owner ? 0 : 900
                case "academy", "arena", "training_grounds", "mercenary_camp", "sacred_grove", "sphinx": v = h.visitedObjects.contains(objectKey(p)) ? 0 : 700
                case "magic_gem": v = 800
                case "keymaster_tent": v = hasKey(h.owner, p.subtype) ? 0 : 3000   // (0x443950)
                case "border_guard": v = hasKey(h.owner, p.subtype) ? 1500 : 0     // (0x43a140)
                case "tower", "cartographer", "hut_of_the_magi": v = shroudRemoverValue(p, for: h.owner)   // (0x842120)
                case "creature_bank": if let s = st, s.guardCounts.contains(where: { $0 > 0 }) { v = ours > Float(s.worth) * 2 ? Float(s.worth) : 0 }
                default: v = 0
                }
                consider(v, at: (p.cellX, p.cellY), stand: cells) { [weak self] in self?.aiUse(h, p) }
            } else if let i = dwelling(for: p), dwellings[i].available > 0 {
                consider(Float(dwellings[i].available * (tables?.creature(dwellings[i].creature)?.gold ?? 0)) / 2, at: (p.cellX, p.cellY), stand: cells) { [weak self] in self?.aiUse(h, p) }
            }
        }
        // the player's armies it is stronger than (under Auto Play, the human's armies go for the computers')
        let human = heroes.contains { $0 === h }
        // (never an ally's: armies of one team meet, they do not fight, 0x522603)
        for ph in (human ? enemyHeroes : heroes) where ph.z == h.z && team(of: ph.owner) != team(of: h.owner) {
            let theirs = strength(ph)
            let stand = (-1...1).flatMap { dx in (-1...1).map { (ph.x + dx, ph.y + $0) } }.filter { $0 != (ph.x, ph.y) }
            consider(4000 + theirs / 10, at: (ph.x, ph.y), stand: stand,
                     if: { [unowned self] in predictWin(ourArmy, owner: h.owner, against: combatants(of: ph), owner: ph.owner, seed: day * 17 + ph.x) }) { [weak self] in
                if human { self?.pendingHeroBattle = (h, ph) } else {
                    // the attacker turns to the army and takes its attack pose, the army turns to it (0x522560)
                    self?.face(h, toward: (ph.x, ph.y)); self?.armyReached(h, enemy: ph)
                    self?.pendingHeroBattle = (ph, h); self?.aiAttacking = true
                }
                self?.log.append("\(h.name) attacks \(ph.name)!")
            }
        }
        return best.map { ($0.path, $0.stand, $0.at, $0.use) }
    }

    /// A computer army's step lands on a cell: its event triggers fire as for anyone (0x5265a0),
    /// the questions answered yes and nothing of it shown on the player's screen.
    func aiStepped(_ h: Hero) {
        let msgs = scripts.messages.count, fl = floaters.count, snd = sounds.count, lg = log.count
        stepped(h, onto: h.x, h.y)
        if let q = question { question = nil; q.yes() }
        if let c = choice { choice = nil; c.pick(0) }
        if scripts.messages.count > msgs { scripts.messages.removeSubrange(msgs...) }
        if floaters.count > fl { floaters.removeSubrange(fl...) }
        if sounds.count > snd { sounds.removeSubrange(snd...) }
        if log.count > lg { log.removeSubrange(lg...) }
    }

    /// A computer hero uses an object: at once, with no questions (yes to buying, the gold from
    /// chests, the first choice), its fights quickly resolved.
    func aiUse(_ h: Hero, _ p: MapScene.Placed) {
        let msgs = scripts.messages.count, fl = floaters.count, snd = sounds.count, lg = log.count
        if let i = town(for: p), towns[i].owned, !heroes.contains(where: { $0 === h }),
           !towns[i].garrison.isEmpty || !towns[i].garrisonHeroes.isEmpty {
            // one of the player's garrisoned towns: never resolved out of his sight -- the battle
            // waits for him, his garrison defending (EnemyHeroes.swift, defendTown)
            defendTown(i, against: h)
            return
        }
        if let i = town(for: p), !towns[i].garrison.isEmpty, towns[i].owner != h.owner {
            // a garrisoned town: the siege resolved at once
            let t = tables
            let defenders = towns[i].garrison.compactMap { s in t?.creature(s.creature).map { Combatant(creature: $0, count: s.count) } }
            let r = QuickCombat.fight(attackers: combatants(of: h), defenders: defenders, seed: day * 31 + i)
            h.army = quickSurvivors(of: h, r.attackers)
            towns[i].garrison = r.defenders.filter { $0.alive }.map { s in Hero.Stack(creature: t?.creatures.first { $0.name == s.name }?.keyword ?? s.name, count: s.count) }
            let human = heroes.contains { $0 === h }   // Auto Play: one of the human's armies
            if r.attackerWon {
                let lost = towns[i].owned
                towns[i].owner = h.owner; towns[i].owned = human; towns[i].garrison = []
                caravansAtCapture(town: i, newOwner: h.owner)
                if lost { log.append(text("town_lost_town.misc", "The enemy has taken the town of %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name)) }
            } else if human { heroes.removeAll { $0 === h } } else { removeEnemy(h) }
            return
        }
        interact(hero: h, p)
        if let q = question { question = nil; q.yes() }
        if let c = choice { choice = nil; c.pick(0) }
        skillDialog = nil
        if let hp = heroPick { heroPick = nil; if let k = hp.enabled.firstIndex(of: true) { hp.ok(hp.heroes[k]) } }
        if let offer = chestOffer, offer.hero === h { chestOffer = nil; resources["Gold", default: 0] += offer.gold }
        if enteredTown != nil { enteredTown = nil }
        // nothing of it for the player's screen
        if scripts.messages.count > msgs { scripts.messages.removeSubrange(msgs...) }
        if floaters.count > fl { floaters.removeSubrange(fl...) }
        if sounds.count > snd { sounds.removeSubrange(snd...) }
        if log.count > lg { log.removeSubrange(lg...) }
    }
}
