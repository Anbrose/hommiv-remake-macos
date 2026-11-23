import XCTest
@testable import H4Engine

/// Wandering monster escorts (heroes4.exe 0x7f3910 / 0x7f32b0, re/monster_escort_spec.md).
final class MonsterEscortTests: XCTestCase {
    func loadGame() throws -> GameState {
        let data = URL(fileURLWithPath: NSHomeDirectory() + "/Games/HoMM4/prefix/drive_c/Games/HoMM4/Data")
        let mapURL = data.deletingLastPathComponent().appendingPathComponent("Maps/A Land without a King.h4c")
        guard FileManager.default.fileExists(atPath: mapURL.path) else { throw XCTSkip("game data not installed") }
        let archive = try H4Archive(url: data.appendingPathComponent("heroes4.h4r"))
        let tables = try RuleTables(archive: H4Archive(url: data.appendingPathComponent("text.h4r")))
        let names = Set(archive.names(prefix: "adv_object.").map { String($0.dropFirst("adv_object.".count).dropLast(4)) })
        let map = try MapFile(data: Data(contentsOf: mapURL), objectNames: names)
        let g = GameState(map: map, level: 0, scenes: [])
        g.tables = tables
        return g
    }

    /// The escort comes from the leader's alignment only, one level down to its own level, and
    /// buys left / cost; a drawn leader merges into its own stack. Never a second alignment.
    func testEscortKeepsTheLeadersAlignmentAndLevels() throws {
        let g = try loadGame(), t = try XCTUnwrap(g.tables)
        var escorts = 0
        for kw in ["monk", "centaur", "pikeman", "black dragon", "skeleton"] {
            let c = try XCTUnwrap(t.creature(kw))
            for seed in 1...200 {
                var rng = GameRandom(seed: seed)
                let a = g.monsterArmy(c, level: c.level, range: nil, rng: &rng)
                guard let x = a.escort else { continue }
                escorts += 1
                let d = try XCTUnwrap(t.creature(x.creature))
                XCTAssertEqual(d.alignment, c.alignment, "\(kw) escorted by \(x.creature)")
                XCTAssertTrue((c.level - 1)...c.level ~= d.level)
                XCTAssertLessThanOrEqual(d.experience, c.experience)
                XCTAssertGreaterThan(x.count, 0)
            }
        }
        XCTAssertGreaterThan(escorts, 0)
    }

    /// The draw order: the value roll, then one uniform reservoir draw over the eligible creatures.
    func testEscortDrawMatchesThePicker() throws {
        let g = try loadGame(), t = try XCTUnwrap(g.tables)
        let c = try XCTUnwrap(t.creature("monk"))
        let exp = max(0, min(2, g.map.version - 27))
        for seed in 1...50 {
            var rng = GameRandom(seed: seed), r = GameRandom(seed: seed)
            let a = g.monsterArmy(c, level: c.level, range: nil, rng: &rng)
            let base = Double(GameState.monsterBudget[c.level]), lo = Int(base * 0.8), hi = Int(base * 1.2)
            let value = Int(Double(r.next() % (hi - lo + 1) + lo) * GameState.difficultyFactor[min(4, max(0, g.difficulty))])
            let e = c.experience
            var count = max(1, (2 * value + 3 * e - 1) / (3 * e))
            let left = value - count * e, cap = min(e, left)
            var pick: CreatureDef? = nil, seen = 0
            if left > 0 {
                for id in RuleTables.creatureIds {
                    guard let d = t.creature(id), d.expansion <= exp, d.experience <= cap, d.alignment == c.alignment,
                          (c.level - 1)...c.level ~= d.level, !GameState.seaCreatures.contains(d.keyword.lowercased()) else { continue }
                    if d.keyword != c.keyword, d.experience == cap { continue }
                    seen += 1
                    if r.next() % seen == 0 { pick = d }
                }
            }
            var escort: (String, Int)? = nil
            if let p = pick, left / p.experience > 0 {
                if p.keyword == c.keyword { count += left / p.experience } else { escort = (p.keyword, left / p.experience) }
            }
            XCTAssertEqual(a.count, count, "seed \(seed)")
            XCTAssertEqual(a.escort?.creature, escort?.0); XCTAssertEqual(a.escort?.count, escort?.1)
            XCTAssertEqual(rng.state, r.state)
        }
    }
}
