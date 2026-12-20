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
        gatheredGarrison = (i, lead, lead.companions, lead.army, lead.rowKeys)
        lead.companions = Array(hs.dropFirst())
        lead.army = towns[i].garrison.filter { $0.count > 0 }
        lead.rowKeys = towns[i].rowKeys   // the garrison's own slots: the siege deploys by them (0x62df10)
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
        } else { g.lead.companions = g.companions; g.lead.army = g.army; g.lead.rowKeys = g.rowKeys }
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
    /// local human defender, 0x80a786): the town's "attacked" event, then the combat window opens
    /// with the town's walls, the player commanding the garrison inside them -- or, with his
    /// Quick Combat option (0x7c9100), the quick rules settle it and only the results dialog
    /// shows (the combat screen's quickNext, 0x80a596 -> 0x848770).
    func defendTown(_ i: Int, against attacker: Hero) {
        let g = gatherGarrison(i)
        face(attacker, toward: (towns[i].x, towns[i].y))
        attacker.animState = "attack"; attacker.animFrame = 0
        runTownEvent(i, slot: 0, hero: attacker)   // "attacked" (0x896480 -> 0x89cb80 before the battle)
        let d = TownDefence(town: i, garrison: g, attacker: attacker)
        townDefence = d; pendingTownDefence = d
        log.append("\(attacker.name.isEmpty ? "An enemy army" : attacker.name) attacks \(towns[i].name)!")
    }

    /// Why a battle's side may not leave the field (0x7e6740's reasons, +0x74 retreat / +0x7c
    /// surrender): 3 a town's defenders cannot retreat; from 0x7e4410's search 4 every path is
    /// blocked, 5 the enemy blocks them, 6 the only town is too close, 7 no town.
    public enum EscapeRefusal: Int { case fromTown = 3, blocked = 4, blockedByEnemy = 5, tooClose = 6, noTown = 7 }

    /// The town a side leaves the field for (0x7e4410, called by 0x7e6740 with the side's army,
    /// the battle's town excluded, the path check on and a minimum distance of 10): every town of
    /// the player's and of his allies' (+0x640 players with the same team +0x2b8), but the
    /// battle's own; the distance squared dx² + dy², plus |dz| << 16 for another level; one
    /// closer than 10 only marks "too close"; of the rest the nearest (the later of equally near
    /// ones) whose gate the army can reach -- else "blocked by the enemy" when an army of another
    /// side stands there, else "blocked". [The exe's reach test is a path search from the gate
    /// (0x7e4c60 / 0x7e43c0 / 0x4f9ea0); here a gate cell free of walls and armies, inferred.]
    public func escapeTown(colour: Int, at p: (x: Int, y: Int, z: Int), excluding battleTown: Int?, army: Hero?) -> (town: Int?, refusal: EscapeRefusal?) {
        var best: Int? = nil, bestD = 0
        var tooClose = false, blocked = false, byEnemy = false
        let side = team(of: colour)
        for k in towns.indices where k != battleTown {
            guard let o = townOwner(towns[k]), o == colour || team(of: o) == side else { continue }
            let dx = towns[k].x - p.x, dy = towns[k].y - p.y
            let d = dx * dx + dy * dy + abs((towns[k].z - p.z) << 16)
            if d < 10 * 10 { tooClose = true; continue }
            if best != nil, d > bestD { continue }
            if army != nil {
                switch gateState(k, for: army!) {
                case .open: break
                case .enemy: byEnemy = true; continue
                case .closed: blocked = true; continue
                }
            }
            best = k; bestD = d
        }
        if let b = best { return (b, nil) }
        return (nil, byEnemy ? .blockedByEnemy : blocked ? .blocked : tooClose ? .tooClose : .noTown)
    }

    private enum GateState { case open, closed, enemy }
    /// Can the army stand at the town's gate: a gate cell passable and free of other armies; an
    /// army of another team on one of them blocks it as the enemy's.
    private func gateState(_ k: Int, for army: Hero) -> GateState {
        let t = towns[k]
        guard t.z < scenes.count, t.z < passabilities.count,
              let p = scenes[t.z].placed.first(where: { $0.category == "castle" && $0.cellX == t.x && $0.cellY == t.y }) else { return .open }
        var enemy = false
        for c in gateCells(p) {
            let there = (heroes + enemyHeroes).first { $0 !== army && $0.z == t.z && standingCell($0) == c }
            if let o = there { if team(of: o.owner) != team(of: army.owner) { enemy = true }; continue }
            if passabilities[t.z].isFree(c.0, c.1) { return .open }
        }
        return enemy ? .enemy : .closed
    }

    /// Where the town's garrison may surrender to (0x7e6740 for side 1 -> escapeTown with the
    /// town under attack excluded); the refusal when there is none.
    public func defenceSurrenderTown() -> (town: Int?, refusal: EscapeRefusal?) {
        guard let d = townDefence else { return (nil, .noTown) }
        let t = towns[d.town]
        return escapeTown(colour: townOwner(t) ?? map.humanColour, at: (t.x, t.y, t.z), excluding: d.town, army: d.garrison)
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
            takePrisoners(theirs, loser: e.owner, winner: map.humanColour, winnerHasHeroes: !mine.isEmpty, siegeTown: i, at: (e.x, e.y))
            log.append("\(towns[i].name) holds; the enemy's army is destroyed")
            refreshMovement(e)
            runTownEvent(i, slot: 2, hero: e)   // "attack repelled" (0x8965e0: codes 0...3)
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
            takePrisoners(mine, loser: map.humanColour, winner: e.owner, winnerHasHeroes: !theirs.isEmpty, siegeTown: i, at: (towns[i].x, towns[i].y))
        }
        towns[i].garrison = []
        let previous = towns[i].owner ?? map.humanColour
        towns[i].owner = e.owner; towns[i].owned = false
        caravansAtCapture(town: i, newOwner: e.owner)
        log.append(text("town_lost_town.misc", "The enemy has taken the town of %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name))
        refreshMovement(e)
        runTownEvent(i, slot: 1, previousOwner: previous, hero: e)   // "captured" (0x896830)
        freePrisonersAtCapture(i)
        afterHeroBattle()
    }

    /// An army attacks a town of another side that a computer player (or the neutrals) holds,
    /// out of the player's sight (0x80a080 with no human side: quick combat 0x80a596): the
    /// garrison's heroes and creatures against the attacker; the computer side against the
    /// neutrals strikes with the difficulty's factor (0x80a618: 1.0 / 1.3 / 1.37 / 1.44 / 1.5),
    /// two computer players fight even. As for every battle: the town's "attacked" event first
    /// (0x896480 -> 0x89cb80 slot 0); the winner's heroes share the loser's value (creatures'
    /// experience x count, (level + 1) x 100 per hero; 0x7fe790), the beaten army's artifacts are
    /// the winner's at once (0x7fcdb0 -> 0x7fb560), its heroes go to a prison (0x7fde50); then the
    /// town changes hands with its "captured" event (0x896830, slot 1) or keeps its garrison with
    /// "attack repelled" (0x8965e0, slot 2).
    func quickTownBattle(_ i: Int, attacker h: Hero) {
        let human = heroes.contains { $0 === h }   // Auto Play: one of the human's armies
        runTownEvent(i, slot: 0, hero: h)
        let g = gatherGarrison(i)
        let defenders = combatants(of: g)
        let owner = townOwner(towns[i])
        let attackerValue = armyValue(h), garrisonValue = armyValue(towns[i].garrison) + g.members.reduce(0) { $0 + 100 * ($1.level + 1) }
        var factors: (Double, Double) = (1, 1)
        if !human, owner == nil { factors = (Double([Float(1.0), 1.3, 1.37, 1.44, 1.5][min(4, max(0, difficulty))]), 1) }
        let r = QuickCombat.fight(attackers: combatants(of: h), defenders: defenders, seed: day * 31 + i, factors: factors)
        h.army = quickSurvivors(of: h, r.attackers)
        let kept = quickSurvivors(of: g, r.defenders)
        let mine = h.members, theirs = g.members
        if r.attackerWon {
            recordBattleWin(colour: h.owner, winnerValue: armyValue(h), loserValue: garrisonValue)
            share(garrisonValue, among: mine)
            giveLoot(takeSpoils(from: g) + takeStackSpoils(i), to: h)
            scatterGarrison()
            takePrisoners(theirs, loser: owner, winner: h.owner, winnerHasHeroes: !mine.isEmpty, siegeTown: i, at: (towns[i].x, towns[i].y))
            let lost = towns[i].owned
            towns[i].garrison = []; towns[i].garrisonHeroes = []
            towns[i].owner = h.owner; towns[i].owned = human
            caravansAtCapture(town: i, newOwner: h.owner)
            if lost { log.append(text("town_lost_town.misc", "The enemy has taken the town of %town_name.").replacingOccurrences(of: "%town_name", with: towns[i].name)) }
            runTownEvent(i, slot: 1, previousOwner: owner, hero: h)
            freePrisonersAtCapture(i)
        } else {
            if let o = owner { recordBattleWin(colour: o, winnerValue: armyValue(kept), loserValue: attackerValue) }
            g.army = kept; towns[i].garrison = kept
            share(attackerValue, among: theirs)
            giveLoot(takeSpoils(from: h), to: g)
            scatterGarrison()
            takePrisoners(mine, loser: h.owner, winner: owner, winnerHasHeroes: !theirs.isEmpty, siegeTown: i, at: (h.x, h.y))
            if human { heroes.removeAll { $0 === h } } else { removeEnemy(h) }
            runTownEvent(i, slot: 2, hero: h)
        }
    }

    /// The beaten army's heroes after a defeat (0x7fde50 for result codes 0 and 4, after its
    /// artifacts were collected as the winner's spoils): an army of no player (the neutrals) just
    /// loses them. Otherwise they go to a prison (0x89deb0: town +0x158, hero +0x698 set): the
    /// battle's town (context +0xc4) when the winning army has heroes (0x63fa40) or its owner
    /// holds that town (the neutrals' town for a neutral garrison), else the winner's town nearest the battle (straight-line distance,
    /// 0x7fdf7f; the later of equally near ones); a winner of no player, or one with no town,
    /// takes none (the heroes are lost with their army). The heroes held are named to a human
    /// winner or loser: "combat_results_prisoner.misc" (0x7fbe40).
    func takePrisoners(_ captives: [Hero], loser: Int?, winner: Int?, winnerHasHeroes: Bool, siegeTown: Int?, at p: (x: Int, y: Int)) {
        guard let loser = loser, !captives.isEmpty else { return }
        var held: Int? = nil
        if let s = siegeTown, towns.indices.contains(s), winnerHasHeroes || townOwner(towns[s]) == winner { held = s }   // (the neutrals' too: -1 == -1)
        else if let w = winner {
            var best = 99_999_999.0   // (0x7fdf6d: the double 0x4197d783fc000000)
            for k in towns.indices where townOwner(towns[k]) == w {
                let dx = Double(towns[k].x - p.x), dy = Double(towns[k].y - p.y)
                let d = (dx * dx + dy * dy).squareRoot()
                if d <= best { best = d; held = k }
            }
        }
        guard let t = held else { return }
        for c in captives { c.companions = []; c.army = []; c.path = []; c.plan = []; c.target = nil }
        towns[t].prisoners += captives.map { Prisoner(hero: $0, player: loser) }   // {hero, the beaten player} (0x7fe0d0)
        if winner == map.humanColour || loser == map.humanColour {
            scripts.messages.append(GameState.substitute(text("combat_results_prisoner.misc", "The following heroes are held in the %town prison: %heroes."),
                                                         ["%town": towns[t].name, "%heroes": captives.map(\.name).joined(separator: ", ")]))
        }
    }
}
