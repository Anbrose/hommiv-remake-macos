import XCTest
@testable import H4Engine

/// The town prison (town+0x158 {hero, player}): freeing its prisoners (0x897790) when the town is
/// taken (0x896830 -> 0x896e90) or its owner's side visits it (0x8b8680) -- each to the garrison,
/// else an army of its player at the town, else a new army near the town, else not at all -- and
/// the prisoners' players kept through a save.
final class PrisonTests: XCTestCase {
    let rules = TownDefenceTests()

    func prisoner(_ g: GameState, _ name: String, of player: Int) -> Hero {
        let h = Hero(actor: "hero.life_fighter_male", x: 0, y: 0); h.name = name; h.owner = player
        return h
    }

    func testFreedHeroesFillTheGarrisonThenAnArmyAtTheTownThenANewArmy() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, _) = try rules.setUp(g, heroes: 0)
        let human = g.map.humanColour
        g.towns[i].garrison = (0..<6).map { _ in Hero.Stack(creature: rules.weak, count: 1) }   // one free place
        // an army of the player in front of the gate with one free place
        guard let gate = g.townEntryNeighbours(i).first else { throw XCTSkip("no gate") }
        let visitor = Hero(actor: "hero.life_fighter_male", x: gate.0, y: gate.1); visitor.owner = human; visitor.name = "Visitor"; visitor.z = g.towns[i].z
        visitor.army = (0..<5).map { _ in Hero.Stack(creature: rules.weak, count: 1) }
        g.heroes.append(visitor)
        let a = prisoner(g, "A", of: human), b = prisoner(g, "B", of: human), c = prisoner(g, "C", of: human)
        let enemy = prisoner(g, "Enemy", of: e.owner)
        // walked from the last entry: C to the garrison, B to the visitor, A to a new army
        g.towns[i].prisoners = [Prisoner(hero: a, player: human), Prisoner(hero: enemy, player: e.owner),
                                Prisoner(hero: b, player: human), Prisoner(hero: c, player: human)]
        let r = g.freePrisoners(town: i)
        XCTAssertEqual(r.freed.map(\.name), ["C", "B", "A"])
        XCTAssertTrue(r.unfreed.isEmpty)
        XCTAssertTrue(g.towns[i].garrisonHeroes.contains { $0 === c })
        XCTAssertTrue(visitor.companions.contains { $0 === b })
        XCTAssertTrue(g.heroes.contains { $0 === a })
        XCTAssertNotNil(g.townExitCell(i))
        // the other team's prisoner stays
        XCTAssertEqual(g.towns[i].prisoners.map(\.hero.name), ["Enemy"])
        XCTAssertEqual(r.message, GameState.substitute(g.text("town_free_prisoner.misc", ""), ["%hero_names": g.townList(["C", "B", "A"]), "%town_name": g.towns[i].name]))
        XCTAssertTrue(r.message?.contains("prison") == true)
    }

    func testAnUnownedTownOrAnEmptyPrisonFreesNobody() throws {
        let g = try ComputerTurnTests().game()
        let (_, i, _) = try rules.setUp(g, heroes: 0)
        XCTAssertNil(g.freePrisoners(town: i).message)
        let h = prisoner(g, "Held", of: g.map.humanColour)
        g.towns[i].prisoners = [Prisoner(hero: h, player: g.map.humanColour)]
        g.towns[i].owned = false; g.towns[i].owner = nil
        let r = g.freePrisoners(town: i)
        XCTAssertTrue(r.freed.isEmpty && r.unfreed.isEmpty)
        XCTAssertEqual(g.towns[i].prisoners.count, 1)
    }

    func testTakingATownFreesItsNewOwnersHeroes() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try rules.setUp(g, heroes: 0)
        let human = g.map.humanColour
        let theirs = prisoner(g, "Theirs", of: e.owner), mine = prisoner(g, "Mine", of: human)
        g.towns[i].prisoners = [Prisoner(hero: mine, player: human), Prisoner(hero: theirs, player: e.owner)]
        g.acting(as: e.owner) { g.aiUse(e, p) }
        XCTAssertNotNil(g.pendingTownDefence)
        g.finishTownDefence(won: false, garrison: [], attackerArmy: e.army, value: 0)
        XCTAssertEqual(g.towns[i].owner, e.owner)
        // the computer's hero goes to the garrison of its new town; the player's stays held
        XCTAssertTrue(g.towns[i].garrisonHeroes.contains { $0 === theirs })
        XCTAssertEqual(theirs.owner, e.owner)
        XCTAssertEqual(g.towns[i].prisoners.map(\.hero.name), ["Mine"])
        XCTAssertFalse(g.scripts.messages.contains { $0.contains("Theirs") })   // the owner is a computer: no notice
    }

    /// Only the prisoner's own colour or its ally holding the town frees it (0x897790 compares the
    /// entry's player's team, player+0x2b8, with the town owner's at 0x897967): the owner visiting
    /// its prison frees none of its enemies' heroes, and a third player taking the town frees
    /// only its own.
    func testOnlyTheHeldHerosOwnColourOrAllyFreesIt() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try rules.setUp(g, heroes: 0)
        let human = g.map.humanColour
        guard let third = (0..<6).first(where: { $0 != human && $0 != e.owner && g.team(of: $0) != g.team(of: human) && g.team(of: $0) != g.team(of: e.owner) }) else { throw XCTSkip("no third player") }
        let theirs = prisoner(g, "Theirs", of: e.owner), other = prisoner(g, "Other", of: third)
        g.towns[i].prisoners = [Prisoner(hero: theirs, player: e.owner), Prisoner(hero: other, player: third)]
        // the human owner visits its prison (0x8b8680 -> 0x897790): its enemies' heroes stay
        let visit = g.freePrisoners(town: i)
        XCTAssertTrue(visit.freed.isEmpty && visit.unfreed.isEmpty)
        XCTAssertNil(visit.message)
        XCTAssertEqual(g.towns[i].prisoners.count, 2)
        // the first prisoner's colour takes the town: only its hero is freed
        g.acting(as: e.owner) { g.aiUse(e, p) }
        g.finishTownDefence(won: false, garrison: [], attackerArmy: e.army, value: 0)
        XCTAssertEqual(g.towns[i].owner, e.owner)
        XCTAssertTrue(g.towns[i].garrisonHeroes.contains { $0 === theirs })
        XCTAssertEqual(g.towns[i].prisoners.map(\.hero.name), ["Other"])
    }

    func testThePrisonersPlayersAreSaved() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, _) = try rules.setUp(g, heroes: 0)
        let h = prisoner(g, "Held", of: g.map.humanColour)
        g.towns[i].prisoners = [Prisoner(hero: h, player: e.owner)]   // a player other than the hero's own
        let s = try JSONDecoder().decode(SaveGame.self, from: JSONEncoder().encode(g.snapshot(mapPath: "x")))
        g.towns[i].prisoners = []
        g.restore(s)
        XCTAssertEqual(g.towns[i].prisoners.map(\.hero.name), ["Held"])
        XCTAssertEqual(g.towns[i].prisoners.map(\.player), [e.owner])
    }
}
