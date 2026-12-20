import XCTest
@testable import H4Engine

/// Battles for towns (TownBattles.swift, t_town 0x896480 -> 0x80a080): a computer army attacking
/// one of the player's garrisoned towns opens a siege the player fights as the defender (side 1)
/// with the town's whole garrison, heroes included; the outcome lands on the town; the battle can
/// be saved; computer-against-computer town battles are quick combats of the whole garrison.
final class TownDefenceTests: XCTestCase {
    var strong = "", weak = ""
    func setUp(_ g: GameState, heroes n: Int = 0, skip: Int? = nil) throws -> (Hero, Int, MapScene.Placed) {
        guard let e = g.enemyHeroes.first,
              let i = g.towns.indices.first(where: { g.towns[$0].owner != e.owner && $0 != skip && placed(g, $0) != nil }),
              let p = placed(g, i),
              let s = g.tables?.creatures.filter({ $0.expansion == 0 }).max(by: { $0.level < $1.level })?.keyword,
              let w = g.tables?.creatures.filter({ $0.expansion == 0 }).min(by: { $0.level < $1.level })?.keyword else { throw XCTSkip("no setup") }
        strong = s; weak = w
        g.towns[i].owned = true; g.towns[i].owner = g.map.humanColour
        g.towns[i].garrison = [Hero.Stack(creature: weak, count: 7)]
        g.towns[i].garrisonHeroes = (0..<n).map { k in
            let h = Hero(actor: "hero.life_fighter_male", x: g.towns[i].x, y: g.towns[i].y); h.name = "Keeper \(k)"; h.owner = g.map.humanColour
            h.equipped = Array(repeating: nil, count: 14); h.backpack = [10 + k]
            return h
        }
        g.towns[i].garrisonBackpack = []
        e.army = [Hero.Stack(creature: strong, count: 50)]
        return (e, i, p)
    }
    func placed(_ g: GameState, _ i: Int) -> MapScene.Placed? {
        g.scenes[g.towns[i].z].placed.first { $0.category == "castle" && $0.cellX == g.towns[i].x && $0.cellY == g.towns[i].y }
    }
    func has(_ h: Hero, _ a: Int) -> Bool { h.members.contains { $0.equipped.contains(a) || $0.backpack.contains(a) } || h.backpack.contains(a) }

    func testAttackOnPlayersTownOpensTheDefence() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g, heroes: 2)
        let keepers = g.towns[i].garrisonHeroes
        g.acting(as: e.owner) { g.aiUse(e, p) }
        // nothing resolved yet: the garrison stands, the town is the player's, the siege waits
        XCTAssertEqual(g.towns[i].garrison.map(\.count), [7])
        XCTAssertTrue(g.towns[i].owned)
        XCTAssertNil(g.pendingHeroBattle)
        XCTAssertTrue(g.heroBattleWaiting)
        let d = try XCTUnwrap(g.pendingTownDefence)
        XCTAssertTrue(d.attacker === e); XCTAssertEqual(d.town, i)
        // the defending army is the whole garrison: both heroes and the creatures
        XCTAssertTrue(d.garrison === keepers[0])
        XCTAssertEqual(d.garrison.members.map(\.name), ["Keeper 0", "Keeper 1"])
        XCTAssertEqual(d.garrison.army.map(\.count), [7])
        // lost: the attacker takes the town, the heroes are taken, their artifacts its booty
        g.finishTownDefence(won: false, garrison: [], attackerArmy: [Hero.Stack(creature: e.army[0].creature, count: 40)], value: 0)
        XCTAssertFalse(g.towns[i].owned)
        XCTAssertEqual(g.towns[i].owner, e.owner)
        XCTAssertTrue(g.towns[i].garrison.isEmpty); XCTAssertTrue(g.towns[i].garrisonHeroes.isEmpty)
        XCTAssertEqual(e.army.map(\.count), [40])
        XCTAssertTrue(has(e, 10) && has(e, 11))
        XCTAssertTrue(keepers[0].companions.isEmpty && keepers[0].army.isEmpty)
        XCTAssertNil(g.townDefence); XCTAssertNil(g.pendingTownDefence)
    }

    func testHeldTownKeepsItsSurvivorsAndGetsTheSpoilsDialog() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g, heroes: 2)
        e.backpack = [20]
        g.acting(as: e.owner) { g.aiUse(e, p) }
        let d = try XCTUnwrap(g.pendingTownDefence)
        let left = [Hero.Stack(creature: weak, count: 3)]
        g.finishTownDefence(won: true, garrison: left, attackerArmy: [], value: 0)
        XCTAssertTrue(g.towns[i].owned)
        XCTAssertEqual(g.towns[i].garrison.map(\.count), [3])
        XCTAssertFalse(g.enemyHeroes.contains { $0 === e })
        // the spoils: the dialog with the garrison's ring row, not straight to a hero
        let b = try XCTUnwrap(g.booty)
        XCTAssertTrue(b.army === d.garrison); XCTAssertEqual(b.artifacts, [20])
        XCTAssertTrue(g.bootyGive(0, to: g.towns[i].garrisonHeroes[1]))
        XCTAssertTrue(g.towns[i].garrisonHeroes[1].equipped.contains(20) || g.towns[i].garrisonHeroes[1].backpack.contains(20))
        XCTAssertNil(g.booty)
        // the garrison is back in its town
        XCTAssertTrue(g.towns[i].garrisonHeroes[0].companions.isEmpty)
        XCTAssertTrue(g.towns[i].garrisonHeroes[0].army.isEmpty)
        XCTAssertEqual(g.towns[i].garrisonHeroes.count, 2)
    }

    func testHeroelessGarrisonKeepsItsSpoilsInTheTown() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g)
        e.backpack = [21, 22]
        g.acting(as: e.owner) { g.aiUse(e, p) }
        let d = try XCTUnwrap(g.pendingTownDefence)
        XCTAssertTrue(d.garrison.heroless)
        g.finishTownDefence(won: true, garrison: [Hero.Stack(creature: weak, count: 5)], attackerArmy: [], value: 0)
        XCTAssertNotNil(g.booty)
        g.closeBooty()
        // no hero to carry them: the garrison's stacks keep them (not lost with the battle's army)
        XCTAssertEqual(g.towns[i].garrisonBackpack, [21, 22])
        // and they are the next winner's spoils
        let e2 = Hero(actor: "", x: 0, y: 0); e2.owner = e.owner; e2.equipped = Array(repeating: nil, count: 14)
        g.place(enemy: e2)
        g.defendTown(i, against: e2)
        g.finishTownDefence(won: false, garrison: [], attackerArmy: [], value: 0)
        XCTAssertTrue(has(e2, 21) && has(e2, 22))
        XCTAssertTrue(g.towns[i].garrisonBackpack.isEmpty)
    }

    func testDefendersSurrenderToAnotherTown() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g, heroes: 1)
        func far(_ t: Int) -> Bool { let dx = g.towns[t].x - g.towns[i].x, dy = g.towns[t].y - g.towns[i].y; return g.towns[t].z != g.towns[i].z || dx * dx + dy * dy >= 100 }
        guard let k = g.towns.indices.first(where: { $0 != i && placed(g, $0) != nil && far($0) }) else { throw XCTSkip("one town") }
        for t in g.towns.indices where t != i { g.towns[t].owned = false; if g.towns[t].owner == g.map.humanColour { g.towns[t].owner = nil } }
        g.acting(as: e.owner) { g.aiUse(e, p) }
        // the town under attack is the player's only one: it is never the one to go to (0x7e4410's
        // excluded town), so there is no town ("no_town_after_surrender.combat", reason 7)
        XCTAssertNil(g.defenceSurrenderTown().town)
        XCTAssertEqual(g.defenceSurrenderTown().refusal, .noTown)
        g.towns[k].owned = true; g.towns[k].owner = g.map.humanColour
        XCTAssertEqual(g.defenceSurrenderTown().town, k)
        let keeper = g.towns[i].garrisonHeroes[0]
        g.finishTownDefence(won: false, garrison: [Hero.Stack(creature: weak, count: 4)], attackerArmy: e.army, value: 0, surrenderedTo: k)
        // the garrison stands at the other town's gate as an army; the town falls
        XCTAssertTrue(g.heroes.contains { $0 === keeper })
        XCTAssertEqual(keeper.army.map(\.count), [4])
        XCTAssertTrue(has(keeper, 10))
        XCTAssertEqual(g.towns[i].owner, e.owner); XCTAssertFalse(g.towns[i].owned)
        XCTAssertTrue(g.towns[i].garrisonHeroes.isEmpty)
    }

    func testDefenceIsSavedAndLoaded() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g, heroes: 2)
        g.acting(as: e.owner) { g.aiUse(e, p) }
        let d = try XCTUnwrap(g.pendingTownDefence)
        g.pendingTownDefence = nil   // the combat screen took it
        let b = CombatSaveTests().battle()
        b.localSide = 1
        _ = b.takeEvents()
        let c = try XCTUnwrap(g.savedCombat(hero: d.garrison, enemy: e, monster: nil, placed: nil, town: nil, battle: b))
        XCTAssertEqual(c.kind, .townDefence); XCTAssertEqual(c.town, i)
        var s = g.snapshot(mapPath: "x")
        s.combat = c
        // the town is saved as it stands, not gathered for the battle
        let ts = try XCTUnwrap(s.towns.first { $0.x == g.towns[i].x && $0.y == g.towns[i].y })
        XCTAssertEqual(ts.garrisonHeroes?.count, 2)
        XCTAssertEqual(ts.garrisonHeroes?[0].companions?.count ?? 0, 0)
        XCTAssertEqual(ts.garrisonHeroes?[0].army.count, 0)
        let back = try JSONDecoder().decode(SaveGame.self, from: JSONEncoder().encode(s))
        let g2 = try ComputerTurnTests().game()
        g2.restore(back)
        let d2 = try XCTUnwrap(g2.pendingTownDefence)
        XCTAssertEqual(d2.town, i)
        XCTAssertEqual(d2.garrison.members.count, 2)
        XCTAssertEqual(d2.garrison.army.map(\.count), [7])
        XCTAssertEqual(d2.attacker.army.map(\.count), [50])
        XCTAssertNotNil(g2.resumeCombat)
    }

    func testComputerAgainstComputerTownIsAQuickBattleOfTheWholeGarrison() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g, heroes: 1)
        let other = g.enemyHeroes.map(\.owner).first { $0 != e.owner } ?? (e.owner + 1)
        g.towns[i].owned = false; g.towns[i].owner = other
        // a strong attacker takes it: the garrison hero is taken, his artifact the attacker's
        g.acting(as: e.owner) { g.aiUse(e, p) }
        XCTAssertNil(g.pendingTownDefence); XCTAssertNil(g.booty)
        XCTAssertEqual(g.towns[i].owner, e.owner)
        XCTAssertTrue(g.towns[i].garrisonHeroes.isEmpty && g.towns[i].garrison.isEmpty)
        XCTAssertTrue(has(e, 10))
        // a weak one is beaten by a strong garrison with its hero: its artifacts the hero's
        let (e2, j, p2) = try setUp(g, heroes: 1, skip: i)
        g.towns[j].owned = false; g.towns[j].owner = other
        g.towns[j].garrison = [Hero.Stack(creature: strong, count: 60)]
        e2.army = [Hero.Stack(creature: weak, count: 2)]; e2.equipped = Array(repeating: nil, count: 14); e2.backpack = [30]
        g.acting(as: e2.owner) { g.aiUse(e2, p2) }
        XCTAssertEqual(g.towns[j].owner, other)
        XCTAssertFalse(g.enemyHeroes.contains { $0 === e2 })
        XCTAssertEqual(g.towns[j].garrisonHeroes.count, 1)
        XCTAssertTrue(has(g.towns[j].garrisonHeroes[0], 30))
        XCTAssertTrue(g.towns[j].garrisonHeroes[0].army.isEmpty)
    }

    func testGarrisonOfHeroesAloneDefends() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g, heroes: 1)
        g.towns[i].garrison = []
        g.acting(as: e.owner) { g.aiUse(e, p) }
        XCTAssertNotNil(g.pendingTownDefence)   // 0x63fcb0: a hero is a garrison
        XCTAssertTrue(g.towns[i].owned)
    }

    func testEmptyTownOfThePlayersIsTaken() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g)
        g.towns[i].garrison = []
        g.acting(as: e.owner) { g.aiUse(e, p) }
        XCTAssertNil(g.pendingTownDefence)
        XCTAssertFalse(g.towns[i].owned)
        XCTAssertEqual(g.towns[i].owner, e.owner)
    }

    func testPlayersSiegeTakesTheGarrisonsHeroes() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, _) = try setUp(g, heroes: 1)
        g.towns[i].owned = false; g.towns[i].owner = e.owner
        let h = Hero(actor: "hero.life_fighter_male", x: g.towns[i].x, y: g.towns[i].y + 1); h.owner = g.map.humanColour
        h.equipped = Array(repeating: nil, count: 14); h.army = [Hero.Stack(creature: strong, count: 9)]
        g.heroes.append(h)
        let gl = g.gatherGarrison(i)   // the combat screen's siege
        XCTAssertEqual(gl.members.count, 1)
        g.finishSiege(hero: h, town: i, won: true, army: h.army, garrison: [], value: 0)
        XCTAssertTrue(g.towns[i].owned)
        XCTAssertTrue(g.towns[i].garrisonHeroes.isEmpty)
        XCTAssertEqual(g.booty?.artifacts, [10])   // the hero's artifact: the player's spoils
    }

    func testLocalDefenderRetreatLosesTheBattle() {
        let b = CombatSaveTests().battle()
        b.localSide = 1
        b.retreat()
        XCTAssertEqual(b.finished, true)     // the attacker wins (code 5 / 6)
        XCTAssertEqual(b.localWon, false)
    }
}
