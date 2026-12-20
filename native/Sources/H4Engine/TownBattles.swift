import Foundation

/// Battles for towns. An army that uses a town of another side (t_town 0x896480, the human's and
/// the computer's alike): a town whose garrison -- its creature array +0x54, heroes and creatures
/// -- is empty (0x63fcb0) is simply captured (0x896830); otherwise the garrison defends it as the
/// defending army of a combat context (0x80eb70: the attacker, the garrison, the town as +0xc4)
/// started by 0x80a080. There, with a local human on either side the combat window opens (a
/// human defender's too, 0x80a786); two computer sides (or a computer and the neutrals) fight it
/// out by quick combat (0x80a596 -> t_quick_combat 0x8462f0 / 0x848660), the computer side
/// against the neutrals with the difficulty's damage factor (0x80a618).
extension GameState {
    /// A computer army's attack on one of the player's towns, fought by the player as the
    /// defender (side 1) of a siege: `garrison` is the town's garrison gathered into one army.
    public struct TownDefence {
        public let town: Int
        public let garrison: Hero
        public let attacker: Hero
    }

    /// The town's garrison as one army (0x896480 hands the town's creature array to the battle):
    /// its first hero leads with the others as companions, else a heroless army in the town's name;
    /// the creature stacks as its army, a heroless garrison's backpack its stacks' (Town.
    /// garrisonBackpack). Undone by `scatterGarrison`; a save in between keeps the town as it was.
    public func gatherGarrison(_ i: Int) -> Hero {
        if let g = gatheredGarrison, g.town == i { return g.lead }
        scatterGarrison()
        let hs = towns[i].garrisonHeroes
        let lead: Hero
        if let first = hs.first { lead = first } else {
            lead = Hero(actor: "", x: towns[i].x, y: towns[i].y, movement: 0)
            lead.heroless = true; lead.name = towns[i].name; lead.z = towns[i].z
            lead.owner = townOwner(towns[i]) ?? -1
            lead.backpack = towns[i].garrisonBackpack; towns[i].garrisonBackpack = []
        }
        gatheredGarrison = (i, lead, lead.companions, lead.army)
        lead.companions = Array(hs.dropFirst())
        lead.army = towns[i].garrison.filter { $0.count > 0 }
        refreshHeroless(lead)
        return lead
    }

    /// The gathered garrison goes back to its town: its heroes to their places, a heroless
    /// garrison's backpack to the town's stacks.
    func scatterGarrison() {
        guard let g = gatheredGarrison else { return }
        gatheredGarrison = nil
        if g.lead.heroless {
            if towns.indices.contains(g.town) { towns[g.town].garrisonBackpack += g.lead.backpack }
            g.lead.backpack = []
        } else { g.lead.companions = g.companions; g.lead.army = g.army }
    }

    /// A garrison hero as a save keeps it: the gathered garrison's leader without the garrison.
    func garrisonState(_ h: Hero) -> SaveGame.HeroState {
        var s = SaveGame.state(of: h)
        if let g = gatheredGarrison, g.lead === h { s.companions = g.companions.map { SaveGame.state(of: $0) }; s.army = g.army.map { SaveGame.Stack($0) } }
        return s
    }

    /// The town's stacks' backpack as a save keeps it (a gathered heroless garrison carries it).
    func savedGarrisonBackpack(_ t: Town) -> [Int]? {
        var b = t.garrisonBackpack
        if let g = gatheredGarrison, g.lead.heroless, towns.indices.contains(g.town), towns[g.town].x == t.x, towns[g.town].y == t.y, towns[g.town].z == t.z { b += g.lead.backpack }
        return b.isEmpty ? nil : b
    }

    /// What the garrison's creature stacks carry, taken with the beaten garrison's spoils (0x7fde50
    /// walks every slot); a gathered heroless garrison carries it itself (takeSpoils).
    func takeStackSpoils(_ i: Int) -> [Int] {
        let out = towns[i].garrisonBackpack
        towns[i].garrisonBackpack = []
        return out
    }

    /// Is anything in the town to defend it (0x63fcb0 on the creature array: heroes count)?
    public func townGarrisoned(_ i: Int) -> Bool {
        towns[i].garrison.contains { $0.count > 0 } || !towns[i].garrisonHeroes.isEmpty
    }

    /// A computer army attacks one of the player's garrisoned towns (0x896480 -> 0x80a080 with a
    /// local human defender, 0x80a786): the combat window opens with the town's walls, the player
    /// commanding the garrison inside them. [The human's Quick Combat option would resolve it at
    /// once with the quick-combat results dialog (0x7c9100 -> 0x80a596); the remake has no such
    /// dialog, so the battle always opens.]
    func defendTown(_ i: Int, against attacker: Hero) {
        let g = gatherGarrison(i)
        face(attacker, toward: (towns[i].x, towns[i].y))
        attacker.animState = "attack"; attacker.animFrame = 0
        let d = TownDefence(town: i, garrison: g, attacker: attacker)
        townDefence = d; pendingTownDefence = d
        log.append("\(attacker.name.isEmpty ? "An enemy army" : attacker.name) attacks \(towns[i].name)!")
    }

    /// Where the town's garrison may surrender to (0x7e6740 -> 0x7e4410 for side 1): another town
    /// of the player's, the nearest; none when the town under attack is his only one ("town_too_
    /// close.combat": too close to the battle, 0x7e6d96). Retreat is never possible for a town's
    /// defenders (+0xc4, 0x7e67ce: "no_retreat_from_town.combat").
    public func defenceSurrenderTown() -> Int? {
        guard let d = townDefence else { return nil }
        let t = towns[d.town]
        return towns.indices.filter { $0 != d.town && towns[$0].owned }.min { a, b in
            let da = (towns[a].x - t.x) * (towns[a].x - t.x) + (towns[a].y - t.y) * (towns[a].y - t.y)
            let db = (towns[b].x - t.x) * (towns[b].x - t.x) + (towns[b].y - t.y) * (towns[b].y - t.y)
            return da < db
        }
    }

    /// The battle for one of the player's towns is over (the close 0x571db0 -> 0x7fcdb0, then
    /// the town's siege end). `won`: the garrison held; `garrison` / `attackerArmy` the
    /// survivors, `value` the experience of the loser's casualties. Held: the town keeps its
    /// survivors, the attacker is destroyed and its artifacts are the player's spoils (the
    /// "Spoils of War" dialog with the garrison's ring row, booty_spec §1). Lost: the attacker
    /// takes the town, the garrison's heroes are taken and their artifacts (and its stacks') are
    /// the computer's at once. Surrendered (`surrenderedTo`): the gold is paid, the garrison --
    /// heroes and survivors -- leaves for that town, standing at its gate, and the town falls.
    public func finishTownDefence(won: Bool, garrison survivors: [Hero.Stack], attackerArmy: [Hero.Stack], value: Int, surrenderedTo: Int? = nil) {
        guard let d = townDefence else { return }
        townDefence = nil; pendingTownDefence = nil
        let i = d.town, g = d.garrison, e = d.attacker
        clearBattleEffects(g)
        let mine = g.members, theirs = e.members
        let garrisonValue = armyValue(towns[i].garrison) + mine.reduce(0) { $0 + 100 * ($1.level + 1) }
        if won {
            recordBattleWin(colour: map.humanColour, winnerValue: armyValue(survivors) + mine.reduce(0) { $0 + 100 * ($1.level + 1) }, loserValue: armyValue(e))
            towns[i].garrison = survivors; g.army = survivors
            share(value + theirs.reduce(0) { $0 + ($1.level + 1) * 100 }, among: mine)
            let spoils = takeSpoils(from: e)
            removeEnemy(e)
            log.append("\(towns[i].name) holds; the enemy's army is destroyed")
            refreshMovement(e)
            if awardSpoils(spoils, to: g, human: true, heroBattle: true) { booty?.garrisonOf = i; return }   // the dialog closes it
            scatterGarrison()
            afterHeroBattle()
            return
        }
        recordBattleWin(colour: e.owner, winnerValue: armyValue(e), loserValue: garrisonValue)
        e.army = attackerArmy
        if let k = surrenderedTo {
            // the surrendering garrison returns to that town (0x579a30; "player_surrenders.combat"):
            // the gathered army, its heroes and survivors, stands at the gate
            gatheredGarrison = nil
            g.army = survivors; refreshHeroless(g)
            g.owner = map.humanColour; g.z = towns[k].z
            if let p = scenes[towns[k].z].placed.first(where: { $0.category == "castle" && $0.cellX == towns[k].x && $0.cellY == towns[k].y }) {
                let back = level; level = towns[k].z
                if let c = gateCells(p).first(where: { isVacant($0, for: g) && enemyAt($0.0, $0.1) == nil }) ?? freeCell(near: gateCells(p)[0].0, gateCells(p)[0].1) { g.x = c.0; g.y = c.1 }
                level = back
            }
            g.home = (g.x, g.y); g.path = []; g.plan = []; g.target = nil
            g.listRank = nextListRank()
            heroes.append(g)
            if g.z < passabilities.count { passabilities[g.z].block(g.x, g.y) }
            refreshMovement(g); g.movement = 0
            towns[i].garrisonHeroes = []
        } else {
            share(value + mine.reduce(0) { $0 + ($1.level + 1) * 100 }, among: theirs)
            _ = awardSpoils(takeSpoils(from: g) + takeStackSpoils(i), to: e, human: false, heroBattle: true)   // a computer winner: booty at once (0x7fdb96)
            scatterGarrison()
            towns[i].garrisonHeroes = []
        }
        towns[i].garrison = []
        towns[i].owner = e.owner; towns[i].owned = false
        caravansAtCapture(town: i, newOwner: e.owner)
        log.append(text("town_lost_town.misc", "The enemy has taken the town of %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name))
        refreshMovement(e)
        afterHeroBattle()
    }

    /// An army attacks a town of another side that a computer player (or the neutrals) holds,
    /// out of the player's sight (0x80a080 with no human side: quick combat 0x80a596): the
    /// garrison's heroes and creatures against the attacker; the computer side against the
    /// neutrals strikes with the difficulty's factor (0x80a618: 1.0 / 1.3 / 1.37 / 1.44 / 1.5),
    /// two computer players fight even. The beaten army's artifacts are the winner's at once
    /// (0x7fcdb0 -> 0x7fb560); a won town changes hands (0x8965e0).
    func quickTownBattle(_ i: Int, attacker h: Hero) {
        let human = heroes.contains { $0 === h }   // Auto Play: one of the human's armies
        let g = gatherGarrison(i)
        let defenders = combatants(of: g)
        let owner = townOwner(towns[i])
        var factors: (Double, Double) = (1, 1)
        if !human, owner == nil { factors = (Double([Float(1.0), 1.3, 1.37, 1.44, 1.5][min(4, max(0, difficulty))]), 1) }
        let r = QuickCombat.fight(attackers: combatants(of: h), defenders: defenders, seed: day * 31 + i, factors: factors)
        h.army = quickSurvivors(of: h, r.attackers)
        let kept = quickSurvivors(of: g, r.defenders)
        if r.attackerWon {
            giveLoot(takeSpoils(from: g) + takeStackSpoils(i), to: h)
            scatterGarrison()
            let lost = towns[i].owned
            towns[i].garrison = []; towns[i].garrisonHeroes = []
            towns[i].owner = h.owner; towns[i].owned = human
            caravansAtCapture(town: i, newOwner: h.owner)
            if lost { log.append(text("town_lost_town.misc", "The enemy has taken the town of %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name)) }
        } else {
            g.army = kept; towns[i].garrison = kept
            giveLoot(takeSpoils(from: h), to: g)
            scatterGarrison()
            if human { heroes.removeAll { $0 === h } } else { removeEnemy(h) }
        }
    }
}
