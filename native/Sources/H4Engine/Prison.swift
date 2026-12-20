import Foundation

/// A hero held in a town's prison: town+0x158 is a vector of 8-byte entries {hero, player}, the
/// player being the one the hero was taken from (0x89deb0 appends it and sets hero+0x698, the
/// imprisoned flag; 0x7fe0aa / 0x7fe0b1 first clear the hero's dead flag +0x61c and its wounds
/// +0x7ec -- the remake keeps no dead or wounded heroes on the map, so a prisoner is whole).
public struct Prisoner {
    public var hero: Hero
    public var player: Int
    public init(hero: Hero, player: Int) { self.hero = hero; self.player = player }
}

extension GameState {
    /// What freeing a town's prisoners did (0x897790): the heroes let out, the ones with no room
    /// (both in the order the prison was walked: last entry first), and the human owner's notice.
    public struct PrisonRelease {
        public var freed: [Hero] = []
        public var unfreed: [Hero] = []
        public var message: String? = nil
    }

    /// t_town free prisoners (0x897790): nothing when the prison is empty or the town has no owner
    /// (vfunc +0x24 < 0). The entries are walked from the last to the first; a prisoner taken from
    /// a player of another team than the town's owner (player+0x2b8) stays. The rest go back to the
    /// player they were taken from -- to the town's owner when that player is out of the game
    /// (0x7e2d20, player+0xa8) -- by the first of:
    /// 1. the town's garrison (+0x54) when that player owns the town and it has a free place (0x63fc80, 0x7f31a0);
    /// 2. the first army of that player in the list 0x898060 builds -- the armies standing on the
    ///    town's cells [I: the visiting armies in front of the gate here] -- with a free place
    ///    (army +0x74, 0x63fc80 / 0x63faa0);
    /// 3. a new army of the hero alone placed near the town (0x8972f0: 0x51fa90, then the free cell
    ///    search 0x4fa3e0 [I: townExitCell's gate-first order]);
    /// else the hero is not freed. A freed hero leaves the prison (hero+0x698 = 0). When the owner
    /// is the human player it is told: "town_free_prisoner.misc" for the freed heroes, then
    /// "town_unfreed_prisoner_separator.misc" and "town_unfreed_prisoner.misc" for the rest, the
    /// names joined by the list formatter (0x738fd0) and %town_name the town's name.
    @discardableResult
    public func freePrisoners(town i: Int) -> PrisonRelease {
        var r = PrisonRelease()
        guard towns.indices.contains(i), !towns[i].prisoners.isEmpty, let owner = townOwner(towns[i]) else { return r }
        let ownerTeam = team(of: owner)
        let near = prisonArmies(town: i)
        for k in towns[i].prisoners.indices.reversed() {
            let p = towns[i].prisoners[k]
            guard team(of: p.player) == ownerTeam else { continue }
            let target = isEliminated(p.player) ? owner : p.player
            if release(p.hero, to: target, town: i, owner: owner, near: near) {
                towns[i].prisoners.remove(at: k)
                r.freed.append(p.hero)
            } else {
                r.unfreed.append(p.hero)
            }
        }
        if (!r.freed.isEmpty || !r.unfreed.isEmpty) && owner == map.humanColour {
            var s = ""
            if !r.freed.isEmpty {
                s = GameState.substitute(text("town_free_prisoner.misc", "You freed %hero_names from the %town_name prison!"),
                                         ["%hero_names": townList(r.freed.map(\.name)), "%town_name": towns[i].name])
            }
            if !r.unfreed.isEmpty {
                if !s.isEmpty { s += text("town_unfreed_prisoner_separator.misc", "\n") }
                s += GameState.substitute(text("town_unfreed_prisoner.misc", "Sadly, %hero_names could not be freed from the %town_name prison because there is no room for them near town.  Make room and visit the prison again."),
                                          ["%hero_names": townList(r.unfreed.map(\.name)), "%town_name": towns[i].name])
            }
            r.message = s
        }
        return r
    }

    /// The town has just changed hands (0x896830): after its "captured" event (0x896e75), unless
    /// the game is over (0x4e59b0), its prisoners are freed (0x896e90).
    func freePrisonersAtCapture(_ i: Int) {
        guard outcome == nil else { return }
        if let m = freePrisoners(town: i).message { scripts.messages.append(m) }
    }

    /// The armies 0x898060 lists for the town: those on the town's cells (its model's footprint,
    /// vfunc +0x1c) [I: and those in front of its gate, where the remake's visitors stand], any player's.
    func prisonArmies(town i: Int) -> [Hero] {
        let z = towns[i].z
        var cells: [(Int, Int)] = []
        if let p = townPlaced(i) {
            for dx in 0..<p.sprite.footprint.w { for dy in 0..<p.sprite.footprint.h { cells.append((p.cellX + dx, p.cellY + dy)) } }
        }
        var out: [Hero] = []
        for c in cells + townEntryNeighbours(i) {
            for h in heroes + enemyHeroes where h.z == z && h.boat == nil && h.x == c.0 && h.y == c.1 && !out.contains(where: { $0 === h }) { out.append(h) }
        }
        if let v = townVisitor, v.town == i, heroes.contains(where: { $0 === v.hero }), !out.contains(where: { $0 === v.hero }) { out.insert(v.hero, at: 0) }
        return out
    }

    private func release(_ hero: Hero, to target: Int, town i: Int, owner: Int, near: [Hero]) -> Bool {
        hero.owner = target
        hero.companions = []; hero.army = []; hero.path = []; hero.plan = []; hero.target = nil
        hero.z = towns[i].z
        // 1. the garrison (0x63fc80 on town+0x54, then 0x7f31a0)
        if target == owner, garrisonCount(i) < GameState.rowSlots {
            var row = garrisonSlots(i)
            if let k = row.firstIndex(where: { $0 == nil }) {
                row[k] = .hero(hero)
                hero.x = towns[i].x; hero.y = towns[i].y
                setGarrison(i, row)
                return true
            }
        }
        // 2. an army of the player at the town with a free place (army +0x74)
        for a in near where a.owner == target {
            var row = armySlots(a)
            guard let k = row.firstIndex(where: { $0 == nil }) else { continue }
            row[k] = .hero(hero)
            setArmy(a, row)
            return true
        }
        // 3. a new army near the town (0x8972f0); none when no cell is free
        guard let (x, y) = townExitCell(i) else { return false }
        hero.x = x; hero.y = y; hero.rowKeys = []
        hero.maxMovement = armyMovement(hero); hero.movement = min(hero.movement, hero.maxMovement)   // [I: the hero keeps what it had left]
        if target == map.humanColour { hero.listRank = nextListRank(); heroes.insert(hero, at: 0) } else { place(enemy: hero) }
        return true
    }
}
