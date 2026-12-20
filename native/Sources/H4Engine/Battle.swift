import Foundation

/// A tactical battle on the combat grid: two sides, units acting in Speed order, each
/// occupying size x size cells and walking up to Move cells a turn, melee with retaliation
/// (First Strike, No Retaliation, ...), shooting with the game's range and obstacle
/// divisors, wait and defend. Damage follows the rules read from heroes4.exe.
public final class Battle {
    public final class Unit {
        public let id: Int
        public let side: Int                  // 0 attacker (bottom-left), 1 defender (top-right)
        public var stats: Combatant
        public let keyword: String            // creature keyword (icons), or the hero's keyword
        public var actor: String              // "Squire" / "hero.life_fighter_male"
        /// The cheat models (combat creature +0xa2c, Cheats.swift): 1 hero.tattooed_white_trash,
        /// 2 hero.jack (whose missile is the boulder, 0x5efa50).
        public var modelOverride = 0
        public let size: Int                  // footprint in cells (combat_actor byte 2)
        public var move: Int                  // cells per turn (the creature's Move)
        public var shots: Int
        public var x: Int, y: Int             // top corner of the footprint
        public var facing: String
        public var acted = false, waited = false, defended = false, retaliated = false
        /// Morale this round (0x5f3080 / 0x5f3710): a roll of 0...9; checked once when the unit comes up.
        public var moraleRoll = 0, moraleChecked = false, goodMorale = false, badMorale = false
        /// Cells walked this turn (Charge counts them), and the creatures at the start (Life Draining restores no more).
        public var moved: Float = 0
        public var initialCount: Int
        /// Turns lost to Stun / Freeze / Blind / Terror (the unit skips its action while any is left).
        /// Lasting effects with a fixed length (spell_effects_spec §1): spell id -> the unit's own
        /// turns left, counted down at the end of each of its turns (lost ones too); an effect not
        /// here lasts the battle.
        public var durations: [Int: Int] = [:]
        public var stunned: Int { get { durations[154] ?? 0 } set { durations[154] = newValue > 0 ? newValue : nil } }
        /// The block roll of the last blow aimed at it (creature +0xa24, rolled by 0x5f3f20): a blocked blow
        /// does nothing. Only the stack about to be struck is rolled, so an attacker struck back keeps the
        /// result of the last roll made on it, as the exe does.
        public var blocking = false
        /// Damage recorded on the stack but not applied yet (creature +0x9c0): a blow is recorded as its
        /// swing starts (0x575fe0 -> 0x5f2c50 adds it, clamped to the stack's health) and applied at the
        /// swing's hit frame (0x5ef290 applies all of it and clears it). A swing cut before its hit frame
        /// leaves its damage here; it lands with the next blow on the stack (0x5ef290 again).
        public var pendingDamage = 0
        public var frozen: Int { get { durations[186] ?? 0 } set { durations[186] = newValue > 0 ? newValue : nil } }
        public var blind: Int { get { durations[11] ?? 0 } set { durations[11] = newValue > 0 ? newValue : nil } }
        /// What acts at the start of each of its turns: Poison's and Plague's stored damage,
        /// Regeneration's healing (0x567ef0); whether this round's start has run.
        public var poison = 0, plague = 0, regeneration = 0
        public var turnStarted = false
        public var boundBy: Int? = nil
        /// Hypnotized: its next action is for the other side.
        public var hypnotized = false
        /// A hero (or spell-casting creature) with its book and spell points.
        public var caster: Caster? = nil
        /// Summoned (or raised) by a spell: gone when the battle ends; the spell that brought it.
        public var summoned = false
        public var summonedBy: Int? = nil
        /// Creatures whose bodies are gone (raised, destroyed by Acid, sacrificed: +0x20); they
        /// cannot be brought back. Whether the death of the stack has been handled (0x5f53c0).
        public var permanentlyLost = 0
        /// The power each lasting spell on it was cast with (the effect store's power dword).
        public var powers: [Int: Int] = [:]
        /// Martyr: the stack that takes this one's damage (the first pick, +0xae4).
        public var martyr: Int? = nil
        /// Magic Leech: the stack that cast it, fed by this one's casts.
        public var leechedBy: Int? = nil
        var deathHandled = false
        /// The adventure spells its army member keeps after the battle (the member's bitset +0x84):
        /// all but Guardian Angel go as the battle starts (0x5eb835); Guardian Angel goes when it
        /// saves the stack (0x5f51b7), and casting Immortality in battle gives it (0x619dec).
        public var adventureEffects: Set<Int> = []
        /// Its turn is lost: Blind, Stun, Terror, Confusion, Frozen.
        public var disabled: Bool { stunned > 0 || frozen > 0 || blind > 0 || durations[180] != nil || durations[21] != nil || durations[174] != nil }
        public var alive: Bool { stats.alive }
        /// Centre of the footprint in cell units.
        public var centre: (Float, Float) { (Float(x) + Float(size) / 2, Float(y) + Float(size) / 2) }
        init(id: Int, side: Int, stats: Combatant, keyword: String, actor: String, size: Int, move: Int, shots: Int, x: Int, y: Int) {
            self.id = id; self.side = side; self.stats = stats; self.keyword = keyword; self.actor = actor; self.size = size
            self.move = move; self.shots = shots; self.x = x; self.y = y
            initialCount = stats.count
            facing = side == 0 ? "ne" : "sw"
        }

        /// Everything a stack is in battle, as a saved combat keeps it (re/combat_save_spec.md §3).
        public struct Saved: Codable {
            public var id, side: Int
            public var stats: Combatant
            public var keyword, actor: String
            public var modelOverride, size, move, shots, x, y: Int
            public var facing: String
            public var acted, waited, defended, retaliated: Bool
            public var moraleRoll: Int, moraleChecked, goodMorale, badMorale: Bool
            public var moved: Float
            public var initialCount: Int
            public var durations: [Int: Int]
            public var blocking: Bool
            public var pendingDamage, poison, plague, regeneration: Int
            public var turnStarted: Bool
            public var boundBy: Int?
            public var hypnotized: Bool
            public var caster: Caster?
            public var summoned: Bool
            public var summonedBy: Int?
            public var permanentlyLost: Int
            public var powers: [Int: Int]
            public var martyr, leechedBy: Int?
            public var deathHandled: Bool
            public var adventureEffects: Set<Int>? = nil   // (absent in older saves)
        }
        public var saved: Saved {
            Saved(id: id, side: side, stats: stats, keyword: keyword, actor: actor, modelOverride: modelOverride, size: size, move: move, shots: shots,
                  x: x, y: y, facing: facing, acted: acted, waited: waited, defended: defended, retaliated: retaliated, moraleRoll: moraleRoll,
                  moraleChecked: moraleChecked, goodMorale: goodMorale, badMorale: badMorale, moved: moved, initialCount: initialCount,
                  durations: durations, blocking: blocking, pendingDamage: pendingDamage, poison: poison, plague: plague, regeneration: regeneration,
                  turnStarted: turnStarted, boundBy: boundBy, hypnotized: hypnotized, caster: caster, summoned: summoned, summonedBy: summonedBy,
                  permanentlyLost: permanentlyLost, powers: powers, martyr: martyr, leechedBy: leechedBy, deathHandled: deathHandled,
                  adventureEffects: adventureEffects.isEmpty ? nil : adventureEffects)
        }
        init(saved s: Saved) {
            id = s.id; side = s.side; stats = s.stats; keyword = s.keyword; actor = s.actor; modelOverride = s.modelOverride; size = s.size
            move = s.move; shots = s.shots; x = s.x; y = s.y; facing = s.facing; acted = s.acted; waited = s.waited; defended = s.defended
            retaliated = s.retaliated; moraleRoll = s.moraleRoll; moraleChecked = s.moraleChecked; goodMorale = s.goodMorale; badMorale = s.badMorale
            moved = s.moved; initialCount = s.initialCount; durations = s.durations; blocking = s.blocking; pendingDamage = s.pendingDamage
            poison = s.poison; plague = s.plague; regeneration = s.regeneration; turnStarted = s.turnStarted; boundBy = s.boundBy
            hypnotized = s.hypnotized; caster = s.caster; summoned = s.summoned; summonedBy = s.summonedBy; permanentlyLost = s.permanentlyLost
            powers = s.powers; martyr = s.martyr; leechedBy = s.leechedBy; deathHandled = s.deathHandled
            adventureEffects = s.adventureEffects ?? []
        }
    }

    public struct Fighter {
        public var stats: Combatant; public var keyword: String; public var actor: String; public var size: Int; public var move: Int; public var shots: Int
        /// The army slot (0...6) the stack sits in; it picks the deployment cell.
        public var slot: Int
        public var caster: Caster? = nil
        /// The army member's adventure spells (Hero.adventureEffects / Hero.Stack.adventureEffects).
        public var adventureEffects: Set<Int> = []
        public init(stats: Combatant, keyword: String, actor: String, size: Int, move: Int, shots: Int, slot: Int = -1, caster: Caster? = nil, adventureEffects: Set<Int> = []) {
            self.stats = stats; self.keyword = keyword; self.actor = actor; self.size = size; self.move = move; self.shots = shots; self.slot = slot
            self.caster = caster; self.adventureEffects = adventureEffects
        }
    }

    /// What just happened, for the screen to animate in order.
    public enum Event {
        /// `path` excludes `from`; `flying` moves take off, fly straight and land (t_play_combat_flight).
        case move(unit: Int, path: [(Int, Int)], from: (Int, Int), flying: Bool)
        /// `left`: the creatures of the struck stack after the blow (the screen shows counts as the events play).
        case melee(unit: Int, target: Int, damage: Int, killed: Int, left: Int)
        case shoot(unit: Int, target: Int, damage: Int, killed: Int, left: Int)
        case die(unit: Int)
        case morale(unit: Int, good: Bool)
        /// The luck of the stack about to be struck: good (it takes a third less) or bad (half more).
        case luck(unit: Int, good: Bool)
        /// A creature ability or its spell took hold: `name` is the spell animation
        /// (animation.spell.<name>), with any damage it did.
        case effect(unit: Int, name: String, damage: Int, killed: Int, left: Int)
        case defend(unit: Int)
        case wait(unit: Int)
        /// The next blow starts together with the one before it (a simultaneous melee exchange).
        case together
        /// The blow just made was blocked (0x5f3f20): the stack plays block, the Block window and sound.
        case blocked(unit: Int)
        case newRound(Int)
        case finished(attackerWon: Bool)
        /// A spell cast by `unit` (its cast animation and the spell's sound), then per target:
        case cast(unit: Int, spell: Int, targets: [Int])
        /// ...the spell's animation on the target (animation.spell.<keyword>), damage done or healed (negative).
        case spellHit(unit: Int, spell: Int, damage: Int, killed: Int, left: Int)
        /// A spell the target resisted.
        case resisted(unit: Int, spell: Int)
        /// A stack a spell brought onto the field.
        case summon(unit: Int)
        /// The bodies of a dead stack are gone (raised from, eaten by Acid, sacrificed): its corpse fades.
        case bodiesGone(unit: Int)
        /// The bodies of a dead stack all raised into stack `by`, standing on exactly its cells: the
        /// corpse vanishes at once (alpha 0, 0x805c37) and `by` is at alpha 15 (0x805c5a), no fade in.
        case bodiesHidden(unit: Int, by: Int)
        /// The castle gate struck (and broken).
        case gateHit(unit: Int, damage: Int, broken: Bool)
        /// The cell an area spell was aimed at (heroes4.exe keeps it at spell +0x38); right after its `.cast`.
        case castAt(unit: Int, spell: Int, cell: (Int, Int))
        /// A stack a spell moved: Teleport (fade out, move, fade in), Displacement (pushed, sliding).
        case teleported(unit: Int, from: (Int, Int), to: (Int, Int))
        case displaced(unit: Int, from: (Int, Int), to: (Int, Int))
        /// Dead creatures brought back by `spell` (Resurrection, Rebirth, the raising spells): `rose` when
        /// the stack had none alive (it gets up with its die animation played backwards).
        case revived(unit: Int, spell: Int, count: Int, rose: Bool)
        /// A phantom copy (`unit`) of the stack `of` (Phantom Image, Create Illusion).
        case phantom(unit: Int, of: Int)
        /// Spell-made ground: Quicksand's cells, Smoke's 4 x 4 cloud, Rock Growth's rock.
        case obstacle(spell: Int, cells: [(Int, Int)])
    }

    public internal(set) var units: [Unit] = []
    public internal(set) var field: Battlefield
    public private(set) var round = 0
    public internal(set) var order: [Int] = []
    public internal(set) var events: [Event] = [] { didSet { version &+= 1 } }
    public internal(set) var experience = 0
    public private(set) var finished: Bool? = nil

    /// Quick Combat (the option [0xac117b] -> 0x80a596, t_quick_combat 0x8462f0 run by 0x848660):
    /// the battle is fought out by the quick rules from the deployed stacks as they stand, the units
    /// left as it leaves them, and only the results dialog follows (0x848770 -> 0x7fc440 ->
    /// 0x7fc4a0 -> 0x6a9e30, for a local human side). Both sides strike even when a human
    /// fights (the difficulty's factor 0x80a618 is only for battles without one).
    public func settleQuickly(seed: Int) {
        let a = units.filter { $0.side == 0 && !$0.summoned }, d = units.filter { $0.side == 1 && !$0.summoned }
        let r = QuickCombat.fight(attackers: a.map(\.stats), defenders: d.map(\.stats), seed: seed)
        for (u, c) in zip(a, r.attackers) { u.stats = c }
        for (u, c) in zip(d, r.defenders) { u.stats = c }
        experience = r.experience; round = r.rounds; finished = r.attackerWon
        order = []; events = []
    }
    /// The side the local (human) player commands; the computer commands the other one. The
    /// combat window keeps it (+0x468 / +0x474 per side, 0x5737e0; the results dialog's +0xf8):
    /// side 0 when the player's army attacks, side 1 when a computer army attacks one of his
    /// towns (0x80a080 -> 0x80a786: the human defender's battle opens the same combat window).
    public var localSide = 0
    /// Did the local player win (0x6ac14a: local side 0 and the defender beaten, or local side 1
    /// and the attacker beaten)? nil while the battle goes on.
    public var localWon: Bool? { finished.map { $0 == (localSide == 0) } }
    var rng: GameRandom

    /// A side's living stacks as the army keeps them (summoned ones go), with their members'
    /// adventure spells.
    public func survivingStacks(_ side: Int) -> [Hero.Stack] {
        units.filter { $0.side == side && !$0.stats.isHero && $0.alive && !$0.summoned }.map { Hero.Stack(creature: $0.keyword, count: $0.stats.count, adventureEffects: $0.adventureEffects) }
    }
    public var current: Unit? { order.first.flatMap { id in units.first { $0.id == id } } }
    public func unit(_ id: Int) -> Unit { units.first { $0.id == id }! }

    /// A stack in an army slot, as the split leaves it.
    public struct ArmySlot {
        public var creature: String; public var count: Int; public var backRow: Bool
        public init(creature: String, count: Int, backRow: Bool) { self.creature = creature; self.count = count; self.backRow = backRow }
    }
    /// Preferred slots (heroes4.exe 0x9842a8): melee stacks take the front line (0, 2, 4, 6 face
    /// the enemy in every formation), ranged stacks and heroes the back line.
    public static let slotOrder = [[2, 4, 0, 6, 3, 1, 5], [3, 1, 5, 2, 4, 0, 6]]

    /// An army without a hero before battle (heroes4.exe 0x62da90): its stacks move to their
    /// preferred slots, then while the enemy has more stacks each stack of more than one creature
    /// splits into up to 4 (melee) or 3 (back row) even parts, no more than the enemy's excess + 1,
    /// the free preferred slots allow, or that kind's share; the original keeps the remainder.
    public static func splitArmy(_ stacks: [ArmySlot], enemyStacks: Int) -> [ArmySlot?] {
        var slots = [ArmySlot?](repeating: nil, count: 7)
        var kinds = [0, 0]
        for st in stacks where st.count > 0 {
            let c = st.backRow ? 1 : 0
            kinds[c] += 1
            if let slot = slotOrder[c].first(where: { slots[$0] == nil }) { slots[slot] = st }
        }
        let own = slots.compactMap { $0 }.count
        var excess = enemyStacks - own
        guard excess > 0, own > 0 else { return slots }
        var done = [Bool](repeating: false, count: 7)
        for s in 0..<7 where !done[s] {
            guard let st = slots[s] else { continue }
            let c = st.backRow ? 1 : 0
            if st.count > 1 {
                let most = min(c == 1 ? 3 : 4, excess + 1)
                var pieces = 1
                for k in 0..<most where slotOrder[c][k] != s && slots[slotOrder[c][k]] == nil { pieces += 1 }
                pieces = min(pieces, st.count, most / max(1, kinds[c]))
                if pieces > 1 {
                    excess -= pieces - 1
                    var left = pieces, k = 0
                    for _ in 1..<pieces {
                        while k < 7, slotOrder[c][k] == s || slots[slotOrder[c][k]] != nil { k += 1 }
                        guard k < 7 else { break }
                        let target = slotOrder[c][k]
                        let n = slots[s]!.count / left
                        slots[target] = ArmySlot(creature: st.creature, count: n, backRow: st.backRow)
                        slots[s]!.count -= n
                        done[target] = true
                        left -= 1
                    }
                }
            }
            done[s] = true
            kinds[c] -= 1
        }
        return slots
    }

    /// Army formations (t_creature_array +0x2c, set by the army dialog's buttons).
    /// 5: both armies of a field battle on ships' decks (0x62d987: the battle's naval flag).
    public enum Formation: Int { case loose = 0, tight = 1, square = 2, siege = 3, castle = 4, ship = 5 }

    /// Deployment cells, heroes4.exe 0xaae8b8 (filled by the initializer at 0x6246f0):
    /// [formation][side][army slot] = (x, y). Formations 3 and 4 are the siege ones and 5
    /// the ship deck; side 0 attacks from the bottom left, side 1 defends at the top right.
    public static let deployment: [[[(Int, Int)]]] = [
        [[(76, 51), (85, 55), (76, 60), (85, 64), (76, 69), (85, 73), (76, 78)],
         [(33, 32), (24, 37), (33, 41), (24, 46), (33, 50), (24, 55), (33, 59)]],
        [[(77, 54), (84, 57), (77, 61), (84, 64), (77, 68), (84, 71), (77, 75)],
         [(32, 35), (25, 39), (32, 42), (25, 46), (32, 49), (25, 53), (32, 56)]],
        [[(77, 57), (84, 57), (77, 64), (84, 64), (77, 71), (84, 71), (91, 64)],
         [(32, 39), (25, 39), (32, 46), (25, 46), (32, 53), (25, 53), (18, 46)]],
        [[(76, 51), (85, 55), (76, 60), (85, 64), (76, 69), (85, 73), (76, 78)],
         [(43, 23), (43, 31), (43, 40), (43, 49), (43, 57), (43, 67), (43, 74)]],
        [[(76, 51), (85, 55), (76, 60), (85, 64), (76, 69), (85, 73), (76, 78)],
         [(43, 23), (36, 38), (43, 40), (25, 50), (43, 57), (36, 61), (43, 74)]],
        [[(71, 41), (78, 48), (71, 48), (78, 55), (71, 55), (78, 62), (71, 62)],
         [(31, 62), (24, 55), (31, 55), (24, 48), (31, 48), (24, 41), (31, 41)]]]

    /// The rule tables (summoned and raised creatures, the summon divisor).
    public var tables: RuleTables?
    /// Spell-made ground: quicksand cells (bit 2 of the cell byte, 0x7f1920) and smoke cells (bit 0x20,
    /// 0x877460), for the rest of the battle.
    public internal(set) var quicksand: Set<Int> = [], smoke: Set<Int> = []
    func onQuicksand(_ x: Int, _ y: Int, _ size: Int) -> Bool {
        for i in 0..<size { for j in 0..<size where quicksand.contains(Battlefield.key(x + i, y + j)) { return true } }
        return false
    }
    /// Does the straight line between two world points pass one of these cells?
    func crosses(_ cells: Set<Int>, _ a: (Float, Float), _ b: (Float, Float)) -> Bool {
        let d = max(abs(b.0 - a.0), abs(b.1 - a.1))
        let steps = max(1, Int(d * 2))
        for k in 1..<steps {
            let t = Float(k) / Float(steps)
            let x = Int((a.0 + (b.0 - a.0) * t).rounded(.down)), y = Int((a.1 + (b.1 - a.1) * t).rounded(.down))
            if cells.contains(Battlefield.key(x, y)) { return true }
        }
        return false
    }
    /// The schools whose grail each side's kingdom holds (battle +0x344[side], read by 0x410040);
    /// the caller fills it -- the exe's source object was not identified.
    public var grails: [Set<String>] = [[], []]
    /// A creature's combat model and footprint (combat_actor), for stacks spells bring in.
    public var creatureModel: ((CreatureDef) -> (actor: String, size: Int))?

    public init(field: Battlefield, attackers: [Fighter], defenders: [Fighter], seed: Int, formations: (Formation, Formation) = (.loose, .loose), tables: RuleTables? = nil) {
        self.field = field
        self.tables = tables
        rng = GameRandom(seed: seed)
        var id = 0
        // deployment (heroes4.exe 0x62df10): each army slot has its cell in the formation's
        // table, the stack's footprint centred on it ((size - 1) / 2 back on both axes)
        for (side, list) in [(0, attackers), (1, defenders)] {
            let formation = side == 0 ? formations.0 : formations.1
            let table = Battle.deployment[formation.rawValue][side]
            var bySlot: [Int: Int] = [:]
            for (k, f) in list.enumerated() {
                let slot = f.slot >= 0 ? f.slot : k
                let (sx, sy) = table[min(slot, 6)]
                let tx = sx - (f.size - 1) / 2, ty = sy - (f.size - 1) / 2
                var placed = false
                for r in 0..<24 where !placed {
                    for dx in -r...r { for dy in -r...r where !placed && max(abs(dx), abs(dy)) == r {
                        let x = tx + dx, y = ty + dy
                        if field.fits(x, y, size: f.size), !overlaps(x, y, f.size, except: -1) {
                            let u = Unit(id: id, side: side, stats: f.stats, keyword: f.keyword, actor: f.actor, size: f.size, move: f.move, shots: f.shots, x: x, y: y)
                            u.caster = f.caster ?? (f.stats.isHero ? nil : Caster(creature: f.keyword, spellPoints: f.stats.spellPoints, spellPower: f.stats.spellPower))
                            u.adventureEffects = f.adventureEffects
                            units.append(u)
                            bySlot[slot] = units.count - 1
                            placed = true
                        }
                    } }
                }
                id += 1
            }
            // tight and square close the ranks: stacks slide toward a neighbour (0x62e830)
            func pull(_ a: Int, _ b: Int, _ limit: Int) -> Bool {
                guard let i = bySlot[a], let j = bySlot[b] else { return false }
                return slide(units[i], toward: units[j], limit: limit)
            }
            switch formation {
            case .tight:
                if pull(2, 4, 1) { while pull(4, 2, 1) && pull(2, 4, 1) {} }
                _ = pull(0, 2, 100); _ = pull(6, 4, 100); _ = pull(1, 3, 100); _ = pull(5, 3, 100)
            case .square:
                _ = pull(2, 3, 100); _ = pull(0, 2, 100); _ = pull(4, 2, 100); _ = pull(1, 3, 100)
                _ = pull(5, 3, 100); _ = pull(6, 3, 100); _ = pull(0, 1, 100); _ = pull(4, 5, 100)
            case .loose, .siege, .castle, .ship: break
            }
        }
        siegeDeploy()
        // a hero's "cast once in combat" items (0x3a; e.g. the Cloak of Darkness + Ring of Light
        // set's Guardian Angel, the Angelfeather Cloak's Heavenly Shield) take hold as it is placed
        for u in units where u.stats.isHero { for s in u.stats.castAtStart { apply(s.spell, to: u, power: s.power) } }
        // the army members' adventure spells (0x5eb792): each combat spell takes hold with the power
        // the member itself would cast it with (vt+0x5c: 0x63dd90 creature, 0x72db90 hero), and goes
        // from the member, but Guardian Angel (0x5eb835)
        for u in units {
            let book = u.caster
            if book == nil { var c = Caster(level: 0, skills: [:], spells: [], spellPoints: 0); c.creature = !u.stats.isHero; u.caster = c }   // a stack without spells casts as a creature, at level 0
            for e in u.adventureEffects.sorted() where e < RuleTables.spells.count && RuleTables.spells[e].has("Cmb") {
                apply(e, to: u, power: power(e, by: u, creatures: tables))
                if e != 53 { u.adventureEffects.remove(e) }
            }
            u.caster = book
        }
        for side in 0..<2 { initialHealth[side] = units.filter { $0.side == side }.reduce(0) { $0 + $1.stats.totalHealth } }
        startRound()
    }

    /// heroes4.exe 0x62e830: the direction is the sign of the centre difference (whole cells,
    /// truncated), fixed at the start; the stack steps that way while it still fits, at most
    /// `limit` steps. Reports whether it moved.
    func slide(_ m: Unit, toward t: Unit, limit: Int) -> Bool {
        let dxw = (t.x * 16 + t.size * 8) - (m.x * 16 + m.size * 8), dyw = (t.y * 16 + t.size * 8) - (m.y * 16 + m.size * 8)
        let dx = (dxw / 16).signum(), dy = (dyw / 16).signum()
        guard dx != 0 || dy != 0 else { return false }
        var steps = 0
        while steps < limit, field.fits(m.x + dx, m.y + dy, size: m.size), !overlaps(m.x + dx, m.y + dy, m.size, except: m.id) {
            m.x += dx; m.y += dy; steps += 1
        }
        return steps > 0
    }

    func overlaps(_ x: Int, _ y: Int, _ s: Int, except id: Int) -> Bool {
        units.contains { u in u.alive && u.id != id && x < u.x + u.size && u.x < x + s && y < u.y + u.size && u.y < y + s }
    }

    func startRound() {
        round += 1
        for u in units {
            u.acted = false; u.waited = false; u.defended = false; u.retaliated = false
            u.moraleRoll = rng.next() % 10; u.moraleChecked = false; u.goodMorale = false; u.badMorale = false
            u.moved = 0
        }
        for u in units { u.turnStarted = false }
        events.append(.newRound(round))
        checkEnd()
        guard finished == nil else { return }
        order = turnOrder(units.filter { $0.alive })
        checkMorale()
    }

    /// Morale (heroes4.exe 0x5f0020): mechanical and undead creatures have none; otherwise the
    /// stack's morale from its army plus the side's loss penalty, clamped to -10...10.
    /// Sorrow forces -10 and Mirth +10 first (they work on undead and mechanical stacks too); then
    /// the Morale spell +5 and Despair -10, clamped.
    public func morale(_ u: Unit) -> Int {
        if u.stats.under(145) { return -10 }
        if u.stats.under(148) { return 10 }
        if u.stats.has("mechanical") || u.stats.has("undead") { return 0 }
        var m = u.stats.morale + lossPenalty[u.side]
        if u.stats.under(103) { m += 5 }
        if u.stats.under(25) { m -= 10 }
        return min(10, max(-10, m))
    }
    /// Luck (heroes4.exe 0x5eff50): Fortune forces +10, Misfortune -10; otherwise the stack's luck
    /// from its army and items, +5 under Luck, clamped. No creature is without luck.
    public func luck(_ u: Unit) -> Int {
        if u.stats.under(48) { return 10 }
        if u.stats.under(102) { return -10 }
        return min(10, max(-10, u.stats.luck + (u.stats.under(70) ? 5 : 0)))
    }
    /// The luck of the stack struck, rolled when a blow lands (0x5f2c50, battle stream tag 0x1b):
    /// good luck (roll % 10 < luck) leaves two thirds of the damage, bad luck (roll < -luck) adds half.
    func luckyDamage(_ t: Unit, _ dmg: Int) -> Int {
        let l = luck(t)
        guard l != 0 else { return dmg }
        let roll = rng.next() % 10
        if roll < l { events.append(.luck(unit: t.id, good: true)); return max(1, 2 * dmg / 3) }
        if roll < -l { events.append(.luck(unit: t.id, good: false)); return dmg + dmg >> 1 }
        return dmg
    }

    /// Alignments in the game's order (life, order, death, chaos, nature, might).
    public static let alignments = ["life", "order", "death", "chaos", "nature", "might"]
    /// How two alignments get on (0x51ecf0): 0 the same, 1 neighbours on the wheel of the first
    /// five, 2 when either is might, 3 opposed; morale for each is 0, -1, -2, -5 (0xa643f8).
    static func relation(_ a: Int, _ b: Int) -> Int {
        if a == b { return 0 }
        if a == 5 || b == 5 { return 2 }
        let d = ((a - b + 5) % 5 + 5) % 5
        return d == 1 || d == 4 ? 1 : 3
    }
    /// A stack's morale from the army it is in (0x640310): +1, then for every alignment present
    /// (heroes included) the relation's penalty, and -2 with undead in the army unless it is death.
    public static func armyMorale(own: String, army: [(alignment: String, undead: Bool)]) -> Int {
        let me = alignments.firstIndex(of: own.lowercased()) ?? 0
        var m = 1
        for a in Set(army.compactMap { alignments.firstIndex(of: $0.alignment.lowercased()) }) { m += [0, -1, -2, -5][relation(me, a)] }
        if army.contains(where: { $0.undead }) && me != 2 { m -= 2 }
        return m
    }

    /// Losses sap morale (0x576390): each side's loss is -(10 x hit points lost / hit points at the
    /// start), and a side that has lost more than the enemy takes the difference.
    var initialHealth = [0, 0]
    var lossPenalty = [0, 0]
    func updateLossMorale() {
        var loss = [0, 0]
        for side in 0..<2 where initialHealth[side] > 0 {
            let now = units.filter { $0.side == side && $0.alive }.reduce(0) { $0 + $1.stats.totalHealth }
            if now < initialHealth[side] { loss[side] = (now - initialHealth[side]) * 10 / initialHealth[side] }
        }
        for side in 0..<2 { lossPenalty[side] = min(0, loss[side] - loss[1 - side]) }
    }
    /// The unit coming up checks its morale once a round (0x5f3710): bad when 9 - roll < -morale,
    /// and it falls behind everyone who kept their +1000; good when roll < morale.
    func checkMorale() {
        updateLossMorale()
        // the unit coming up: what acts at the start of its turn, then a lost turn (Blind, Stun,
        // Terror, Confusion; Frozen silently) -- its durations count down all the same
        while finished == nil, let u = current {
            if !u.turnStarted {
                u.turnStarted = true
                startOfTurn(u)
                checkEnd()
                if finished != nil { return }
                if !u.alive { order.removeFirst(); if order.isEmpty { startRound(); return }; continue }
            }
            guard u.disabled else { break }
            if u.frozen == 0 {
                let lost = [11: "Blind", 154: "Stun", 180: "Terror", 21: "Confusion", 174: "Summon Stinkbug"].first { u.durations[$0.key] != nil }
                if let l = lost { events.append(.effect(unit: u.id, name: RuleTables.spells[l.key].keyword, damage: 0, killed: 0, left: u.stats.count)) }
            }
            u.acted = true
            order.removeFirst()
            countDown(u)
            if order.isEmpty { startRound(); return }
        }
        while finished == nil, let u = current, !u.moraleChecked {
            u.moraleChecked = true
            let m = morale(u)
            if 9 - u.moraleRoll < -m {
                u.badMorale = true
                events.append(.morale(unit: u.id, good: false))
                order = turnOrder(order.map { unit($0) })
            } else if u.moraleRoll < m {
                u.goodMorale = true
                events.append(.morale(unit: u.id, good: true))
            }
        }
        if finished == nil, current?.disabled == true { checkMorale(); return }
        // a unit that defended keeps its doubled defence until its own next turn (0x567ef0)
        current?.stats.defending = false
    }

    /// The turn key (heroes4.exe 0x5f3110): Speed, +1000 unless morale failed, +1000 for good
    /// morale (before the check: when the roll is under the morale), and negated for a unit that
    /// waited. The highest key acts next (0x56f3b0), so waiting units come last, slowest first.
    func turnKey(_ u: Unit) -> Int {
        var k = speed(u) + (u.badMorale ? 0 : 1000)
        if u.moraleChecked ? u.goodMorale : u.moraleRoll < morale(u) { k += 1000 }
        return u.waited ? -k : k
    }
    /// Speed and move with spells (0x5eda70 / 0x5efba0): Haste or Speed +3 speed (not together)
    /// and the Speed Potion another +3 (0x5edac4); Haste or Speed +900 move points, i.e. 9 cells
    /// (0x5efc13, move points = Move x 100); then Aging halves, and Slow, Fatigue or Bind Flyer halve once.
    public func speed(_ u: Unit) -> Int {
        var s = u.stats.speed + (u.stats.under(55) || u.stats.under(104) ? 3 : 0) + (u.stats.under(146) ? 3 : 0)
        if u.stats.aged || u.stats.under(1) { s /= 2 }
        if u.stats.under(105) || u.stats.under(141) || u.stats.under(7) { s /= 2 }
        return s
    }
    public func moveCells(_ u: Unit) -> Float {
        var m = Float(u.move) + (u.stats.under(55) || u.stats.under(104) ? 9 : 0)
        if u.stats.aged || u.stats.under(1) { m /= 2 }
        if u.stats.under(105) || u.stats.under(141) || u.stats.under(7) { m /= 2 }
        return m
    }
    func turnOrder(_ list: [Unit]) -> [Int] {
        list.sorted { a, b in
            let ka = turnKey(a), kb = turnKey(b)
            return ka != kb ? ka > kb : (a.side != b.side ? a.side < b.side : a.id < b.id)
        }.map { $0.id }
    }

    static let steps: [(dx: Int, dy: Int, cost: Float)] = [(1, 0, 1), (-1, 0, 1), (0, 1, 1), (0, -1, 1), (1, 1, 1.5), (-1, -1, 1.5), (1, -1, 1.5), (-1, 1, 1.5)]
    public static func key(_ x: Int, _ y: Int) -> Int { x * Battlefield.size + y }

    /// Footprint positions the unit can reach, with the cost, within `budget` cells (its Move by default).
    public func reachable(_ u: Unit, budget: Float? = nil) -> [Int: Float] {
        let all = explore(u, budget: budget)
        // flyers and teleporters search in the air and land only on a free placement (path-map bit 2, 0x60dd61)
        guard u.stats.has("flying") || u.stats.has("teleport") else { return all }
        return all.filter { k, _ in
            let x = k / Battlefield.size, y = k % Battlefield.size
            return field.fits(x, y, size: u.size) && !overlaps(x, y, u.size, except: u.id)
        }
    }
    /// The cells of the movement shadow (heroes4.exe 0x57bae0 over the path map's cover pass
    /// 0x60ea14): every cell whose cheapest covering placement -- a place the unit can stop at, its
    /// whole footprint -- costs something and is reached this turn. So a big creature shades the
    /// full footprint of each place it can move to, and never the cells it stands on (cost 0).
    public func movementShadow(_ u: Unit) -> Set<Int> {
        let n = Battlefield.size
        var out = Set<Int>()
        for (k, c) in reachable(u) where c > 0 {
            let x = k / n, y = k % n
            for i in 0..<u.size { for j in 0..<u.size where x + i < n && y + j < n { out.insert(Battle.key(x + i, y + j)) } }
        }
        for i in 0..<u.size { for j in 0..<u.size { out.remove(Battle.key(u.x + i, u.y + j)) } }
        return out
    }
    /// The unit's Move: halved by Aging; nothing while Bound.
    func moveBudget(_ u: Unit) -> Float {
        if u.boundBy != nil { return 0 }
        return moveCells(u)
    }
    /// Path costs; Flying (and Teleport) pass over obstacles and creatures, landing only on free cells.
    /// Teleport (ability 74, path finder +0x50, 0x60c74d) searches as a flyer does -- over obstacles,
    /// creatures, walls and the gate, no moat or quicksand costs (0x60d04a) -- but pays no extra for
    /// crossing a wall (0x60d79d) and is never held by zones of control (0x60d87d); like everyone it
    /// goes as far as its Move. Bind Flyer (effect 7) takes flight away (Combatant.has), not teleport.
    func explore(_ u: Unit, budget: Float? = nil) -> [Int: Float] {
        let limit = budget ?? moveBudget(u)
        let cacheKey = "\(u.id)|\(u.x)|\(u.y)|\(limit)|\(version)"
        if let hit = exploreCache[cacheKey] { return hit }
        let teleports = u.stats.has("teleport")
        let flies = teleports || u.stats.has("flying")
        let n = Battlefield.size
        // where the footprint may stand, worked out once per search
        var blocked = [Bool](repeating: false, count: n * n)
        // a castle's defenders path through their own closed gate (0x60cc00)
        let throughGate = field.castleLevel > 0 && !field.gateDestroyed && side(of: u) == 1
        func standOK(_ x: Int, _ y: Int) -> Bool {
            if field.fits(x, y, size: u.size) { return true }
            guard throughGate else { return false }
            for i in 0..<u.size { for j in 0..<u.size where !(field.isOpen(x + i, y + j) || field.gateCells.contains(Battlefield.key(x + i, y + j))) { return false } }
            return true
        }
        for x in 0..<n { for y in 0..<n {
            blocked[x * n + y] = flies ? (x + u.size > n || y + u.size > n) : !(standOK(x, y) && !overlaps(x, y, u.size, except: u.id))
        } }
        var fits = [Bool](repeating: false, count: n * n)
        if !flies { for x in 0..<n { for y in 0..<n { fits[x * n + y] = standOK(x, y) } } }
        // the moat: a walker with more than 4 cells of move pays a quarter of it for each moat cell (0x6257a0)
        // Terrain Walk: no moat or quicksand costs (0x6257a0 returns early)
        let terrainWalk = u.stats.under(179)
        let moatCost: Float? = !flies && !terrainWalk && !field.moat.isEmpty && moveCells(u) > 4 ? moveCells(u) / 4 : nil
        // Quicksand (0x6257a0 / 0x60d1fc): a step whose footprint touches it costs half the full move, a cell at least
        let sandCost: Float? = !flies && !terrainWalk && !quicksand.isEmpty ? max(1, moveCells(u) / 2) : nil
        // the castle's path-map marks (0x60cc00 -> 0x60e4a0, placements whose footprint overlaps the
        // piece): walls (kind 0x24) and the closed gate (0x22, while 0x5c0970 says closed) carry flag
        // 0x40 for everyone; an arrow tower (0x23) carries 0x20 unless a creature stands on its centre
        // (0x570ef0) -- for a flyer, unless that creature is the flyer itself [I]
        let castle = field.castleLevel > 0
        var overWall = [Bool](), onTowerAt = [Bool]()
        if castle {
            overWall = [Bool](repeating: false, count: n * n)
            func mark(_ c: Int, _ into: inout [Bool]) {
                let cx = c / n, cy = c % n
                for x in max(0, cx - u.size + 1)...cx { for y in max(0, cy - u.size + 1)...cy { into[x * n + y] = true } }
            }
            for c in field.walls { mark(c, &overWall) }
            if !field.gateDestroyed { for c in field.gateCells { mark(c, &overWall) } }
            if !field.towerRects.isEmpty {
                onTowerAt = [Bool](repeating: false, count: n * n)
                for t in field.towerRects {
                    let cx = t.x + t.w / 2, cy = t.y + t.h / 2
                    if let o = units.first(where: { $0.alive && cx >= $0.x && cx < $0.x + $0.size && cy >= $0.y && cy < $0.y + $0.size }), !flies || o.id == u.id { continue }
                    for i in 0..<t.w { for j in 0..<t.h { mark(Battlefield.key(t.x + i, t.y + j), &onTowerAt) } }
                }
            }
        }
        // a flyer crossing a wall or the closed gate inwards (direction 7, 0, 1 of 0x705b80: x falling)
        // pays (Move - 2) / (size + 1) cells for each such placement, at least 1 (0x60d7ab, 0x60dc69):
        // over a 2-cell wall that is the whole Move but 2 cells
        let wallCost = teleports ? 1 : max(1, Float((Int((moveCells(u) * 100).rounded()) - 200) / (u.size + 1)) / 100)
        var dist = [Float](repeating: .infinity, count: n * n)
        var parent = [Int](repeating: -1, count: n * n)
        dist[u.x * n + u.y] = 0
        // a binary heap of (cost, cell)
        var heap: [(Float, Int)] = [(0, u.x * n + u.y)]
        func push(_ e: (Float, Int)) {
            heap.append(e); var i = heap.count - 1
            while i > 0 { let p = (i - 1) / 2; if heap[p].0 <= heap[i].0 { break }; heap.swapAt(p, i); i = p }
        }
        func pop() -> (Float, Int) {
            let top = heap[0]; let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last; var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1; var m = i
                    if l < heap.count, heap[l].0 < heap[m].0 { m = l }
                    if r < heap.count, heap[r].0 < heap[m].0 { m = r }
                    if m == i { break }
                    heap.swapAt(i, m); i = m
                }
            }
            return top
        }
        // zones of control (heroes4.exe 0x572370, used by the path finder 0x60d610): standing next
        // to an enemy, every step costs a quarter of the unit's movement more, except straight
        // towards or away from that enemy; the extra comes before a diagonal's x 1.5. A flyer is
        // held only by flying enemies; Ignore Zones of Control is never held.
        let zoc = u.stats.has("ignore_zones_of_control") || teleports ? [] : units.filter { e in
            e.alive && e.id != u.id && side(of: e) != side(of: u) && (!flies || e.stats.has("flying"))
        }
        let zocCost = moveCells(u) / 4
        var out: [Int: Float] = [:]
        while !heap.isEmpty {
            let (c, k) = pop()
            if c > dist[k] { continue }
            out[k] = c
            let x = k / n, y = k % n
            // the axes along which this cell may be left freely (nil: not held at all)
            var free: [(Int, Int)]? = nil
            for e in zoc where Battle.touches(x, y, u.size, e) {
                let dx = e.centre.0 - (Float(x) + Float(u.size) / 2), dy = e.centre.1 - (Float(y) + Float(u.size) / 2)
                let a = (atan2(dy, dx) / (Float.pi / 4)).rounded()
                let d = (Int(a) % 8 + 8) % 8
                let dirs = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
                free = (free ?? []) + [dirs[d], dirs[(d + 4) % 8]]
            }
            for s in Battle.steps {
                let nx = x + s.dx, ny = y + s.dy
                guard nx >= 0, ny >= 0, nx < n, ny < n else { continue }
                let nk = nx * n + ny
                var nc = c + s.cost
                if let m = moatCost, field.moat.contains(Battlefield.key(nx, ny)) { nc = c + max(s.cost, m) }
                if let q = sandCost, onQuicksand(nx, ny, u.size) { nc = c + max(s.cost, q) }
                if castle {
                    // the step's base cost (0x60dc22...0x60dc87), before zones of control and a diagonal's x 1.5
                    let fromTower = !onTowerAt.isEmpty && onTowerAt[k], toTower = !onTowerAt.isEmpty && onTowerAt[nk]
                    var base: Float? = nil
                    if fromTower {   // on the tower: free; off it: 4 cells from the start, else the whole Move
                        base = toTower ? (flies && blocked[nk] ? 1 : 0) : (c == 0 ? 4 : moveCells(u))
                    } else if toTower, !flies {
                        base = 4   // a walker climbs a tower for 4 cells (path cost 400, 0x60d1f5)
                    } else if flies, s.dx == -1, overWall[nk] {
                        base = wallCost
                    }
                    if let b = base { nc = c + b * s.cost }
                }
                if let f = free, !f.contains(where: { $0 == (s.dx, s.dy) }) { nc += zocCost * s.cost }
                guard nc <= limit + 0.001, !blocked[nk] else { continue }
                if s.cost > 1, !flies {
                    let a = (x + s.dx) * n + y, b = x * n + y + s.dy
                    guard (x + s.dx < n && fits[a]) || (y + s.dy < n && fits[b]) else { continue }
                }
                if nc < dist[nk] { dist[nk] = nc; parent[nk] = k; push((nc, nk)) }
            }
        }
        if exploreCache.count > 64 { exploreCache.removeAll(); parentCache.removeAll() }
        exploreCache[cacheKey] = out
        parentCache[cacheKey] = parent
        return out
    }
    /// Searches keep until anything happens on the field.
    var exploreCache: [String: [Int: Float]] = [:]
    /// Each searched cell's predecessor on its cheapest path (-1: none), per search.
    var parentCache: [String: [Int]] = [:]
    var version = 0

    /// Cells of movement needed to reach a position ignoring this turn's limit (for the turns shown by the walk cursor).
    public func cost(_ u: Unit, to x: Int, _ y: Int) -> Float? {
        reachable(u, budget: moveBudget(u) * 12)[Battle.key(x, y)]
    }

    public func path(_ u: Unit, to gx: Int, _ gy: Int) -> [(Int, Int)]? {
        if u.stats.has("teleport") {   // Teleport: straight there
            return reachable(u)[Battle.key(gx, gy)] != nil ? [(gx, gy)] : nil
        }
        if u.stats.has("flying") {   // a flight (t_play_combat_flight) goes straight over everything
            guard reachable(u)[Battle.key(gx, gy)] != nil else { return nil }
            let n = max(abs(gx - u.x), abs(gy - u.y))
            var line: [(Int, Int)] = []
            for i in stride(from: 1, through: n, by: 1) {
                let f = Float(i) / Float(n)
                let x = u.x + Int((Float(gx - u.x) * f).rounded()), y = u.y + Int((Float(gy - u.y) * f).rounded())
                line.append((x, y))
            }
            return line
        }
        _ = explore(u)
        guard reachable(u)[Battle.key(gx, gy)] != nil,
              let parent = parentCache["\(u.id)|\(u.x)|\(u.y)|\(moveBudget(u))|\(version)"] else { return nil }
        var out: [(Int, Int)] = []
        var k = Battle.key(gx, gy)
        let start = Battle.key(u.x, u.y)
        while k != start {
            out.append((k / Battlefield.size, k % Battlefield.size))
            k = parent[k]
            if k < 0 || out.count > Battlefield.size * Battlefield.size { return nil }
        }
        return out.reversed()
    }

    /// Do two footprints touch (share an edge or a corner)?
    public static func adjacent(_ a: Unit, _ b: Unit) -> Bool {
        a.x <= b.x + b.size && b.x <= a.x + a.size && a.y <= b.y + b.size && b.y <= a.y + a.size
    }
    public static func touches(_ x: Int, _ y: Int, _ s: Int, _ b: Unit) -> Bool {
        x <= b.x + b.size && b.x <= x + s && y <= b.y + b.size && b.y <= y + s
    }
    /// The facing for a world direction (heroes4.exe 0x51ee00): the world angle atan2(dy, -dx) in
    /// whole degrees (truncated), in 45-degree sectors of the world grid: ((2r + 45) / 90) & 7 ->
    /// ne, e, se, s, sw, w, nw, n. (x runs down-left on screen, y down-right; z is ignored.)
    public static func facing(dx: Float, dy: Float) -> String {
        guard dx != 0 || dy != 0 else { return "ne" }
        let deg = Int(atan2(Double(dy), Double(-dx)) * 180 / .pi)
        let r = (360 + deg) % 360
        return AdvActor.facings[((2 * r + 45) / 90) & 7]
    }
    static func face(_ a: Unit, towards b: Unit) {
        a.facing = facing(dx: b.centre.0 - a.centre.0, dy: b.centre.1 - a.centre.1)
    }

    /// Distance between two units' centres in cells (the damage code's world distance >> 4).
    public static func distance(_ a: Unit, _ b: Unit) -> Float {
        let dx = a.centre.0 - b.centre.0, dy = a.centre.1 - b.centre.1
        return (dx * dx + dy * dy).squareRoot()
    }
    /// The ranged damage divisor (heroes4.exe 0x650dc0): No Range Penalty none; Short Range /2
    /// from 20 cells and /4 from 40; others /2 from 40 cells; doubled when an obstacle is in
    /// the way unless the shooter has No Obstacle Penalty.
    public func rangeDivisor(_ a: Unit, _ b: Unit) -> Int {
        let d = Int(Battle.distance(a, b))
        var div: Int
        if a.stats.has("long_range") || onTower(a) { div = 1 }
        else if a.stats.has("short_range") { div = d >= 40 ? 4 : d >= 20 ? 2 : 1 }
        else { div = d >= 40 ? 2 : 1 }
        let walled = !onTower(a) && field.crossesWall(a.centre, b.centre)
        // Smoke counts as an obstacle in the way (cell bit 0x20 -> obstruction level 1, 0x56ff60)
        let smoked = !smoke.isEmpty && crosses(smoke, a.centre, b.centre)
        if field.obstructed(a.centre, b.centre) || smoked || walled || onTower(b), !a.stats.has("siege_machine"), !onTower(a) { div *= 2 }
        return div
    }

    public func damageRange(_ a: Unit, _ b: Unit, ranged: Bool) -> (Int, Int) {
        let (lo, hi) = QuickCombat.damageRange(a.stats, b.stats, ranged: ranged)
        let div = ranged ? rangeDivisor(a, b) : 1
        return (max(1, lo / div), max(1, hi / div))
    }

    /// Living creatures: what Stun, Weakness, Poison, Aging and the mind spells work on.
    static func living(_ u: Unit) -> Bool { !u.stats.has("undead") && !u.stats.has("mechanical") && !u.stats.has("elemental") }

    /// The damage a blow does, rolled as its swing starts (0x575fe0 -> 0x5ee690, luck in 0x5f2c50),
    /// at most what the target has; nothing is applied.
    func rollBlow(_ a: Unit, _ b: Unit, ranged: Bool, secondary: Bool) -> (Int, Bool) {
        let before = b.stats.totalHealth
        a.stats.onQuicksand = onQuicksand(a.x, a.y, a.size)
        var dmg = QuickCombat.damage(a.stats, b.stats, rng: &rng, ranged: ranged, moved: ranged ? 0 : Int(a.moved))
        var stoned = false
        if ranged { dmg = max(1, dmg / rangeDivisor(a, b)) }
        // on a tower attack and defense double (0x5ee1d1 / 0x5f1ee7)
        if onTower(a) { dmg *= 2 }
        if onTower(b) { dmg = max(1, dmg / 2) }
        // a melee blow over the wall (0x570350): striking out of the castle x F, in / F, F = 1.25 / 1.5 / 2
        if !ranged, field.castleLevel > 0, field.crossesWall(a.centre, b.centre) {
            let f = [1.0, 1.25, 1.5, 2.0][min(3, field.castleLevel)]
            dmg = max(1, Int((Double(dmg) * (b.x >= a.x ? f : 1 / f)).rounded()))
        }
        // Stone Gaze (0x5ee990): 250/100/50/20 thousandths of a target of level 1/2/3/4 per
        // attacking creature are turned to stone, once that makes half a creature
        if !secondary, a.stats.has("stone_gaze"), Battle.living(b), !b.stats.has("blind"), !b.stats.has("magic_immunity") {
            let per = [250, 100, 50, 20][min(3, max(0, b.stats.level - 1))]
            if per * a.stats.count >= 500 { dmg += Int((Double(b.stats.hitPoints) * Double(per * a.stats.count) * 0.001).rounded()); stoned = true }
        }
        dmg = luckyDamage(b, dmg)
        return (min(dmg, before), stoned)
    }

    /// One blow of `a` on `b`, then what the attacker's and target's abilities add (heroes4.exe
    /// 0x553440, the attack's aftermath). `secondary` blows (3-headed, multiple, breath, area)
    /// only do damage.
    @discardableResult
    func hit(_ a: Unit, _ b: Unit, ranged: Bool, secondary: Bool = false) -> Int {
        let before = b.stats.totalHealth
        let (rolled, stoned) = rollBlow(a, b, ranged: ranged, secondary: secondary)
        // what a cut swing left recorded on the stack lands with this blow, a blocked one too (the flinch
        // still applies all of +0x9c0: 0x5fc6a0 -> 0x5ef720 -> 0x5ef290); the new blow is recorded only up
        // to the health left over (0x5f2ee1), and that is what its aftermath gets
        let stale = min(b.pendingDamage, before)
        b.pendingDamage = 0
        let dmg = min(rolled, before - stale)
        // a blocked blow does no damage (0x575fe0: 0 when the target's block flag is set)
        if b.blocking {
            let s = stale, k = s > 0 ? wound(b, s, by: a) : 0
            events.append(ranged ? .shoot(unit: a.id, target: b.id, damage: s, killed: k, left: b.stats.count)
                                 : .melee(unit: a.id, target: b.id, damage: s, killed: k, left: b.stats.count))
            events.append(.blocked(unit: b.id))
            if !b.alive { events.append(.die(unit: b.id)); b.boundBy = nil }
            return s
        }
        let killed = wound(b, stale + dmg, by: a)
        events.append(ranged ? .shoot(unit: a.id, target: b.id, damage: stale + dmg, killed: killed, left: b.stats.count)
                             : .melee(unit: a.id, target: b.id, damage: stale + dmg, killed: killed, left: b.stats.count))
        if !b.alive { events.append(.die(unit: b.id)); b.boundBy = nil }
        flushDeferred()
        // the Stone_Gaze window and the grey fade (t_stoning_animation, 0x553359)
        if stoned { events.append(.effect(unit: b.id, name: "stone_gaze", damage: 0, killed: 0, left: b.stats.count)) }
        if !secondary {
            // a simultaneous exchange rolls both blows first, the aftermath of both after (0x56ef40 / 0x5762a0)
            if heldAftermath != nil { heldAftermath!.append { [unowned self] in self.aftermath(a, b, ranged: ranged, damage: dmg, healthBefore: before) } }
            else { aftermath(a, b, ranged: ranged, damage: dmg, healthBefore: before) }
        }
        return dmg
    }

    /// Damage taken by a stack (the stack's damage function 0x5f2c50): Heavenly Shield's pool soaks
    /// it first (0x5ef3b7), Martyr passes it to its partner as far as the partner's hit points go;
    /// whole creatures die from the front; any damage ends Blind (0x5ef290); Guardian Angel brings
    /// back what the blow killed while it has lives (0x5f4f20); Pain Mirror sends half of it (after
    /// the attacker's resistance) back to the attacker. The attacker's side gets the experience.
    @discardableResult
    func wound(_ t: Unit, _ dmg: Int, by a: Unit?) -> Int {
        guard dmg > 0, t.alive else { return 0 }
        var d = dmg
        if t.stats.under(16), let pool = t.powers[16], pool > 0 {
            let soak = min(pool, d)
            d -= soak; t.powers[16] = pool - soak
            if pool - soak == 0 { remove(16, from: t) }
        }
        var transfer = 0
        if t.stats.under(79), let pid = t.martyr, let partner = units.first(where: { $0.id == pid }), partner.alive {
            transfer = min(d, partner.stats.totalHealth)
            d -= transfer
        }
        let healthBefore = t.stats.totalHealth
        let killed = t.stats.take(min(d, healthBefore))
        let dealt = healthBefore - t.stats.totalHealth
        if dmg > 0 { t.blind = 0 }
        if t.side == 1 { experience += killed * t.stats.experience }
        if transfer > 0, let pid = t.martyr, let partner = units.first(where: { $0.id == pid }) {
            let k = wound(partner, transfer, by: nil)
            deferred.append(.effect(unit: partner.id, name: "martyr", damage: transfer, killed: k, left: partner.stats.count))
            if !partner.alive { deferred.append(.die(unit: partner.id)); remove(79, from: t) }
        }
        if killed > 0, t.stats.under(53), let lives = t.powers[53], lives > 0 {
            t.adventureEffects.remove(53)   // it has saved the stack: the member's Immortality is spent (0x5f51b7)
            let n = min(killed, lives, deadCount(t))
            if n > 0 {
                let rose = !t.alive
                if !t.alive { t.stats.wounds = 0; t.deathHandled = false }
                t.stats.count += n
                t.powers[53] = lives - n
                if lives - n == 0 { remove(53, from: t) }
                deferred.append(.revived(unit: t.id, spell: 53, count: n, rose: rose))
            }
        }
        if let a = a, a.alive, t.stats.under(106), canTarget(106, by: t, a, anySide: true) {
            let r = resistance(a, to: 106)
            let back = r >= 100 ? 0 : ((100 - r) * (dealt + transfer) + 99) / 100
            let mirrored = min((back + 1) / 2, a.stats.totalHealth)
            if mirrored > 0 {
                let k = wound(a, mirrored, by: nil)
                deferred.append(.effect(unit: a.id, name: "pain mirror", damage: mirrored, killed: k, left: a.stats.count))
                if !a.alive { deferred.append(.die(unit: a.id)) }
            }
        }
        return killed
    }
    /// The on-hit effects held back while both blows of a simultaneous exchange are rolled.
    var heldAftermath: [() -> Void]? = nil
    /// When a stack's melee blow lands after its swing starts, in s at 100% (the screen sets it from the
    /// combat_actor: hit frame x frame period); nil: every swing lands at the same moment.
    public var meleeHitTime: ((Unit) -> Double)? = nil
    /// The block chance of a stack (creature +0xa28): 30 with the Block ability (0x5eb92b).
    func blockChance(_ u: Unit) -> Int { u.stats.has("block") ? 30 : 0 }
    /// The block roll of the stack about to be struck (0x5f3f20): never while stunned or frozen.
    func rollBlock(_ u: Unit) {
        u.blocking = false
        let c = blockChance(u)
        guard c > 0, u.stunned == 0, u.frozen == 0 else { return }
        if rng.next() % 100 < c { u.blocking = true }
    }
    /// Both sides strike at once (0x56ef40 / 0x5695b0 -> 0x568ee0): each blow is rolled from the stacks as
    /// they were before either lands, the deaths and the aftermath of both come after. In melee a stack
    /// wiped out before its own swing reaches its hit frame lands nothing now: its die (0x5f53c0) resets
    /// its pose at once (0x7dcc40 -> 0x564480) and the cut swing ends without its hit (0x7dd1b5), but its
    /// blow, rolled and recorded as it started, stays on its target (pendingDamage) and lands with the next
    /// blow on that stack. On equal times the attacker's swing, started first, lands first. A shot always leaves: the reaction to a
    /// missile waits for the struck shooter's own animation (t_delayed_missile_impact).
    func together(_ u: Unit, _ t: Unit, ranged: Bool, _ blowU: () -> Void, _ blowT: () -> Void) {
        let hu = ranged ? 0 : meleeHitTime?(u) ?? 0, ht = ranged ? 0 : meleeHitTime?(t) ?? 0
        let tFirst = ht < hu
        let (s1, v1) = tFirst ? (t, u) : (u, t), s2 = v1
        heldAftermath = []
        var made: [Int: [Event]] = [:]
        let pre = v1.stats
        var mark = events.count
        if tFirst { blowT() } else { blowU() }
        made[s1.id] = Array(events[mark...]); events.removeLast(events.count - mark)
        if !ranged, !v1.alive {
            // the cut swing's blow was rolled as it started, from the stack before the other blow (0x56e680
            // -> 0x575fe0), and recorded on its target (0x5f2c50, +0x9c0); its hit never comes (0x7dd1b5), so
            // it stays recorded and lands with the next blow on that stack (0x5ef290). Nothing shows now.
            let after = v1.stats
            v1.stats.count = pre.count; v1.stats.wounds = pre.wounds
            mark = events.count
            let (d, _) = rollBlow(s2, s1, ranged: false, secondary: false)
            events.removeLast(events.count - mark)
            v1.stats.count = after.count; v1.stats.wounds = after.wounds
            if !s1.blocking { s1.pendingDamage = min(s1.pendingDamage + d, s1.stats.totalHealth) }
            made[s2.id] = [.melee(unit: s2.id, target: s1.id, damage: 0, killed: 0, left: s1.stats.count)]
        } else {
            let after = v1.stats
            v1.stats.count = pre.count; v1.stats.wounds = pre.wounds
            mark = events.count
            if tFirst { blowU() } else { blowT() }
            made[s2.id] = Array(events[mark...]); events.removeLast(events.count - mark)
            v1.stats.count = after.count; v1.stats.wounds = after.wounds
        }
        let isDeath: (Event) -> Bool = { if case .die = $0 { return true }; return false }
        let all = made[u.id]! + made[t.id]!
        events += made[u.id]!.filter { !isDeath($0) } + [.together] + made[t.id]!.filter { !isDeath($0) } + all.filter(isDeath)
        let held = heldAftermath ?? []
        heldAftermath = nil
        for f in held { f() }
    }
    /// What the damage function did besides the blow (Martyr, Guardian Angel, Pain Mirror): shown right after it.
    var deferred: [Event] = []
    func flushDeferred() { if !deferred.isEmpty { events += deferred; deferred = [] } }

    func effect(_ u: Unit, _ name: String, damage: Int = 0) {
        var killed = 0
        if damage > 0 { killed = wound(u, damage, by: nil) }
        events.append(.effect(unit: u.id, name: name, damage: damage, killed: killed, left: u.stats.count))
        if damage > 0, !u.alive { events.append(.die(unit: u.id)) }
        flushDeferred()
    }

    /// An ability's spell put on a struck stack (0x7659e0 -> 0x575f70): only if the spell can affect
    /// it (0x5b63d0), resisted at its resistance when the spell is Resisted (0x575dc0), then add_spell.
    @discardableResult
    func onHit(_ spell: Int, on b: Unit, by a: Unit, name: String) -> Bool {
        guard canTarget(spell, by: a, b, anySide: true) else { return false }
        let s = RuleTables.spells[spell]
        if s.has("Resisted") || s.has("ResIfEnemy") && side(of: a) != side(of: b) {
            let r = resistance(b, to: spell)
            if r >= 100 || rng.next() % 100 < r { events.append(.resisted(unit: b.id, spell: spell)); return false }
        }
        apply(spell, to: b, power: 0)
        effect(b, name)
        return true
    }

    /// The abilities that act after a blow lands (0x553440), in the exe's order.
    func aftermath(_ a: Unit, _ b: Unit, ranged: Bool, damage: Int, healthBefore: Int) {
        // Retribution on the target: its power on the melee attacker; Fire Aura on the attacker: its
        // power as fire damage on the target, after resistance (0x552600)
        if !ranged, b.stats.under(59), a.alive, canTarget(59, by: b, a, anySide: true) {
            effect(a, "holy retribution", damage: min(a.stats.totalHealth, spellDamage(a, b.powers[59] ?? 0, 59)))
        }
        if !ranged, a.stats.under(44), b.alive, canTarget(38, by: a, b, anySide: true) {
            effect(b, "firebreathing", damage: min(b.stats.totalHealth, spellDamage(b, a.powers[44] ?? 0, 38)))
        }
        // Poison (0x57623c: a quarter of the damage dealt, halved by Death Ward) and Poison Attack
        // (0x553481: its power, halved by Death Ward), where Poison can land; the larger dose stays
        var dose = 0
        if a.stats.has("poison") { dose += (b.stats.has("death_protection") ? damage / 2 : damage) >> 2 }
        if a.stats.under(112) { let p = a.powers[112] ?? 0; dose += b.stats.has("death_protection") ? p / 2 : p }
        if dose > 0, b.alive, canTarget(111, by: a, b, anySide: true) {
            b.poison = max(b.poison, dose); b.stats.effects.insert(111)
            effect(b, "poison")   // the Poison window (id 111), not "poison attack" (0x5ef95d)
        }
        // Fire Shield: a quarter of a melee blow burns the attacker unless fire cannot touch it, half
        // again when the shield's owner has Chaos Ward (0x553507, as the exe has it)
        if !ranged, b.stats.has("fire_shield"), a.alive, canTarget(42, by: b, a, anySide: true) {
            var burn = (damage + 3) >> 2
            if b.stats.has("chaos_protection") { burn = (burn + 1) >> 1 }
            if burn > 0 { effect(a, "fire shield", damage: min(burn, a.stats.totalHealth)) }
        }
        if b.alive {
            // Weakness (melee and ranged) on living targets
            if a.stats.has("weakness"), Battle.living(b), !b.stats.under(185) { onHit(185, on: b, by: a, name: "Weakness") }
            // a hero's "spell with attack" items (0x5d0c40 right after Weakness): every blow of the
            // matching kind, no roll (e.g. the Bard set's Song of Peace on melee targets)
            for s in a.stats.spellsOnHit where (ranged ? s.ranged : s.melee) && b.alive && s.spell < RuleTables.spells.count {
                onHit(s.spell, on: b, by: a, name: RuleTables.spells[s.spell].name)
            }
            // Stun / ranged stun: damage as a percentage of the health it had, less 5; no resistance (0x553960)
            if a.stats.has(ranged ? "ranged_stun" : "stunning"), Battle.living(b) {
                let chance = damage * 100 / max(1, healthBefore) - 5
                if rng.next() % 100 < chance { apply(154, to: b, power: 0); effect(b, "stun") }
            }
        }
        if !ranged, b.alive {
            // the rest works in melee only
            if a.stats.has("aging"), !b.stats.aged { onHit(1, on: b, by: a, name: "aging") }
            if a.stats.has("blinding"), !b.stats.has("blind"), rng.next() % 100 < 30 { onHit(11, on: b, by: a, name: "blind") }
            if a.stats.has("curse"), !b.stats.cursed { onHit(23, on: b, by: a, name: "Curse") }
            // Devouring: each attacker has a 1 in 10 chance to swallow a creature, at most a tenth of the attackers
            if a.stats.has("devouring") {
                var eaten = 0
                for _ in 0..<min(a.stats.count, 100) where rng.next() % 10 == 0 { eaten += 1 }
                if a.stats.count > 100 { eaten = eaten * a.stats.count / 100 }
                eaten = min(eaten, (a.stats.count + 9) / 10, b.stats.count)
                if eaten > 0 { effect(b, "devour", damage: eaten * b.stats.hitPoints - (b.stats.count == eaten ? b.stats.wounds : 0)) }
            }
        }
        if !ranged, b.alive {
            // Hypnotize: 30%, Charm for a turn; on a stack already hypnotized it frees it (0x553e37)
            if a.stats.has("hypnotize"), rng.next() % 10 < 3, canTarget(138, by: a, b, anySide: true) {
                if b.stats.under(62) || b.stats.under(138) { remove(62, from: b); remove(138, from: b) }
                else { apply(138, to: b, power: 0); effect(b, "short hypnotism") }
            }
            if a.stats.has("binding"), !b.stats.has("insubstantial"), b.boundBy == nil { b.boundBy = a.id; b.stats.bound = true; effect(b, "binding") }
            // Lightning: 30 damage per attacking creature, as the spell (0x554114)
            if a.stats.has("lightning"), canTarget(69, by: a, b, anySide: true) { effect(b, "lightning", damage: min(b.stats.totalHealth, spellDamage(b, 30 * a.stats.count, 69))) }
            // Freeze: where Frozen can land, 30%, then the resistance roll (0x554470)
            if b.alive, a.stats.has("freeze"), canTarget(186, by: a, b, anySide: true), rng.next() % 100 < 30 { onHit(186, on: b, by: a, name: "frozen") }
        }
        // Life Draining and Vampiric Touch (0x5549d0): half the damage (rounded up), halved again by
        // Death Ward, from a living target, bringing back the attacker's dead up to its starting count
        if !ranged, a.alive, a.stats.has("vampire") || a.stats.under(182), Battle.living(b),
           a.stats.wounds > 0 || a.stats.count < a.initialCount {
            var drain = (damage + 1) >> 1
            if b.stats.has("death_protection") { drain = (drain + 1) >> 1 }
            if restore(a, drain) > 0 { events.append(.effect(unit: a.id, name: "vampirism", damage: 0, killed: 0, left: a.stats.count)) }
        }
    }

    /// The other creatures a blow also strikes. Ranged: Area Attack everything around the target.
    /// Melee (0x56e680): Breath the creatures on the line from the attacker through the target
    /// (`breathLine`); Arc Breath, Hydra Strike and 3-Headed the stacks in a sector around the
    /// attacker (`sectorVictims`, 0x56d100).
    /// `from`: the attacker's corner if it stood elsewhere (the hover marks for an aimed place);
    /// `preview` leaves out what the marks leave out.
    public func extraTargets(_ a: Unit, _ t: Unit, ranged: Bool, from: (Int, Int)? = nil, preview: Bool = false) -> [Unit] {
        if ranged {
            guard a.stats.has("area_effect") || a.stats.has("large_area_effect") else { return [] }
            return units.filter { $0.alive && $0.id != a.id && $0.id != t.id && Battle.adjacent($0, t) }
        }
        // 0x56e869: arc breath (84) first, then hydra (29) and 3-headed (0); breath (9) is separate (0x56e99a)
        let range = Battle.meleeRange(a)
        let at = from ?? (a.x, a.y)
        if a.stats.has("arc_breath_attack") { return sectorVictims(a, t, at: at, range: range + 9, degrees: 135, allies: true, fireResistant: false) }
        if a.stats.has("hydra_strike") { return sectorVictims(a, t, at: at, range: range + 2, degrees: 360, allies: false, fireResistant: true) }
        if a.stats.has("3_headed_attack") { return sectorVictims(a, t, at: at, range: range + 2, degrees: 135, allies: false, fireResistant: true) }
        if a.stats.has("breath_attack") { return breathLine(a, t, at: at, preview: preview) }
        return []
    }

    /// Breath (0x56d620): from the attacker's centre a line through the target's centre, stepped a
    /// cell (16 units) at a time along its major axis with exact remainders; it ends off the field or
    /// once it is more than 8 x size + 16 x range + 144 units from the attacker's centre. Every stack
    /// one of its points falls on (friend or foe, not the attacker or the target, not in Sanctuary)
    /// is struck once. With `preview` (the hover marks, 0x56e006) Fire Resistance ones are left out;
    /// the blow itself (0x56dbf0) keeps them and they resist.
    func breathLine(_ a: Unit, _ t: Unit, at: (Int, Int), preview: Bool = false) -> [Unit] {
        let ax = at.0 * 16 + a.size * 8, ay = at.1 * 16 + a.size * 8
        let dx = t.x * 16 + t.size * 8 - ax, dy = t.y * 16 + t.size * 8 - ay
        let major = max(abs(dx), abs(dy))
        guard major > 0 else { return [] }
        let limit = 8 * a.size + 16 * Battle.meleeRange(a) + 144
        let sx = dx.signum(), sy = dy.signum()
        var px = ax, py = ay, accX = 0, accY = 0
        var seen: Set<Int> = [a.id, t.id], out: [Unit] = []
        while true {
            accX += abs(dx) * 16; accY += abs(dy) * 16
            py += sy * (accY / major); accY %= major
            px += sx * (accX / major); accX %= major
            let ddx = Double(px - ax), ddy = Double(py - ay)
            guard Int((ddx * ddx + ddy * ddy).squareRoot()) <= limit else { break }
            let cx = px >> 4, cy = py >> 4
            guard cx >= 0, cy >= 0, cx < Battlefield.size, cy < Battlefield.size else { break }
            guard let v = units.first(where: { $0.alive && cx >= $0.x && cx < $0.x + $0.size && cy >= $0.y && cy < $0.y + $0.size }),
                  !seen.contains(v.id) else { continue }
            seen.insert(v.id)
            if preview, v.stats.has("fire_resistance") { continue }
            if v.stats.under(137) { continue }
            out.append(v)
        }
        return out
    }

    /// The sector of 0x56cda0 / 0x88aeb0: the cells (i, j) of the (size + 2 range)-square box from the
    /// attacker's corner - range with (2i + 1 - n)^2 + (2j + 1 - n)^2 <= n^2 (a disc round its centre),
    /// within degrees / 2 of the 8-way direction to the target (all of the disc at 360); every stack
    /// on one (not the attacker; not an ally unless `allies`; not Fire Resistant unless
    /// `fireResistant`; not in Sanctuary), in the box's row order.
    func sectorVictims(_ a: Unit, _ t: Unit, at: (Int, Int), range: Int, degrees: Int, allies: Bool, fireResistant: Bool) -> [Unit] {
        let n = a.size + 2 * range
        let toTarget = Battle.worldAngle(dx: t.x * 16 + t.size * 8 - at.0 * 16 - a.size * 8, dy: t.y * 16 + t.size * 8 - at.1 * 16 - a.size * 8)
        let centre = (((2 * toTarget + 45) / 90) & 7) * 45
        var out: [Unit] = []
        for i in 0..<n { for j in 0..<n {
            let u = 2 * i + 1 - n, v = 2 * j + 1 - n
            guard u * u + v * v <= n * n else { continue }
            if degrees < 360, 2 * Battle.angleDifference(Battle.worldAngle(dx: u, dy: v), centre) > degrees { continue }
            let x = at.0 - range + i, y = at.1 - range + j
            guard let s = units.first(where: { $0.alive && x >= $0.x && x < $0.x + $0.size && y >= $0.y && y < $0.y + $0.size }),
                  s.id != a.id, s.id != t.id, !out.contains(where: { $0.id == s.id }) else { continue }
            if !allies, !hostile(a, s) { continue }
            if !fireResistant, s.stats.has("fire_resistance") { continue }
            if s.stats.under(137) { continue }
            out.append(s)
        } }
        return out
    }

    /// The side a unit fights for now (a hypnotized one fights for the other).
    public func side(of u: Unit) -> Int { u.hypnotized ? 1 - u.side : u.side }
    /// The side whose player gives the stack its orders (0x5737e0 / 0x5740cc), or nil when it acts
    /// on its own whoever owns it: the Berserk ability (3) or the Berserk spell (6). A hypnotized or
    /// charmed stack takes the orders of the side it fights for now (0x5f3fc0), so the player
    /// commands an enemy stack they hypnotized and the computer one of theirs it hypnotized.
    public func commander(of u: Unit) -> Int? {
        u.stats.has("berserk") || u.stats.under(6) ? nil : side(of: u)
    }

    /// The start of a stack's turn (0x567ef0): Regeneration heals the top creature (the spell's
    /// power; the ability 50, a hero 20 + 2 x level), then Poison and Plague deal their stored damage.
    func startOfTurn(_ u: Unit) {
        guard u.alive else { return }
        var heal = u.regeneration
        // the Regeneration ability goes before the spell's power (0x5679f0)
        if u.stats.has("regeneration") { heal = u.stats.isHero ? 20 + 2 * u.stats.level : 50 }
        if heal > 0, u.stats.wounds > 0 {
            let h = min(heal, u.stats.wounds)
            u.stats.wounds -= h
            events.append(.spellHit(unit: u.id, spell: 131, damage: -h, killed: 0, left: u.stats.count))
        }
        for (dmg, name) in [(u.poison, "poison"), (u.plague, "plague")] where dmg > 0 && u.alive {
            let d = min(dmg, u.stats.totalHealth)
            let killed = wound(u, d, by: nil)
            events.append(.effect(unit: u.id, name: name, damage: d, killed: killed, left: u.stats.count))
            if !u.alive { events.append(.die(unit: u.id)) }
            flushDeferred()
        }
    }
    /// The end of each of the stack's own turns (0x5f2730): every duration down by one, gone at 0.
    func countDown(_ u: Unit) {
        for (k, v) in u.durations {
            if v <= 1 {
                u.durations[k] = nil; u.stats.effects.remove(k)
                if k == 62 || k == 138 { u.hypnotized = false }
            } else { u.durations[k] = v - 1 }
        }
    }

    /// An attack, a shot or a cast begins (0x5691e0 with its flag 1): Sanctuary ends.
    func beginAction(_ u: Unit) {
        if u.stats.under(137) { remove(137, from: u) }
    }

    func endAction(_ u: Unit) {
        u.acted = true
        if u.durations[62] == nil && u.durations[138] == nil { u.hypnotized = false }   // (Hypnotize holds for its three turns, Charm one)
        countDown(u)
        order.removeAll { $0 == u.id }
        checkEnd()
        if finished == nil, order.isEmpty { startRound() } else { checkMorale() }
    }

    /// A stack wiped out (0x5f53c0): its spells go but the summon ones, Guardian Angel and
    /// Necromancy Ward; then a Phoenix's Rebirth (gate 0x5ebed0: not a phantom, losses, the
    /// spell points for it) brings back power = 55 x its starting count hit points of it.
    func handleDeaths() {
        for u in units where !u.alive && !u.deathHandled {
            u.deathHandled = true
            for e in u.stats.effects where !(e < RuleTables.spells.count && RuleTables.spells[e].has("Summ") || e == 53 || e == 135) { remove(e, from: u) }
            u.durations = [:]; u.poison = 0; u.plague = 0; u.regeneration = 0; u.hypnotized = false; u.boundBy = nil
            guard !u.stats.under(18), !u.stats.under(64), deadCount(u) > 0 else { continue }
            if u.stats.has("rebirth"), var c = u.caster, c.spells.contains(129), c.spellPoints >= c.cost(129) {
                c.spellPoints -= c.cost(129); u.caster = c
                resurrect(u, power: power(129, by: u), spell: 129)
            }
        }
    }

    func checkEnd() {
        handleDeaths()
        let a = units.contains { $0.side == 0 && $0.alive }, d = units.contains { $0.side == 1 && $0.alive }
        if !(a && d) || round > 60 { finished = a; events.append(.finished(attackerWon: a)) }
    }

    /// Moving frees what the unit held Bound.
    func release(by u: Unit) {
        for v in units where v.boundBy == u.id { v.boundBy = nil; v.stats.bound = false }
    }

    // MARK: actions of the current unit

    /// Towards a place further than this turn's move: the route there (searched as far as 12
    /// turns), cut where this turn's movement ends.
    public func stepToward(_ u: Unit, _ gx: Int, _ gy: Int) -> (Int, Int)? {
        guard let r = route(u, to: gx, gy) else { return nil }
        let today = reachable(u)
        return r.last { today[Battle.key($0.0, $0.1)] != nil }
    }
    /// The searched route (as far as 12 turns) to a footprint position, the start excluded, in
    /// walking order; nil when the search does not reach it.
    public func route(_ u: Unit, to gx: Int, _ gy: Int) -> [(Int, Int)]? {
        let far = moveBudget(u) * 12, n = Battlefield.size
        guard explore(u, budget: far)[Battle.key(gx, gy)] != nil,
              let parent = parentCache["\(u.id)|\(u.x)|\(u.y)|\(far)|\(version)"] else { return nil }
        var route: [Int] = []
        var k = Battle.key(gx, gy)
        let start = Battle.key(u.x, u.y)
        while k != start, k >= 0, route.count < n * n { route.append(k); k = parent[k] }
        return route.reversed().map { ($0 / n, $0 % n) }
    }

    public func move(to x: Int, _ y: Int) -> Bool {
        guard finished == nil, let u = current else { return false }
        // a place beyond this turn's move: go as far towards it as this turn allows
        if reachable(u)[Battle.key(x, y)] == nil, let near = stepToward(u, x, y), near != (u.x, u.y) { return move(to: near.0, near.1) }
        guard let p = path(u, to: x, y), !p.isEmpty else { return false }
        u.moved += reachable(u)[Battle.key(x, y)] ?? 0
        events.append(.move(unit: u.id, path: p, from: (u.x, u.y), flying: u.stats.has("flying")))
        let prev = p.count > 1 ? p[p.count - 2] : (u.x, u.y)
        u.facing = Battle.facing(dx: Float(x - prev.0), dy: Float(y - prev.1))
        u.x = x; u.y = y
        release(by: u)
        endAction(u)
        return true
    }

    /// How far a unit strikes in melee (0x5efa30): 2, Long Weapon 6 -- cells of gap between the footprints.
    static func meleeRange(_ u: Unit) -> Int { u.stats.has("long_weapon") ? 6 : 2 }
    static func inReach(_ x: Int, _ y: Int, _ s: Int, _ b: Unit, reach: Int) -> Bool {
        x <= b.x + b.size + reach && b.x <= x + s + reach && y <= b.y + b.size + reach && b.y <= y + s + reach
    }
    /// The distance of two footprints' centres in world units (16 a cell), rounded (0x50c7e9).
    static func centreDistance(_ x: Int, _ y: Int, _ s: Int, _ b: Unit) -> Int {
        let dx = Double(b.x * 16 + b.size * 8 - x * 16 - s * 8), dy = Double(b.y * 16 + b.size * 8 - y * 16 - s * 8)
        return Int((dx * dx + dy * dy).squareRoot() + 0.5)
    }
    /// Can a footprint at (x, y) strike `b` in melee (the attack positions, 0x50c4e0): the centres no
    /// further apart than 16 x range + 8 x (both sizes) + 8.
    static func inMeleeRange(_ x: Int, _ y: Int, _ s: Int, _ b: Unit, range: Int) -> Bool {
        centreDistance(x, y, s, b) <= 16 * range + 8 * (s + b.size) + 8
    }
    /// The world angle of a direction (0x51ed60): atan2(dy, -dx) in whole degrees (truncated), 0...359.
    public static func worldAngle(dx: Int, dy: Int) -> Int {
        (360 + Int(atan2(Double(dy), Double(-dx)) * 180 / .pi)) % 360
    }
    /// The difference of two angles in degrees, 0...180 (0x51eda0).
    public static func angleDifference(_ a: Int, _ b: Int) -> Int {
        let d = abs(a - b) % 360
        return d > 180 ? 360 - d : d
    }

    /// A place a unit can strike a target from (an entry of 0x50c4e0's list): its footprint corner,
    /// the world angle from it to the target, and the move it costs.
    public struct AttackPlace { public let x: Int, y: Int; public let angle: Int; public let cost: Float }
    /// Every place the unit can strike the target from, in the exe's order (0x50c4e0): where it stands
    /// if it is in range, then the box round the target (corner x from target.x - range - size to
    /// target.x + target.size + range, y likewise; x outer, y inner) where its path map reaches (any
    /// number of turns) and it can stop, in range.
    public func attackPlaces(_ u: Unit, _ t: Unit) -> [AttackPlace] {
        let r = Battle.meleeRange(u), s = u.size
        let tcx = t.x * 16 + t.size * 8, tcy = t.y * 16 + t.size * 8
        func place(_ x: Int, _ y: Int, _ c: Float) -> AttackPlace {
            AttackPlace(x: x, y: y, angle: Battle.worldAngle(dx: tcx - x * 16 - s * 8, dy: tcy - y * 16 - s * 8), cost: c)
        }
        var out: [AttackPlace] = []
        if Battle.inMeleeRange(u.x, u.y, s, t, range: r) { out.append(place(u.x, u.y, 0)) }
        let far = reachable(u, budget: moveBudget(u) * 12)
        for x in (t.x - r - s)...(t.x + t.size + r) { for y in (t.y - r - s)...(t.y + t.size + r) {
            guard x >= 0, y >= 0, x < Battlefield.size, y < Battlefield.size, (x, y) != (u.x, u.y),
                  let c = far[Battle.key(x, y)], Battle.inMeleeRange(x, y, s, t, range: r) else { continue }
            out.append(place(x, y, c))
        } }
        return out
    }
    /// The place an attack aimed at `aim` degrees goes from (0x56f600): the first of `attackPlaces`
    /// whose angle is nearest it; without an aim the cheapest (ties: the first).
    public func attackPlace(_ u: Unit, _ t: Unit, aim: Int? = nil) -> AttackPlace? {
        let places = attackPlaces(u, t)
        guard let aim = aim else { return places.min { $0.cost < $1.cost } }
        var best: AttackPlace? = nil, bestDiff = 500
        for p in places { let d = Battle.angleDifference(aim, p.angle); if d < bestDiff { bestDiff = d; best = p } }
        return best
    }
    /// Turns the unit needs to strike the target from that place (1 = now, 0x5714a0), for the melee
    /// pointer's frame; nil: there is no place it can strike it from.
    public func turnsToAttack(_ u: Unit, _ t: Unit, aim: Int? = nil) -> Int? {
        guard let p = attackPlace(u, t, aim: aim) else { return nil }
        return max(1, Int((p.cost / max(1, moveBudget(u))).rounded(.up)))
    }
    /// The reachable footprint position from which the unit can strike the target this turn, or nil.
    public func attackPosition(_ u: Unit, _ t: Unit, aim: Int? = nil) -> (Int, Int)? {
        guard let p = attackPlace(u, t, aim: aim), p.cost <= moveBudget(u) else { return nil }
        return (p.x, p.y)
    }

    /// Melee on a stack, from the place the pointer's aim picks (`attackPlace`); a place beyond this
    /// turn's move: the unit walks towards it as far as it can (0x56b9b0 -> 0x56c6f0).
    public func attack(_ targetId: Int, aim: Int? = nil) -> Bool {
        guard finished == nil, let u = current, let t = units.first(where: { $0.id == targetId }), mayStrike(u, t),
              let place = attackPlace(u, t, aim: aim) else { return false }
        if place.cost > moveBudget(u) { return move(to: place.x, place.y) }
        let pos = (place.x, place.y)
        let start = (u.x, u.y)
        beginAction(u)
        var movedPoints: Float = 0
        if pos != (u.x, u.y), let p = path(u, to: pos.0, pos.1) {
            movedPoints = reachable(u)[Battle.key(pos.0, pos.1)] ?? 0
            u.moved += reachable(u)[Battle.key(pos.0, pos.1)] ?? 0
            events.append(.move(unit: u.id, path: p, from: (u.x, u.y), flying: u.stats.has("flying"))); u.x = pos.0; u.y = pos.1
            release(by: u)
        }
        // only the striker turns now; the target turns when it swings back, blocks or dies (0x56e680 /
        // 0x5f62e0) -- the playback turns it then
        Battle.face(u, towards: t)
        meleeExchange(u, t, moved: movedPoints * 100 >= 4)
        if u.stats.under(6) { remove(6, from: u) }   // Berserk lasts until it has attacked (0x56ec57)
        // Strike and Return: back to where it started
        if u.alive, u.stats.has("strike_and_return"), (u.x, u.y) != start, !overlaps(start.0, start.1, u.size, except: u.id) {
            let back = u.stats.has("flying") ? (path(u, to: start.0, start.1) ?? [start]) : [start]
            events.append(.move(unit: u.id, path: back, from: (u.x, u.y), flying: u.stats.has("flying"))); u.x = start.0; u.y = start.1
        }
        endAction(u)
        return true
    }

    /// Does the target strike back? Not against No Retaliation or Fear, not when stunned, frozen
    /// or blind, once a round unless Unlimited Retaliation, and only if the attacker is within its reach.
    /// `from`: the attacker's footprint corner if it strikes from elsewhere than where it stands.
    public func canRetaliate(_ t: Unit, against a: Unit, from: (Int, Int)? = nil) -> Bool {
        t.alive && !t.disabled && !a.stats.has("no_retaliation") && !fears(t, a)
            && (!t.retaliated || t.stats.has("unlimited_retaliation"))
            && Battle.reachesBack(t, a, from: from)
    }
    /// Whether a stack reaches its attacker to strike back (0x5f2810): always unless the attacker's
    /// range is longer (Long Weapon); then the gap (round(distance) - 8 x both sizes + 8) >> 4 must be
    /// within its own range.
    static func reachesBack(_ t: Unit, _ a: Unit, from: (Int, Int)? = nil) -> Bool {
        let r = meleeRange(t)
        guard meleeRange(a) > r else { return true }
        // (the attacker at `from`: the same distance measured from that place)
        let d = from.map { centreDistance($0.0, $0.1, a.size, t) } ?? centreDistance(t.x, t.y, t.size, a)
        return (d - 8 * (t.size + a.size) + 8) >> 4 <= r
    }
    /// Aura of Fear on the attacker (the panic ability likewise with Panic): no strike back unless
    /// the fear cannot touch the target or it has Death Ward (0x5f2810 / 0x5f2a47).
    func fears(_ t: Unit, _ a: Unit) -> Bool {
        for (granted, spell) in [(a.stats.under(36), 37), (a.stats.has("panic"), 107)] where granted {
            if canTarget(spell, by: a, t, anySide: true) && !t.stats.has("death_protection") { return true }
        }
        return false
    }
    /// Blows per attack (0x5f2160): 1, Quickness makes it 2, Cat Reflexes one more; Strikes Twice
    /// (melee) or Shoots Twice (ranged) another; shots cap the volleys.
    func strikes(_ u: Unit, ranged: Bool) -> Int {
        var n = u.stats.under(122) ? 2 : 1
        if u.stats.under(130) { n += 1 }
        if u.stats.has(ranged ? "shoots_twice" : "strikes_twice") { n += 1 }
        if ranged, !u.stats.has("unlimited_shots") { n = max(1, min(n, u.shots)) }
        return n
    }
    /// Cowardice (0x5f5740): the stack does not attack, shoot or curse a stack with at least its total hit points.
    func afraid(_ u: Unit, of t: Unit) -> Bool { u.stats.under(22) && totalHealth(t) >= totalHealth(u) }
    /// The total the exe compares (0x5f57a0): the creatures' live hit points less wounds, Heavenly Shield's pool on top.
    func totalHealth(_ u: Unit) -> Int { u.stats.totalHealth + (u.stats.under(16) ? u.powers[16] ?? 0 : 0) }
    /// Whether `u` may attack or shoot `t` now: an enemy (anyone when Berserk is on either, 0x40cef0),
    /// not in Sanctuary, not feared (Cowardice), and not under Song of Peace itself.
    public func mayStrike(_ u: Unit, _ t: Unit) -> Bool {
        t.alive && t.id != u.id && hostile(u, t) && !t.stats.under(137) && !afraid(u, of: t) && !u.stats.under(144)
    }
    /// Enemies of each other: other sides, or Berserk on either.
    public func hostile(_ a: Unit, _ b: Unit) -> Bool { side(of: a) != side(of: b) || a.stats.under(6) || b.stats.under(6) }
    func strikesFirst(_ x: Unit, over y: Unit) -> Bool {
        x.stats.has("first_strike") && !y.stats.has("first_strike_immunity") && !y.stats.has("first_strike")
    }
    /// The attacker's blow (and what it also strikes), the target's strike back, and Two
    /// Attacks' second blow after it; First Strike turns the first two around.
    func blow(_ u: Unit, _ t: Unit) {
        let extra = extraTargets(u, t, ranged: false)
        hit(u, t, ranged: false)
        // each other stack rolls its block and its own damage (0x56dd92 / 0x56d48c -> 0x575fe0); a
        // breath on a Fire Resistant one shows Fire Resistance and does nothing (0x56dd0f -> 0x575960, 40)
        for e in extra where e.alive {
            if u.stats.has("breath_attack"), !u.stats.has("arc_breath_attack"), e.stats.has("fire_resistance") {
                events.append(.effect(unit: e.id, name: "fire resistance", damage: 0, killed: 0, left: e.stats.count))
                continue
            }
            rollBlock(e)
            hit(u, e, ranged: false, secondary: true)
        }
    }
    /// The melee exchange (heroes4.exe 0x56ef40): without First Strike on either side both strike
    /// at once (0x56e680 with the simultaneous flag) -- the target strikes back with the stack it had
    /// before the blow, even when the blow kills it; with First Strike one side strikes first and the
    /// other answers with what is left.
    /// A First Strike defender strikes first only when the attacker moved to attack (0x56f0b5: the move
    /// points of the move-and-attack, bf+0x314, at least 4); otherwise the two strike together.
    /// The target rolls its block first (0x56efb3); a block on either side (the attacker's from the last
    /// roll made on it) puts the attacker first, answered after (0x56f08d).
    func meleeExchange(_ u: Unit, _ t: Unit, moved: Bool = true) {
        let retaliates = canRetaliate(t, against: u)
        rollBlock(t)
        let aFirst = strikesFirst(u, over: t) || u.blocking || t.blocking
        if retaliates, !aFirst, strikesFirst(t, over: u), moved {
            t.retaliated = true
            blow(t, u)
            if u.alive { rollBlock(t); blow(u, t) }
        } else if retaliates, !aFirst {
            t.retaliated = true
            together(u, t, ranged: false, { blow(u, t) }, { blow(t, u) })
        } else {
            blow(u, t)
            if retaliates, canRetaliate(t, against: u) { t.retaliated = true; blow(t, u) }
        }
        for _ in 1..<strikes(u, ranged: false) where u.alive && t.alive { rollBlock(t); blow(u, t) }
        checkEnd()
    }

    /// Can the unit shoot now (it has shots and no enemy touches it)?
    public func canShoot(_ u: Unit) -> Bool {
        (u.shots > 0 || u.stats.has("unlimited_shots")) && u.stats.shooter && !u.stats.under(47) && !units.contains { $0.alive && side(of: $0) != side(of: u) && Battle.adjacent(u, $0) }
    }
    func spendShot(_ u: Unit) { if !u.stats.has("unlimited_shots") { u.shots -= 1 } }
    func volley(_ u: Unit, _ t: Unit) {
        let extra = extraTargets(u, t, ranged: true)
        // the shot's target rolls its block as the shot starts (0x56979e, 0x568d7a)
        rollBlock(t)
        spendShot(u); hit(u, t, ranged: true)
        for e in extra where e.alive { hit(u, e, ranged: true, secondary: true) }
    }

    public func shoot(_ targetId: Int) -> Bool {
        guard finished == nil, let u = current, let t = units.first(where: { $0.id == targetId }), mayStrike(u, t) else { return false }
        guard canShoot(u), shotOverWallOK(u, t) else { return attack(targetId) }
        beginAction(u)
        Battle.face(u, towards: t)
        // a shooter that is shot at shoots back (once per round, like melee retaliation), at once with the
        // stack it has before the shot lands (0x5695b0 -> 0x568ee0); only a shooter with Ranged First Strike
        // against one without it shoots first and is answered after (0x5696f2). Shoots Twice fires again
        // after it all. The retaliating shooter turns as its shot starts (the playback turns it).
        let shootsBack = canRetaliate(t, against: u) || (t.alive && !t.disabled && !u.stats.has("no_retaliation") && (!t.retaliated || t.stats.has("unlimited_retaliation")))
        let back = shootsBack && canShoot(t)
        if back, u.stats.has("ranged_first_strike"), !t.stats.has("ranged_first_strike") {
            volley(u, t)
            if t.alive, !t.disabled, canShoot(t) { t.retaliated = true; volley(t, u) }
        } else if back {
            t.retaliated = true
            together(u, t, ranged: true, { volley(u, t) }, { volley(t, u) })
        } else {
            volley(u, t)
        }
        for _ in 1..<strikes(u, ranged: true) where u.alive && t.alive && canShoot(u) { volley(u, t) }
        if u.stats.under(6) { remove(6, from: u) }   // (0x569bf4)
        checkEnd()
        endAction(u)
        return true
    }

    public func defend() {
        guard finished == nil, let u = current else { return }
        u.defended = true
        u.stats.defending = true
        events.append(.defend(unit: u.id))
        endAction(u)
    }

    /// Berserk creatures cannot wait.
    public func canWait(_ u: Unit) -> Bool { !u.waited && !u.stats.has("berserk") }
    public func wait() {
        guard finished == nil, let u = current, canWait(u) else { return }   // once a round: the flag clears only at the next round (0x5ed400)
        u.waited = true
        events.append(.wait(unit: u.id))
        order = turnOrder(order.map { unit($0) })
        checkMorale()
    }

    /// A simple opponent: shooters shoot the most dangerous enemy, others attack what they can
    /// reach or walk towards the nearest enemy (a hypnotized unit turns on its own side).
    public func autoAct() {
        guard finished == nil, let u = current else { return }
        if u.stats.under(6) { berserkAct(u); return }
        let enemies = units.filter { mayStrike(u, $0) }
        guard !enemies.isEmpty else { defend(); return }
        // a caster (hero or spellcasting creature) casts when its best spell is worth more than its blow
        if u.caster != nil, let c = aiSpell(u), c.value > aiBlowValue(u, enemies) {
            if cast(c.spell, on: c.target, at: c.cell) { return }
        }
        if field.castleLevel > 0 {   // a siege
            if canShoot(u), let t = enemies.filter({ shotOverWallOK(u, $0) }).max(by: { QuickCombat.threat($0.stats) < QuickCombat.threat($1.stats) }) { _ = shoot(t.id); return }
            if let t = enemies.filter({ attackPosition(u, $0) != nil }).max(by: { QuickCombat.threat($0.stats) < QuickCombat.threat($1.stats) }) { _ = attack(t.id); return }
            if side(of: u) == 1 { defend(); return }   // the garrison holds the walls
            // the attacker breaks in through the gate: strikes it from where it can this turn, else walks
            // towards it (the computer's siege choices themselves were not traced)
            if mayStrikeGate(u), attackGate() { return }
        }
        if canShoot(u), let t = enemies.filter({ shotOverWallOK(u, $0) }).max(by: { QuickCombat.threat($0.stats) < QuickCombat.threat($1.stats) }) { _ = shoot(t.id); return }
        if let t = enemies.filter({ attackPosition(u, $0) != nil }).max(by: { QuickCombat.threat($0.stats) < QuickCombat.threat($1.stats) }) { _ = attack(t.id); return }
        let nearest = enemies.min { Battle.distance(u, $0) < Battle.distance(u, $1) }!
        var best: (Int, Int)? = nil, bestD = Float.infinity
        for (k, _) in reachable(u) {
            let x = k / Battlefield.size, y = k % Battlefield.size
            let dx = Float(x) + Float(u.size) / 2 - nearest.centre.0, dy = Float(y) + Float(u.size) / 2 - nearest.centre.1
            let d = dx * dx + dy * dy
            if d < bestD { bestD = d; best = (x, y) }
        }
        if let b = best, !(b.0 == u.x && b.1 == u.y) { _ = move(to: b.0, b.1) } else { defend() }
    }

    /// A Berserk stack acts on its own (0x5740cc) and never casts: it shoots the nearest stack of
    /// either side if it can (0x573ca0: distance between centres less both radii, in cells, ties at
    /// random), else attacks the one it reaches cheapest (0x573a80), else waits once, then defends.
    func berserkAct(_ u: Unit) {
        let cands = units.filter { mayStrike(u, $0) }
        if canShoot(u) {
            func d(_ v: Unit) -> Int {
                let dx = Double(v.x * 16 + v.size * 8 - u.x * 16 - u.size * 8), dy = Double(v.y * 16 + v.size * 8 - u.y * 16 - u.size * 8)
                return (Int((dx * dx + dy * dy).squareRoot() + 0.5) - 8 * u.size - 8 * v.size + 8) >> 4
            }
            if let m = cands.map(d).min() {
                let ties = cands.filter { d($0) == m }
                if shoot(ties[rng.next() % ties.count].id) { return }
            }
        }
        var costs: [(Unit, Float)] = []
        for v in cands {
            if Battle.inMeleeRange(u.x, u.y, u.size, v, range: Battle.meleeRange(u)) { costs.append((v, 0)); continue }
            if let p = attackPosition(u, v) { costs.append((v, reachable(u)[Battle.key(p.0, p.1)] ?? 0)) }
        }
        if let m = costs.map({ $0.1 }).min() {
            let ties = costs.filter { $0.1 == m }
            if attack(ties[rng.next() % ties.count].0.id) { return }
        }
        if canWait(u) { wait() } else { defend() }
    }

    /// The local player's army left the field (retreat or surrender, 0x632cf0 / 0x579a30: code 1 / 2
    /// for side 0, 5 / 6 for side 1): the battle is over, won by the other side.
    public private(set) var retreated = false
    public func retreat() {
        guard finished == nil else { return }
        retreated = true
        finished = localSide == 1
        events.append(.finished(attackerWon: localSide == 1))
    }

    public func autoResolve() {
        var guardCount = 0
        while finished == nil, guardCount < 3000 { autoAct(); guardCount += 1 }
    }

    public func takeEvents() -> [Event] { let e = events; events.removeAll(); return e }
    /// Tests and debugging: the gate with `hp` hit points left.
    public func setGate(hp: Int) { while field.gateHP > max(0, hp) { _ = field.damageGate(field.gateHP - max(0, hp)) } }
    /// Tests and debugging: the stack acts next.
    public func putFirst(_ id: Int) { order.removeAll { $0 == id }; order.insert(id, at: 0) }

    // MARK: sieges

    /// Standing on an arrow tower (a castle's three 7x7 platforms, 0x577960).
    public func onTower(_ u: Unit) -> Bool {
        guard !field.towers.isEmpty else { return false }
        for i in 0..<u.size { for j in 0..<u.size where field.towers.contains(Battlefield.key(u.x + i, u.y + j)) { return true } }
        return false
    }
    /// Can the shot go over the walls (0x56ff60)? From outside only at a stack at most 4 cells
    /// behind the wall; from inside only by a shooter at most 4 cells behind it; a tower sees all.
    public func shotOverWallOK(_ a: Unit, _ b: Unit) -> Bool {
        guard field.castleLevel > 0, !onTower(a), let w = field.wallSteps(a.centre, b.centre) else { return true }
        return a.x > b.x ? w.total - w.last <= 4 + b.size / 2 : w.first <= 4 + a.size / 2
    }
    /// The unbroken gate's footprint (t_castle_gate, combat_object castle.<alignment>.<level>.gate.*,
    /// 2 x 10 cells in every layout): top corner and far corner, or nil without a gate to strike.
    public var gateRect: (x0: Int, y0: Int, x1: Int, y1: Int)? {
        guard field.castleLevel > 0, !field.gateDestroyed, !field.gateCells.isEmpty else { return nil }
        let xs = field.gateCells.map { $0 / Battlefield.size }, ys = field.gateCells.map { $0 % Battlefield.size }
        return (xs.min()!, ys.min()!, xs.max()!, ys.max()!)
    }
    /// The gate's centre in cells (the point blows and the wall test aim at).
    public var gateCentre: (Float, Float)? {
        gateRect.map { (Float($0.x0 + $0.x1 + 1) / 2, Float($0.y0 + $0.y1 + 1) / 2) }
    }
    /// May a size x size footprint at (x, y) strike the gate? It must touch the footprint (an
    /// adjacent cell, corners included). Long Weapon does not reach further: the gate's +0x3c slot
    /// (0x40f390, true where t_attackable_obstacle has false) zeroes the reach in 0x50c4e0. [I]
    public func touchesGate(_ x: Int, _ y: Int, size: Int) -> Bool {
        guard let g = gateRect else { return false }
        return x <= g.x1 + 1 && g.x0 <= x + size && y <= g.y1 + 1 && g.y0 <= y + size
    }
    /// Is the unit next to the unbroken gate?
    public func nextToGate(_ u: Unit) -> Bool { touchesGate(u.x, u.y, size: u.size) }
    /// Can the unit strike the gate at all (t_combat_user_action_melee against the gate object,
    /// 0x627350): only the attacking side (0x40cef0, the gate belongs to the town's army), and not
    /// while it may not attack (Song of Peace).
    public func mayStrikeGate(_ u: Unit) -> Bool {
        gateRect != nil && side(of: u) == 0 && !u.stats.under(144)
    }
    /// The places the unit can strike the gate from this turn, with their move cost (the attack
    /// positions 0x50c4e0 lists for the gate's footprint; its own place first when it is next to it).
    public func gateAttackPositions(_ u: Unit) -> [(x: Int, y: Int, cost: Float)] {
        guard mayStrikeGate(u) else { return [] }
        var out: [(x: Int, y: Int, cost: Float)] = []
        if nextToGate(u) { out.append((u.x, u.y, 0)) }
        for (k, c) in reachable(u) {
            let x = k / Battlefield.size, y = k % Battlefield.size
            if (x, y) != (u.x, u.y), touchesGate(x, y, size: u.size) { out.append((x, y, c)) }
        }
        return out.sorted { $0.cost != $1.cost ? $0.cost < $1.cost : ($0.x, $0.y) < ($1.x, $1.y) }
    }
    /// Turns the unit needs before it strikes the gate (1 = now), for the melee pointer's frame; nil: no way.
    public func turnsToStrikeGate(_ u: Unit) -> Int? {
        guard mayStrikeGate(u) else { return nil }
        if nextToGate(u) { return 1 }
        var best = Float.infinity
        for (k, c) in explore(u, budget: moveBudget(u) * 12) where c < best {
            let x = k / Battlefield.size, y = k % Battlefield.size
            if touchesGate(x, y, size: u.size), field.fits(x, y, size: u.size) || u.stats.has("flying"), !overlaps(x, y, u.size, except: u.id) { best = c }
        }
        guard best < .infinity else { return nil }
        return max(1, Int((best / max(1, moveBudget(u))).rounded(.up)))
    }
    /// A blow on the gate: the attacker's ordinary melee damage (0x575fe0 -> 0x5ee690 / 0x5ee380)
    /// against the gate's defense factor of 1.0 (its stats slots 0x5c12f0 -> 0x63d8f0 return 1.0
    /// for melee and ranged), so the attack / defense ratio is the attack itself, at most 20; the blow
    /// counts as one over the wall (0x570350 meets the closed gate, kind 0x22): an attacker outside
    /// does 1 / F of it, F = 1.25 / 1.5 / 2 (0x57ba30). The gate then takes at most 50 of it and no
    /// more than it has left (0x5bff70, table 0x97ec30).
    func gateBlow(_ u: Unit, moved: Int) -> Int {
        var gate = Combatant(hero: "gate", level: 1)
        gate.defense = 1; gate.abilities = []
        u.stats.onQuicksand = onQuicksand(u.x, u.y, u.size)
        var dmg = QuickCombat.damage(u.stats, gate, rng: &rng, ranged: false, moved: moved)
        if let c = gateCentre {
            let f = [1.0, 1.25, 1.5, 2.0][min(3, field.castleLevel)]
            dmg = max(1, Int((Double(dmg) * (c.0 >= u.centre.0 ? f : 1 / f)).rounded()))
        }
        return field.damageGate(dmg)
    }
    /// The damage a blow on the gate would do (the "Attack gate for N - M damage" text, 0x56f900 with
    /// 0x5ee810 / 0x5ee7d0: not cut to the 50 the gate takes).
    public func gateDamageRange(_ u: Unit) -> (Int, Int) {
        var gate = Combatant(hero: "gate", level: 1)
        gate.defense = 1; gate.abilities = []
        var (lo, hi) = QuickCombat.damageRange(u.stats, gate, ranged: false)
        if let c = gateCentre {
            let f = [1.0, 1.25, 1.5, 2.0][min(3, field.castleLevel)]
            let m = c.0 >= u.centre.0 ? f : 1 / f
            lo = max(1, Int((Double(lo) * m).rounded())); hi = max(1, Int((Double(hi) * m).rounded()))
        }
        return (lo, hi)
    }
    /// Strike the gate (t_combat_user_action_melee on the gate, 0x6261b0 -> 0x56b9b0 -> 0x56ef40): walk
    /// to `position` (or the cheapest place next to it) and strike, each blow of the attack (0x5f2160)
    /// one after the other; the gate never strikes back. Out of reach this turn: walk towards it.
    /// Shots never aim at the gate (0x627700 builds a ranged action only on a creature).
    @discardableResult
    public func attackGate(from position: (Int, Int)? = nil) -> Bool {
        guard finished == nil, let u = current, mayStrikeGate(u) else { return false }
        let options = gateAttackPositions(u)
        let pos: (Int, Int)
        if let p = position, options.contains(where: { $0.x == p.0 && $0.y == p.1 }) { pos = p }
        else if let first = options.first { pos = (first.x, first.y) }
        else {
            var best: (Int, Int)? = nil, bestCost = Float.infinity
            for (k, c) in explore(u, budget: moveBudget(u) * 12) where c < bestCost {
                let x = k / Battlefield.size, y = k % Battlefield.size
                if touchesGate(x, y, size: u.size), !u.stats.has("flying") || field.fits(x, y, size: u.size), !overlaps(x, y, u.size, except: u.id) { best = (x, y); bestCost = c }
            }
            guard let b = best else { return false }
            return move(to: b.0, b.1)
        }
        beginAction(u)
        var movedPoints: Float = 0
        if pos != (u.x, u.y), let p = path(u, to: pos.0, pos.1) {
            movedPoints = reachable(u)[Battle.key(pos.0, pos.1)] ?? 0
            u.moved += movedPoints
            events.append(.move(unit: u.id, path: p, from: (u.x, u.y), flying: u.stats.has("flying"))); u.x = pos.0; u.y = pos.1
            release(by: u)
        }
        if let c = gateCentre { u.facing = Battle.facing(dx: c.0 - u.centre.0, dy: c.1 - u.centre.1) }
        for _ in 0..<strikes(u, ranged: false) where !field.gateDestroyed {
            let done = gateBlow(u, moved: Int(u.moved))
            events.append(.gateHit(unit: u.id, damage: done, broken: field.gateDestroyed))
        }
        if u.stats.under(6) { remove(6, from: u) }
        endAction(u)
        return true
    }
    /// Siege deployment (0x62df10 with formations 3 / 4): a defender on a tower stays; shooters,
    /// heroes and damage casters slide up to the wall; the rest slide to it and step back 4 cells.
    func siegeDeploy() {
        guard field.castleLevel > 0 else { return }
        for u in units where u.side == 1 && !onTower(u) {
            var steps = 0
            while steps < 100, field.fits(u.x + 1, u.y, size: u.size), !overlaps(u.x + 1, u.y, u.size, except: u.id) { u.x += 1; steps += 1 }
            let ranged = u.stats.shooter || u.stats.isHero
            if !ranged {
                for back in stride(from: 4, through: 1, by: -1) where field.fits(u.x - back, u.y, size: u.size) && !overlaps(u.x - back, u.y, u.size, except: u.id) {
                    u.x -= back; break
                }
            }
        }
    }
}

// MARK: saved combat

extension Battle {
    /// The battle as a saved combat keeps it (t_saved_combat, re/combat_save_spec.md): every
    /// stack, the turn order, the round, the random stream, spell-made ground, the field's blocked
    /// cells and the gate. Taken between actions only (`canSnapshot`): nothing is held for the
    /// screen then, so nothing that is only animation needs keeping.
    public struct Snapshot: Codable {
        public var units: [Unit.Saved]
        public var round: Int
        public var order: [Int]
        public var experience: Int
        public var finished: Bool?
        public var retreated: Bool
        public var rng: UInt32
        public var quicksand, smoke: [Int]
        public var initialHealth, lossPenalty: [Int]
        public var grails: [[String]]
        /// The field's blocked cells, one bit a cell (Rock Growth, a broken gate), and the gate's hit points.
        public var blocked: Data
        public var gateHP: Int
    }
    /// Between actions: no blow waits for the screen, no event is waiting to be taken.
    public var canSnapshot: Bool { heldAftermath == nil && deferred.isEmpty && events.isEmpty }

    public func snapshot() -> Snapshot {
        var bits = Data(count: (field.blocked.count + 7) / 8)
        for (k, b) in field.blocked.enumerated() where b { bits[k >> 3] |= UInt8(1 << (k & 7)) }
        return Snapshot(units: units.map(\.saved), round: round, order: order, experience: experience, finished: finished, retreated: retreated,
                        rng: rng.state, quicksand: quicksand.sorted(), smoke: smoke.sorted(), initialHealth: initialHealth, lossPenalty: lossPenalty,
                        grails: grails.map { $0.sorted() }, blocked: bits, gateHP: field.gateHP)
    }

    /// Lay a saved battle over this one (started afresh from the same adventure, so its field,
    /// tables and models are the saved battle's).
    public func restore(_ s: Snapshot) {
        units = s.units.map { Unit(saved: $0) }
        round = s.round; order = s.order; experience = s.experience; finished = s.finished; retreated = s.retreated
        rng.state = s.rng
        quicksand = Set(s.quicksand); smoke = Set(s.smoke)
        initialHealth = s.initialHealth; lossPenalty = s.lossPenalty
        grails = s.grails.map { Set($0) }
        for k in field.blocked.indices where k >> 3 < s.blocked.count { field.blocked[k] = s.blocked[s.blocked.startIndex + (k >> 3)] & UInt8(1 << (k & 7)) != 0 }
        field.gateHP = s.gateHP
        heldAftermath = nil; deferred = []; events = []
        exploreCache = [:]; parentCache = [:]; version &+= 1
    }
}
