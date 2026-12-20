import Foundation

/// The other players' heroes and battles between heroes (heroes4.exe 0x80eb70 / 0x7fd530 /
/// 0x7fe8a0): the moving army attacks from the bottom left; the winner's living heroes share the
/// loser's casualties' experience (creatures' Experience x killed, (level + 1) x 100 per hero,
/// divided by the difficulty for a human winner), weighted by level + 2; the loser's artifacts
/// are the winner's spoils (Booty.swift); the loser's heroes are taken prisoner.
extension GameState {
    public func enemyAt(_ x: Int, _ y: Int) -> Hero? { enemyHeroes.first { $0.z == level && $0.x == x && $0.y == y } }

    /// The battlefield of a fight in which an army is aboard a ship (0x62bf60 -> 0x62af00, each
    /// side's ship from its creature array, vtable+0x18 = army +0xc8, -1 on land): the preset maps
    /// in the exe's list order. One ship -- an army on the shore against one aboard, or a ship
    /// against a stack -- fights on that ship's deck, battlefield_preset_map.<alignment>.single
    /// (0x62a050); two ships lie side by side, the defender's <alignment>.upper first, then the
    /// attacker's <alignment>.lower drawn over it (0x629e60 / 0x629c70; 0x62b04c appends the
    /// second handle first). Both armies then stand in formation 5 (0x62d987). The names run
    /// Life, Order, Death, Chaos, Nature, Might (0x628300); any other alignment builds
    /// "netural.<kind>", a name no archive holds, so that ship adds no deck (the empty handle is
    /// skipped) -- the neutral.* files are never used; with no deck at all the field is open water.
    /// nil: no ship, the land field of the terrain.
    public static func shipField(attacker: String?, defender: String?) -> [String]? {
        let names = ["life": "Life", "order": "Order", "death": "Death", "chaos": "Chaos", "nature": "Nature", "might": "Might"]
        func deck(_ a: String?, _ kind: String) -> [String] { a.flatMap { names[$0.lowercased()] }.map { ["\($0).\(kind)"] } ?? [] }
        switch (attacker, defender) {
        case (nil, nil): return nil
        case let (a?, d?): return deck(d, "upper") + deck(a, "lower")
        case let (a?, nil): return deck(a, "single")
        case let (nil, d?): return deck(d, "single")
        }
    }

    /// An enemy army on the map: its cell blocks the way.
    public func place(enemy h: Hero) {
        enemyHeroes.append(h)
        if h.z < passabilities.count { passabilities[h.z].block(h.x, h.y) }
    }
    func removeEnemy(_ h: Hero) {
        enemyHeroes.removeAll { $0 === h }
        if h.z < passabilities.count { passabilities[h.z].free(h.x, h.y) }
    }

    /// Walk up to an enemy army and attack it: the first click plans, a click on the army the
    /// route leads to goes -- next to it too (0x4f5c80: its route is the one step onto it).
    func attack(_ e: Hero, with hero: Hero) {
        if GameState.adjacent((hero.x, hero.y), (e.x, e.y)) {
            if hero.attackTarget === e, hero.plan.isEmpty {   // an empty walk list: face it, then the attack (0x544ce0, 0x522560)
                hero.attackTarget = nil; face(hero, toward: (e.x, e.y)); armyReached(hero, enemy: e); pendingHeroBattle = (hero, e); moveEnded(hero)
            }
            else { hero.plan = []; hero.attackTarget = e; hero.target = nil; hero.tradeTarget = nil }
            return
        }
        let cells = (-1...1).flatMap { dx in (-1...1).map { dy in (e.x + dx, e.y + dy) } }.filter { $0 != (e.x, e.y) && isVacant($0, for: hero) }
        var best: [(x: Int, y: Int)]? = nil, bestN = Int.max
        for c in cells { if let p = passability.path(from: (hero.x, hero.y), to: c, afloat: hero.boat != nil), p.count < bestN { best = p; bestN = p.count } }
        guard let route = best else { return }
        if hero.attackTarget === e, !hero.plan.isEmpty { hero.path = hero.plan; hero.plan = []; hero.progress = 0; return }
        hero.plan = route; hero.attackTarget = e; hero.target = nil
    }

    /// Experience shared by an army's living heroes: by level + 2 each, or equally (0x641310).
    public func share(_ n: Int, among hs: [Hero], equally: Bool = false) {
        var remaining = n
        var w = hs.reduce(0) { $0 + (equally ? 1 : $1.level + 2) }
        for h in hs {
            let wi = equally ? 1 : h.level + 2
            guard w > 0 else { break }
            let part = Int((Double(wi) * Double(remaining) / Double(w)).rounded())
            remaining -= part; w -= wi
            giveExperience(part, toOnly: h)
        }
    }

    /// A battle between heroes is over: `won` for the player's army. `army` / `enemyArmy` are the
    /// survivors, `value` the experience of the loser's casualties.
    public func finishHeroBattle(hero: Hero, enemy: Hero, won: Bool, army: [Hero.Stack], enemyArmy: [Hero.Stack], value: Int) {
        if let td = townDefence, td.defender === hero {
            finishTownDefence(td.town, defender: hero, attacker: enemy, won: won, garrison: army, attackerArmy: enemyArmy, value: value); return
        }
        clearBattleEffects(hero)
        let mine = hero.members, theirs = enemy.members
        if won { recordBattleWin(colour: map.humanColour, winnerValue: armyValue(hero), loserValue: armyValue(enemy)) }
        else { recordBattleWin(colour: enemy.owner, winnerValue: armyValue(enemy), loserValue: armyValue(hero)) }
        // the beaten army's artifacts (0x7fde50) are the winner's spoils: the human's dialog, or the
        // computer's booty at once (0x7fdb96)
        let waits: Bool
        if won {
            hero.army = army
            share(value + theirs.reduce(0) { $0 + ($1.level + 1) * 100 }, among: mine)
            waits = awardSpoils(takeSpoils(from: enemy), to: hero, human: true, heroBattle: true)
            removeEnemy(enemy)
            log.append("\(enemy.name)'s army is destroyed; \(theirs.map { $0.name }.joined(separator: ", ")) taken prisoner")
        } else {
            enemy.army = enemyArmy
            share(value + mine.reduce(0) { $0 + ($1.level + 1) * 100 }, among: theirs)
            waits = awardSpoils(takeSpoils(from: hero), to: enemy, human: false, heroBattle: true)
            heroes.removeAll { $0 === hero }
            log.append("\(hero.name)'s army is destroyed")
        }
        refreshMovement(hero)
        pendingHeroBattle = nil
        if !waits { afterHeroBattle() }
    }
    /// A computer army attacks one of the player's towns that holds a garrison: the player fights
    /// it (as when a computer army attacks one of his armies, aiAttacking), the garrison -- its
    /// heroes leading, its creatures -- gathered into one army for the battle. Never a quick
    /// result the player does not see. [inferred from play: the original always opens the combat
    /// for the town's defender; the walls of a defended siege are not drawn here yet]
    func defendTown(_ i: Int, against attacker: Hero) {
        let hs = towns[i].garrisonHeroes
        let lead: Hero = hs.first ?? { let d = Hero(actor: "", x: 0, y: 0, movement: 0); d.heroless = true; d.name = towns[i].name; return d }()
        lead.companions = Array(hs.dropFirst())
        lead.army = towns[i].garrison.filter { $0.count > 0 }
        lead.owner = map.humanColour; lead.z = towns[i].z
        lead.x = attacker.x; lead.y = attacker.y   // (the battlefield's terrain: where the attacker stands)
        refreshHeroless(lead)
        face(attacker, toward: (towns[i].x, towns[i].y))
        attacker.animState = "attack"; attacker.animFrame = 0
        townDefence = (lead, i)
        pendingHeroBattle = (lead, attacker); aiAttacking = true
        log.append("\(attacker.name.isEmpty ? "An enemy army" : attacker.name) attacks \(towns[i].name)!")
    }

    /// The battle for one of the player's towns is over (defendTown): won, the garrison keeps its
    /// survivors and the attacker is destroyed; lost, the attacker takes the town, the garrison's
    /// heroes taken prisoner and their artifacts its spoils.
    func finishTownDefence(_ i: Int, defender d: Hero, attacker e: Hero, won: Bool, garrison: [Hero.Stack], attackerArmy: [Hero.Stack], value: Int) {
        clearBattleEffects(d)
        let mine = d.members, theirs = e.members
        d.companions = []; d.army = []   // the garrison's heroes go back to the town
        if won {
            recordBattleWin(colour: map.humanColour, winnerValue: armyValue(garrison) + mine.reduce(0) { $0 + 100 * ($1.level + 1) }, loserValue: armyValue(e))
            towns[i].garrison = garrison
            share(value + theirs.reduce(0) { $0 + ($1.level + 1) * 100 }, among: mine)
            giveLoot(takeSpoils(from: e), to: d)   // (heroless: to its backpack, lost with it)
            removeEnemy(e)
            log.append("\(towns[i].name) holds; the enemy's army is destroyed")
        } else {
            recordBattleWin(colour: e.owner, winnerValue: armyValue(e), loserValue: armyValue(towns[i].garrison) + mine.reduce(0) { $0 + 100 * ($1.level + 1) })
            e.army = attackerArmy
            share(value + mine.reduce(0) { $0 + ($1.level + 1) * 100 }, among: theirs)
            var loot: [Int] = []
            for h in mine { loot += h.equipped.compactMap { $0 } + h.backpack; h.equipped = Array(repeating: nil, count: h.equipped.count); h.backpack = [] }
            giveLoot(loot, to: e)
            towns[i].garrison = []; towns[i].garrisonHeroes = []
            towns[i].owner = e.owner; towns[i].owned = false
            caravansAtCapture(town: i, newOwner: e.owner)
            log.append(text("town_lost_town.misc", "The enemy has taken the town of %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name))
        }
        refreshMovement(e)
        townDefence = nil
        pendingHeroBattle = nil
        afterHeroBattle()
    }

    /// After a battle (0x4d7800): the end check, the continuous events (0x4ddf30), the end check.
    func afterHeroBattle() {
        checkScenario()
        runContinuous()
        checkScenario()
    }

    /// A siege is over (0x8965e0): won, the town is the player's (a hero is needed, and there is
    /// one), its garrison gone; lost, the defenders keep their survivors and the army is beaten.
    public func finishSiege(hero: Hero, town i: Int, won: Bool, army: [Hero.Stack], garrison: [Hero.Stack], value: Int) {
        clearBattleEffects(hero)
        let defenders = armyValue(towns[i].garrison) + towns[i].garrisonHeroes.reduce(0) { $0 + 100 * ($1.level + 1) }
        if won { recordBattleWin(colour: map.humanColour, winnerValue: armyValue(hero), loserValue: defenders) }
        else if let o = townOwner(towns[i]) { recordBattleWin(colour: o, winnerValue: defenders, loserValue: armyValue(hero)) }
        if won {
            hero.army = army
            share(value, among: hero.members)
            towns[i].garrison = []
            let previous = towns[i].owner
            towns[i].owned = true; towns[i].owner = map.humanColour
            caravansAtCapture(town: i, newOwner: map.humanColour)
            log.append(text("town_captured_town.misc", "You have captured %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name))
            runTownEvent(i, slot: 1, previousOwner: previous, hero: hero)
        } else {
            towns[i].garrison = garrison
            runTownEvent(i, slot: 2, hero: hero)   // "attack repelled"
            heroes.removeAll { $0 === hero }
            log.append("\(hero.name)'s army is destroyed at \(towns[i].name)")
        }
        refreshMovement(hero)
        pendingSiege = nil
        checkScenario()
    }
}
