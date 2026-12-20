import XCTest
@testable import H4Engine

/// The rules every battle for a town (and between armies) follows, whichever side the player is
/// on: the town's standard events (0x89cb80 slots 0 attacked / 1 captured / 2 repelled), the
/// beaten heroes taken to a prison (0x7fde50), the winners' experience in quick town battles, the
/// escape town of a retreat or surrender (0x7e4410), the deployment by the creature array's
/// slots (0x62df10), the quick rules for the player's battles (0x80a596) and the side a
/// computer's attack puts the player on.
final class TownBattleRulesTests: XCTestCase {
    let rules = TownDefenceTests()

    /// A town event that disables itself when it fires ("rem_this"), for the players `mask`.
    func event(_ slot: Int, players mask: Int, flags: Int) -> MapEvent {
        MapEvent(kind: .builtin(slot: slot), name: "", action: ScriptNode(keyword: "rem_this", args: []), players: mask, flags: flags)
    }

    func testComputerAttackRunsTheTownEventsAndTakesTheGarrisonHeroesPrisoner() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try rules.setUp(g, heroes: 1)
        let human = g.map.humanColour, keeper = g.towns[i].garrisonHeroes[0]
        // 0: "attacked" for the owner (the human); 1: the same for the computer (does not apply);
        // 2: "captured" for the computer, the town's owner by then
        g.scripts.townEvents[i] = [event(0, players: 1 << human, flags: 1), event(0, players: 1 << e.owner, flags: 2),
                                   event(1, players: 1 << e.owner, flags: 2)]
        g.acting(as: e.owner) { g.aiUse(e, p) }
        XCTAssertNotNil(g.pendingTownDefence)
        XCTAssertEqual(g.scripts.townEvents[i]!.map(\.enabled), [false, true, true])
        g.finishTownDefence(won: false, garrison: [], attackerArmy: e.army, value: 0)
        XCTAssertEqual(g.scripts.townEvents[i]!.map(\.enabled), [false, true, false])
        // the beaten garrison's hero: in the prison of the town the battle was for (the winner
        // has a hero), named to the player
        XCTAssertTrue(g.towns[i].prisoners.contains { $0.hero === keeper })
        XCTAssertTrue(g.scripts.messages.contains { $0.contains(keeper.name) && $0.contains(g.towns[i].name) })
    }

    func testQuickTownBattlesShareExperienceAndTakePrisoners() throws {
        let g = try ComputerTurnTests().game()
        let (e, i, p) = try rules.setUp(g, heroes: 1)
        // a neutral town: its garrison hero beaten by the computer is lost with it (no player)
        g.towns[i].owned = false; g.towns[i].owner = nil
        g.scripts.townEvents[i] = [event(0, players: 0x40, flags: 3), event(1, players: 1 << e.owner, flags: 2)]
        let before = e.experience
        g.acting(as: e.owner) { g.aiUse(e, p) }
        XCTAssertEqual(g.towns[i].owner, e.owner)
        XCTAssertGreaterThan(e.experience, before)
        XCTAssertTrue(g.towns[i].prisoners.isEmpty)
        XCTAssertEqual(g.scripts.townEvents[i]!.map(\.enabled), [false, false])
        XCTAssertTrue(g.levelUpQueue.isEmpty)   // a computer hero takes its levels without the dialog

        // the neutral garrison wins: the attacker's heroes go to this town's prison (its army has a hero)
        let (e2, k, p2) = try rules.setUp(g, heroes: 1, skip: i)
        g.towns[k].owned = false; g.towns[k].owner = nil
        g.towns[k].garrison = [Hero.Stack(creature: rules.strong, count: 80)]
        e2.army = [Hero.Stack(creature: rules.weak, count: 1)]
        let keeper = g.towns[k].garrisonHeroes[0], xp = keeper.experience
        g.scripts.townEvents[k] = [event(2, players: 0x40, flags: 3)]
        g.acting(as: e2.owner) { g.aiUse(e2, p2) }
        XCTAssertNil(g.towns[k].owner)
        XCTAssertFalse(g.enemyHeroes.contains { $0 === e2 })
        XCTAssertTrue(g.towns[k].prisoners.contains { $0.hero === e2 })
        XCTAssertGreaterThan(keeper.experience, xp)
        XCTAssertEqual(g.scripts.townEvents[k]!.map(\.enabled), [false])
    }

    func testBeatenHeroGoesToTheWinnersNearestTown() throws {
        let g = try ComputerTurnTests().game()
        guard let e = g.enemyHeroes.first,
              let near = g.towns.indices.filter({ g.towns[$0].z == e.z }).min(by: { a, b in
                  let da = (g.towns[a].x - e.x) * (g.towns[a].x - e.x) + (g.towns[a].y - e.y) * (g.towns[a].y - e.y)
                  let db = (g.towns[b].x - e.x) * (g.towns[b].x - e.x) + (g.towns[b].y - e.y) * (g.towns[b].y - e.y)
                  return da < db }) else { throw XCTSkip("no setup") }
        let human = g.map.humanColour
        for t in g.towns.indices { g.towns[t].owned = t == near; g.towns[t].owner = t == near ? human : (g.towns[t].owner == human ? nil : g.towns[t].owner) }
        let h = Hero(actor: "hero.life_fighter_male", x: e.x, y: e.y); h.owner = human; h.name = "Victor"
        g.heroes.append(h)
        g.finishHeroBattle(hero: h, enemy: e, won: true, army: h.army, enemyArmy: [], value: 0)
        XCTAssertTrue(g.towns[near].prisoners.contains { $0.hero === e })
        // a winner without a town takes none
        let e2 = Hero(actor: "", x: 0, y: 0); e2.owner = e.owner; e2.name = "Loser"
        g.place(enemy: e2)
        for t in g.towns.indices where g.towns[t].owner == human { g.towns[t].owned = false; g.towns[t].owner = nil }
        g.finishHeroBattle(hero: h, enemy: e2, won: true, army: h.army, enemyArmy: [], value: 0)
        XCTAssertFalse(g.towns.contains { $0.prisoners.contains { $0.hero === e2 } })
    }

    func testEscapeTownSkipsTheBattlesTownAndTooCloseOnes() throws {
        let g = try ComputerTurnTests().game()
        let human = g.map.humanColour
        guard let a = g.towns.indices.first, g.towns.count > 1 else { throw XCTSkip("one town") }
        for t in g.towns.indices { g.towns[t].owned = false; if g.towns[t].owner == human { g.towns[t].owner = nil } }
        let at = (g.towns[a].x, g.towns[a].y, g.towns[a].z)
        XCTAssertEqual(g.escapeTown(colour: human, at: at, excluding: nil, army: nil).refusal, .noTown)
        g.towns[a].owned = true; g.towns[a].owner = human
        // standing at the town: too close (distance under 10)
        XCTAssertEqual(g.escapeTown(colour: human, at: at, excluding: nil, army: nil).refusal, .tooClose)
        // the battle's own town is never taken, not even marked too close
        XCTAssertEqual(g.escapeTown(colour: human, at: at, excluding: a, army: nil).refusal, .noTown)
        // far away: that town
        let far = (g.towns[a].x + 30, g.towns[a].y + 30, g.towns[a].z)
        XCTAssertEqual(g.escapeTown(colour: human, at: far, excluding: nil, army: nil).town, a)
        // another level is far (|dz| << 16)
        XCTAssertEqual(g.escapeTown(colour: human, at: (at.0, at.1, at.2 + 1), excluding: nil, army: nil).town, a)
        // the gate held by another side's army: "blocked by the enemy"
        guard let e = g.enemyHeroes.first, let pl = rules.placed(g, a) else { return }
        for (k, c) in g.gateCells(pl).enumerated() {
            let x = k == 0 ? e : Hero(actor: "", x: 0, y: 0); x.owner = e.owner; x.x = c.0; x.y = c.1; x.z = g.towns[a].z
            if k > 0 { g.place(enemy: x) }
        }
        let me = Hero(actor: "", x: far.0, y: far.1); me.owner = human
        XCTAssertEqual(g.escapeTown(colour: human, at: far, excluding: nil, army: me).refusal, .blockedByEnemy)
    }

    func testDeploymentFollowsTheCreatureArraySlots() throws {
        let g = try ComputerTurnTests().game()
        let h = Hero(actor: "", x: 0, y: 0), c = Hero(actor: "", x: 0, y: 0)
        h.companions = [c]
        h.army = [Hero.Stack(creature: "imp", count: 3), Hero.Stack(creature: "orc", count: 2)]
        // the row: orc in 1, the lead in 2, imp in 4, the companion in 6
        let row: [ArmySlot?] = [nil, .stack(h.army[1]), .hero(h), nil, .stack(h.army[0]), nil, .hero(c)]
        h.rowKeys = GameState.keys(of: row)
        XCTAssertEqual(g.armyPlaces(h), [2, 6, 4, 1])
        h.rowKeys = []
        XCTAssertEqual(g.armyPlaces(h), [0, 1, 2, 3])
    }

    func testQuickRulesSettleTheBattle() {
        let b = CombatSaveTests().battle()
        _ = b.takeEvents()
        let before = b.units.map(\.stats.count)
        b.settleQuickly(seed: 7)
        XCTAssertNotNil(b.finished)
        XCTAssertTrue(b.order.isEmpty)
        // one side is wiped out, the counts only fall
        let won = b.finished!
        XCTAssertFalse(b.units.contains { $0.side == (won ? 1 : 0) && !$0.summoned && $0.alive })
        for (u, n) in zip(b.units, before) { XCTAssertLessThanOrEqual(u.stats.count, n) }
    }

    func testComputersAttackKeepsThePlayerDefendingInASave() throws {
        let g = try ComputerTurnTests().game()
        guard let e = g.enemyHeroes.first else { throw XCTSkip("no enemy") }
        let h = Hero(actor: "hero.life_fighter_male", x: e.x + 1, y: e.y); h.owner = g.map.humanColour
        g.heroes.append(h)
        let b = CombatSaveTests().battle()
        _ = b.takeEvents()
        b.localSide = 1
        let s = try XCTUnwrap(g.savedCombat(hero: h, enemy: e, monster: nil, placed: nil, town: nil, battle: b))
        XCTAssertEqual(s.aiAttacking, true)
        b.localSide = 0
        XCTAssertNil(g.savedCombat(hero: h, enemy: e, monster: nil, placed: nil, town: nil, battle: b)?.aiAttacking)
    }
}
