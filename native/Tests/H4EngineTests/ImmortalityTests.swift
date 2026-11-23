import XCTest
@testable import H4Engine

/// Immortality on the adventure map (re/immortality_spec.md): heroes4.exe's 0x507e00 puts Guardian
/// Angel (0x865580) on one member of the army, kept on the member (bitset +0x84) until it saves the
/// stack in a battle (0x5eb835 keeps it at the start, 0x5f51b7 clears it when it triggers).
final class ImmortalityTests: XCTestCase {
    func potion(_ g: GameState) throws -> Int {
        try XCTUnwrap(RuleTables.artifactIds.indices.first { g.potionSpell($0) == 116 })
    }

    /// The potion lands on the one member picked; a second one skips members already under it;
    /// with nobody left it says so and is kept.
    func testPotionOnOneMember() throws {
        let g = try MagiWindowTests().loadGame()
        let h = Hero(actor: "hero.life_might_male", x: 0, y: 0, movement: 20)
        h.army = [Hero.Stack(creature: "peasant", count: 10), Hero.Stack(creature: "peasant", count: 5)]
        let p = try potion(g)
        h.backpack = [p, p, p, p]
        XCTAssertEqual(g.adventureSpellTargets(116, of: h), [.hero(0), .stack(0), .stack(1)])
        XCTAssertFalse(g.drink(h, backpackIndex: 0))   // several members and no pick: nothing happens
        XCTAssertEqual(h.backpack.count, 4)
        XCTAssertTrue(g.drink(h, backpackIndex: 0, target: .stack(1)))
        XCTAssertEqual(h.backpack.count, 3)
        XCTAssertEqual(h.army[1].adventureEffects, [53])
        XCTAssertTrue(h.army[0].adventureEffects.isEmpty)
        XCTAssertTrue(h.adventureEffects.isEmpty)
        XCTAssertFalse(g.drink(h, backpackIndex: 0, target: .stack(1)))   // already under it: not a target
        XCTAssertTrue(g.drink(h, backpackIndex: 0, target: .hero(0)))
        XCTAssertTrue(g.drink(h, backpackIndex: 0))                       // one member left: taken as it is
        XCTAssertEqual(h.army[0].adventureEffects, [53]); XCTAssertEqual(h.adventureEffects, [53])
        h.backpack = [p]
        let msgs = g.scripts.messages.count
        XCTAssertFalse(g.drink(h, backpackIndex: 0))                      // nobody left: no_spell_targets, kept
        XCTAssertEqual(h.backpack, [p])
        XCTAssertEqual(g.scripts.messages.count, msgs + 1)
        XCTAssertFalse(g.scripts.messages.last!.contains("%spell_name"))
    }

    /// The other adventure spells the remake does not do keep their potion (0x50912c returns false).
    func testUndoneSpellKeepsPotion() throws {
        let g = try MagiWindowTests().loadGame()
        let h = Hero(actor: "hero.life_might_male", x: 0, y: 0, movement: 20)
        XCTAssertFalse(g.applyAdventureSpell(184, by: h))   // Water Walk: not in the exe's switch
    }

    func peasant() -> CreatureDef {
        CreatureDef(keyword: "peasant", name: "Peasant", plural: "Peasants", level: 1, alignment: "might", hitPoints: 10, damageLow: 1, damageHigh: 1,
                    attack: 10, defense: 10, move: 10, speed: 5, growth: 1, gold: 1, experience: 1, shots: 0, spellPoints: 0, shortHelp: "", longHelp: "")
    }
    func battle(_ effects: Set<Int>) -> Battle {
        let c = peasant()
        let f = Battle.Fighter(stats: Combatant(creature: c, count: 10), keyword: "peasant", actor: "peasant", size: 2, move: 10, shots: 0, adventureEffects: effects)
        let foe = Battle.Fighter(stats: Combatant(creature: c, count: 10), keyword: "peasant", actor: "peasant", size: 2, move: 10, shots: 0)
        return Battle(field: Battlefield(terrain: 1, variant: 0, kinds: [], frequency: [:], adjacency: [:], seed: 1), attackers: [f], defenders: [foe], seed: 1)
    }

    /// In battle the stack is under Guardian Angel with one life (a creature casts at level 0:
    /// (10 + 0) x 100 / 1000); an untriggered one stays on the member, a triggered one is spent.
    /// Other combat spells on the member go as the battle starts.
    func testGuardianAngelCarriedIntoBattle() {
        var b = battle([53, 49])
        var u = b.units.first { $0.side == 0 }!
        XCTAssertTrue(u.stats.under(53)); XCTAssertEqual(u.powers[53], 1)
        XCTAssertTrue(u.stats.under(49))
        XCTAssertEqual(u.adventureEffects, [53])
        XCTAssertEqual(b.survivingStacks(0).first?.adventureEffects, [53])   // untriggered: kept past the battle
        _ = b.wound(u, 30, by: nil)                                          // 3 die, 1 rises
        XCTAssertEqual(u.stats.count, 8)
        XCTAssertFalse(u.stats.under(53))
        XCTAssertEqual(b.survivingStacks(0).first?.adventureEffects, [])     // spent
        // a saved battle keeps it
        b = battle([53]); u = b.units.first { $0.side == 0 }!
        let saved = try! JSONDecoder().decode(Battle.Unit.Saved.self, from: JSONEncoder().encode(u.saved))
        XCTAssertEqual(saved.adventureEffects, [53])
    }

    /// Saves keep the members' Guardian Angel; older saves load without it.
    func testSaveKeepsIt() throws {
        let h = Hero(actor: "hero.life_might_male", x: 0, y: 0, movement: 20)
        h.adventureEffects = [53]
        h.army = [Hero.Stack(creature: "peasant", count: 3, adventureEffects: [53]), Hero.Stack(creature: "peasant", count: 2)]
        let st = try JSONDecoder().decode(SaveGame.HeroState.self, from: JSONEncoder().encode(SaveGame.state(of: h)))
        let back = SaveGame.hero(from: st, tables: nil)
        XCTAssertEqual(back.adventureEffects, [53])
        XCTAssertEqual(back.army.map { $0.adventureEffects }, [[53], []])
        let old = try JSONDecoder().decode(SaveGame.Stack.self, from: Data(#"{"creature":"peasant","count":4}"#.utf8))
        XCTAssertEqual(old.stack.adventureEffects, [])
    }

    /// Quick battles keep it too (they play no spells).
    func testQuickBattleKeepsIt() throws {
        let g = try MagiWindowTests().loadGame()
        let h = Hero(actor: "hero.life_might_male", x: 0, y: 0, movement: 20)
        h.army = [Hero.Stack(creature: "peasant", count: 3, adventureEffects: [53, 49])]
        let left = g.quickSurvivors(of: h, g.combatants(of: h))
        XCTAssertEqual(left.first?.adventureEffects, [53])
    }
}
