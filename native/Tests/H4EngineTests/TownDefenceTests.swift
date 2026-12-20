import XCTest
@testable import H4Engine

/// A computer army attacking one of the player's garrisoned towns: the battle waits for the
/// player (never a quick result out of his sight), and its outcome lands on the town.
final class TownDefenceTests: XCTestCase {
    func setUp(_ g: GameState) throws -> (Hero, Int, MapScene.Placed) {
        guard let e = g.enemyHeroes.first,
              let i = g.towns.indices.first(where: { g.towns[$0].owner != e.owner }),
              let p = g.scenes[g.towns[i].z].placed.first(where: { $0.category == "castle" && $0.cellX == g.towns[i].x && $0.cellY == g.towns[i].y }),
              let strong = g.tables?.creatures.filter({ $0.expansion == 0 }).max(by: { $0.level < $1.level })?.keyword,
              let weak = g.tables?.creatures.filter({ $0.expansion == 0 }).min(by: { $0.level < $1.level })?.keyword else { throw XCTSkip("no setup") }
        g.towns[i].owned = true; g.towns[i].owner = g.map.humanColour
        g.towns[i].garrison = [Hero.Stack(creature: weak, count: 7)]
        g.towns[i].garrisonHeroes = []
        e.army = [Hero.Stack(creature: strong, count: 50)]
        return (e, i, p)
    }

    func testAttackOnPlayersTownOpensTheBattle() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g)
        g.acting(as: e.owner) { g.aiUse(e, p) }
        // nothing resolved yet: the garrison stands, the town is the player's, the battle waits
        XCTAssertEqual(g.towns[i].garrison.map(\.count), [7])
        XCTAssertTrue(g.towns[i].owned)
        let pb = try XCTUnwrap(g.pendingHeroBattle)
        XCTAssertTrue(pb.enemy === e)
        XCTAssertEqual(pb.hero.army.map(\.count), [7])
        XCTAssertEqual(g.townDefence?.town, i)
        XCTAssertTrue(g.aiAttacking)
        XCTAssertNil(g.retreatTown(for: pb.hero))
        // lost: the attacker takes the town
        g.finishHeroBattle(hero: pb.hero, enemy: e, won: false, army: [], enemyArmy: [Hero.Stack(creature: e.army[0].creature, count: 40)], value: 0)
        XCTAssertFalse(g.towns[i].owned)
        XCTAssertEqual(g.towns[i].owner, e.owner)
        XCTAssertTrue(g.towns[i].garrison.isEmpty)
        XCTAssertEqual(e.army.map(\.count), [40])
        XCTAssertNil(g.townDefence); XCTAssertNil(g.pendingHeroBattle)
    }

    func testDefendedTownKeepsItsSurvivors() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try setUp(g)
        g.acting(as: e.owner) { g.aiUse(e, p) }
        let pb = try XCTUnwrap(g.pendingHeroBattle)
        let left = [Hero.Stack(creature: g.towns[i].garrison[0].creature, count: 3)]
        g.finishHeroBattle(hero: pb.hero, enemy: e, won: true, army: left, enemyArmy: [], value: 0)
        XCTAssertTrue(g.towns[i].owned)
        XCTAssertEqual(g.towns[i].garrison.map(\.count), [3])
        XCTAssertFalse(g.enemyHeroes.contains { $0 === e })
        XCTAssertNil(g.townDefence)
    }
}
