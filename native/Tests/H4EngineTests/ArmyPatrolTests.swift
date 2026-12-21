import XCTest
@testable import H4Engine

/// A placed army's patrol (t_army record 0x523b8e..0x523ca1, creature array +0x40/+0x44/+0x30)
/// and the computer's use of it: find_potential_destinations (0x47e3e0) skips a destination
/// outside the radius around the army's home (0x47e752 -> 0x642110).
final class ArmyPatrolTests: XCTestCase {
    /// The bytes after a t_army record's creature array: v5+ flag, i8 type - 1, u8 radius.
    func testRecordPatrol() {
        func read(_ bytes: [UInt8], v: Int = 9, owner: Int) -> [Int]? {
            MapFile.armyPatrol(Data(bytes), at: 0, version: v, owner: owner).map { [$0.type, $0.radius] }
        }
        XCTAssertEqual(read([0], owner: 6), [1, 3])        // unset, neutral: a guard (0x523be1, 0x523c9d)
        XCTAssertEqual(read([0], owner: 5), [0, 255])      // unset, a player's: free (0x523bef)
        XCTAssertEqual(read([1, 0, 0], owner: 5), [1, 3])  // the editor's guard: radius forced to 3 (0x523c94)
        XCTAssertEqual(read([1, 0, 9], owner: 5), [1, 3])
        XCTAssertEqual(read([1, 1, 10], owner: 1), [2, 10])
        XCTAssertEqual(read([1, 1, 200], owner: 1), [0, 200])   // a negative radius byte: type 0 (0x523c81)
        XCTAssertEqual(read([1, 10], v: 4, owner: 3), [2, 10])  // v4: no flag
        XCTAssertNil(read([0], v: 3, owner: 3))
    }

    func testRadiusAroundHome() {
        let guardPost = Hero.Patrol(type: 1, radius: 3, home: (10, 10))
        XCTAssertTrue(guardPost.allows(10, 10))
        XCTAssertTrue(guardPost.allows(13, 10))
        XCTAssertTrue(guardPost.allows(12, 12))     // 8 <= 9
        XCTAssertFalse(guardPost.allows(13, 11))    // 10 > 9
        XCTAssertFalse(guardPost.allows(40, 40))
        XCTAssertTrue(Hero.Patrol(type: 0, radius: 255, home: (0, 0)).allows(200, 200))
        XCTAssertFalse(Hero.Patrol(type: 2, radius: 0, home: (5, 5)).allows(5, 6))
    }

    /// A computer army placed as a guard goes for nothing beyond its post (the Medusas of
    /// teal's in Emilia Nighthaven's first scenario stay where they stand); without the patrol
    /// the same army walks off to its best target. Guards are not counted in the army cap.
    func testComputerGuardStaysAtItsPost() throws {
        let g = try ComputerTurnTests().game()
        guard let h = g.enemyHeroes.first(where: { g.aiTarget($0) != nil }), let free = g.aiTarget(h) else { throw XCTSkip("no computer army with a target") }
        let far = (h.x - free.stand.0) * (h.x - free.stand.0) + (h.y - free.stand.1) * (h.y - free.stand.1) > 9
        h.patrol = Hero.Patrol(type: 1, radius: 3, home: (h.x, h.y))
        if let t = g.aiTarget(h) {
            XCTAssertTrue(h.patrol!.allows(t.stand.0, t.stand.1), "a guard's destination lies within 3 cells of its post")
        } else {
            XCTAssertTrue(far)
        }
        h.patrol = Hero.Patrol(type: 1, radius: 0, home: (h.x - 50, h.y - 50))
        XCTAssertNil(g.aiTarget(h), "a destination outside the radius is skipped")
        // 0x484ad0: guards do not count toward the cap of armies by map size
        let colour = h.owner
        for e in g.enemyHeroes where e.owner == colour { e.patrol = Hero.Patrol(type: 1, radius: 3, home: (e.x, e.y)) }
        XCTAssertTrue(g.aiCanAddArmy(colour))
    }

    /// The placed armies' records as the map holds them: Emilia Nighthaven's first scenario
    /// (campaign 2) gives teal (5) 30 Medusas as a guard.
    func testCampaignGuardRecord() throws {
        let data = URL(fileURLWithPath: NSHomeDirectory() + "/Games/HoMM4/prefix/drive_c/Games/HoMM4/Data")
        guard FileManager.default.fileExists(atPath: data.path) else { throw XCTSkip("game data not installed") }
        let archive = try H4Archive(url: data.appendingPathComponent("heroes4.h4r"))
        let names = Set(archive.names(prefix: "adv_object.").map { String($0.dropFirst("adv_object.".count).dropLast(4)) })
        let map = try MapFile(data: CampaignFile.load(2, from: archive).scenario(0), objectNames: names)
        let medusas = try XCTUnwrap(map.objects.first { $0.type == "hero_army" && $0.owner == 5 && $0.x == 86 && $0.y == 107 })
        XCTAssertEqual(medusas.army?.compactMap { $0?.count }, [30])
        XCTAssertEqual(medusas.patrol.map { [$0.type, $0.radius] }, [1, 3])
        XCTAssertEqual(Hero.Patrol(placed: medusas), Hero.Patrol(type: 1, radius: 3, home: (86, 107)))
    }

    /// A save made before the patrols were kept (no `patrols`, no HeroState.patrol), taken after
    /// teal's Medusas walked off their post: loading it gives them their guard post back.
    func testOldSaveGetsThePlacedGuardBack() throws {
        let data = URL(fileURLWithPath: NSHomeDirectory() + "/Games/HoMM4/prefix/drive_c/Games/HoMM4/Data")
        guard FileManager.default.fileExists(atPath: data.path) else { throw XCTSkip("game data not installed") }
        let archive = try H4Archive(url: data.appendingPathComponent("heroes4.h4r"))
        let tables = try RuleTables(archive: H4Archive(url: data.appendingPathComponent("text.h4r")))
        let names = Set(archive.names(prefix: "adv_object.").map { String($0.dropFirst("adv_object.".count).dropLast(4)) })
        let map = try MapFile(data: CampaignFile.load(2, from: archive).scenario(0), objectNames: names)
        let masks = try TransitionMasks(data: archive.payload("transition.Transitions.h4d"))
        func fresh() throws -> GameState {
            let g = GameState(map: map, level: 0, scenes: [try MapScene(map: map, level: 0, archive: archive, masks: masks)])
            g.tables = tables
            // the map's armies without a hero, as the session places them (main.swift)
            for o in map.objects where o.type == "hero_army" && o.heroes.isEmpty && o.level == 0 && o.owner != map.humanColour {
                let stacks = (o.army ?? []).compactMap { $0 }.map { Hero.Stack(creature: RuleTables.creatureIds[$0.creature], count: $0.count) }
                guard !stacks.isEmpty else { continue }
                let e = g.mapHeroless(stacks, x: o.x, y: o.y, z: 0, owner: o.owner ?? 1, boat: nil)
                e.patrol = Hero.Patrol(placed: o)
                g.place(enemy: e)
            }
            return g
        }
        let g = try fresh()
        let medusas = try XCTUnwrap(g.enemyHeroes.first { $0.owner == 5 && $0.home == (86, 107) })
        XCTAssertEqual(medusas.patrol, Hero.Patrol(type: 1, radius: 3, home: (86, 107)))
        medusas.x = 70; medusas.y = 90   // it walked off before the fix
        var old = g.snapshot(mapPath: "campaign:2:0")
        old.patrols = nil
        old.enemyHeroes = old.enemyHeroes?.map { var st = $0; st.patrol = nil; return st }
        let encoded = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("patrol"))
        let loaded = try fresh()
        loaded.restore(try JSONDecoder().decode(SaveGame.self, from: encoded))
        let back = try XCTUnwrap(loaded.enemyHeroes.first { $0.owner == 5 && $0.x == 70 && $0.y == 90 })
        XCTAssertEqual(back.patrol, Hero.Patrol(type: 1, radius: 3, home: (86, 107)))
        // a save that keeps the patrols is taken as it is
        let kept = try fresh()
        kept.restore(g.snapshot(mapPath: "campaign:2:0"))
        XCTAssertEqual(kept.enemyHeroes.first { $0.owner == 5 && $0.x == 70 }?.patrol?.type, 1)
    }
}
