import Foundation

/// A saved game (our own format, JSON in a .h4s file -- not the original's): the scenario it was
/// started from and everything that has changed since. Loading starts the scenario afresh (its
/// start is deterministic) and puts this state back over it.
public struct SaveGame: Codable {
    public var version = 1
    public var mapPath: String
    public var savedAt = Date()
    public var day: Int
    public var resources: [String: Int]
    public var heroes: [HeroState]
    public var towns: [TownState]
    public var mines: [CellFlag]
    public var dwellings: [CellCount]
    public var monsters: [MonsterState]
    public var removed: [MapScene.SavedObject]
    /// Objects moved on the map (wandering stacks that walked up to a hero), in order.
    public var moved: [MapScene.MovedObject]? = nil
    public var scripts: ScriptSave
    public var outcome: Bool?
    public var victoryDays: Int?
    /// The end of the scenario (EndSequence.swift).
    public var victoryTeam: Int? = nil, winningTeam: Int? = nil
    public var eliminatedPlayers: [Int]? = nil, lostPlayers: [Int]? = nil
    public var battlesWon: [Int: Int]? = nil, battlePoints: [Int: Int]? = nil, questsCompleted: [Int: Int]? = nil
    public var carriedIn: Carryover? = nil
    /// Per map level (saves from before the underground: nil, the surface's are `removed`/`moved`).
    public var removedByLevel: [[MapScene.SavedObject]]? = nil
    public var movedByLevel: [[MapScene.MovedObject]]? = nil
    public var level: Int? = nil
    public var objectStates: [String: ObjectState]? = nil
    public var enemyHeroes: [HeroState]? = nil
    /// Set by saves that store the armies' patrols (HeroState.patrol); absent, the placed armies'
    /// patrols are taken again from the map (GameState.backfillPatrols).
    public var patrols: Bool? = nil
    public var aiResources: [Int: [String: Int]]? = nil
    /// The human's keys (older saves); `playerKeys` has every player's.
    public var keys: [String]? = nil
    public var playerKeys: [Int: [String]]? = nil
    public var mineOwners: [Int?]? = nil
    /// Each mine's guards (nil: none anywhere, an older save).
    public var mineGuards: [[Stack]]? = nil
    public var boats: [Boat]? = nil
    public var obeliskVisits: [String: Int]? = nil, digSites: [String: [Int]]? = nil, dug: [String]? = nil
    public var shroudVisits: [String: [Int]]? = nil
    public var usedArtifacts: [Int]? = nil
    public var sanctuaryGuests: [String: HeroState]? = nil, sanctuaryPaid: [String]? = nil
    /// The shroud per level (one byte a cell, base64).
    public var fog: [String]? = nil
    /// The month's creature, the next one, the remembered spawn places, the stacks months added (per level).
    public var monthCreature: String? = nil, nextMonthCreature: String? = nil
    public var monthSpawns: [MonthSpawnRecord]? = nil
    public var addedByLevel: [[MapScene.AddedCreature]]? = nil
    /// The player's difficulty (game +0x64c).
    public var difficulty: Int? = nil
    /// Caravans (heroes4.exe map block 0x4e5300: the seven places, arrival day, owner, destination
    /// town, origin name, id) and the next id.
    public var caravans: [CaravanState]? = nil
    public var nextCaravanId: Int? = nil
    /// A cheat code was used (game +0xe0).
    public var cheated: Bool? = nil
    /// A battle saved from its options dialog (re/combat_save_spec.md; nil: an adventure save).
    public var combat: SavedCombat? = nil

    public struct SlotState: Codable { public var stack: Stack?; public var hero: HeroState? }
    public struct CaravanState: Codable {
        public var id, owner: Int
        public var town: Cell
        public var origin: String
        public var arrivalDay: Int
        public var slots: [SlotState?]
    }

    public struct Stack: Codable {
        public var creature: String; public var count: Int
        /// The stack's adventure spells (Hero.Stack.adventureEffects; absent in older saves and when none).
        public var adventureEffects: [Int]? = nil
        public init(creature: String, count: Int, adventureEffects: [Int]? = nil) { self.creature = creature; self.count = count; self.adventureEffects = adventureEffects }
        public init(_ s: Hero.Stack) { self.init(creature: s.creature, count: s.count, adventureEffects: s.adventureEffects.isEmpty ? nil : s.adventureEffects.sorted()) }
        public var stack: Hero.Stack { Hero.Stack(creature: creature, count: count, adventureEffects: Set(adventureEffects ?? [])) }
    }
    public struct Cell: Codable { public var x: Int, y: Int }
    public struct HeroState: Codable {
        public var actor, name, keyword, alignment: String
        public var army: [Stack]
        public var skills: [String: Int]
        public var experience: Int
        public var home: Cell
        public var x, y: Int
        public var facing: String
        public var movement, maxMovement: Float
        public var plan: [Cell]
        public var target: Cell?, targetName: String?
        // (added with the hero system; absent in older saves)
        public var level: Int?, heroClass: Int?, lastCombatOffer: Int?
        public var equipped: [Int?]?, backpack: [Int]?
        public var companions: [HeroState]?
        public var z: Int?
        public var bonuses: [Int]?          // attack, defense, speed, spell points, dream teachers, spell points now (-1 full), mana today
        public var visitedObjects: [String]?, fountainEffects: [String]?, timedEffects: [String: Int]?
        public var eluded: [Int]? = nil
        public var universitySlots: [String: [Int]]?
        public var armyLuck: [String: Int]?, armyMorale: [String: Int]?, templeAlignment: String?
        public var spells: [Int]?
        /// The hero's own adventure spells (Hero.adventureEffects).
        public var adventureEffects: [Int]? = nil
        public var owner: Int?
        public var boat: String?
        // (added with army splitting: an army without a hero, the army list's order)
        public var heroless: Bool?, listRank: Int?
        // (added with the corrected hero sex: +0x634, 1 male; absent: a save that may hold a map
        // hero drawn with the other sex, put right from its table.heroes record on load)
        public var male: Bool?
        /// Hero.patrol: type, radius, home x, home y (absent: none).
        public var patrol: [Int]? = nil
    }
    public struct TownState: Codable {
        public var x, y: Int
        public var name: String
        public var owned: Bool, owner: Int?
        public var buildings: [String]
        public var available: [String: Int]
        public var builtToday: Bool
        public var guildSpells: [[Int]]? = nil
        public var garrison: [Stack]? = nil
        public var garrisonHeroes: [HeroState]? = nil
        /// Town.garrisonBackpack (absent: empty).
        public var garrisonBackpack: [Int]? = nil
        public var growthRemainder: [String: Int]? = nil
        public var prisoners: [HeroState]? = nil
        /// The player each prisoner was taken from (town+0x158's second field), in prisoner order;
        /// absent in older saves: the hero's own owner.
        public var prisonerPlayers: [Int]? = nil
    }
    public struct CellFlag: Codable { public var x, y: Int; public var on: Bool }
    public struct CellCount: Codable { public var x, y: Int; public var count: Int; public var owned: Bool? = nil; public var fourteenths: Int? = nil
        /// A map dwelling's owner colour, guards and their growth, visitors.
        public var owner: Int? = nil, guards: Int? = nil, guardFraction: Int? = nil, visited: [Int]? = nil }
    public struct MonsterState: Codable {
        public var x, y: Int, name, creature: String
        public var count: Int
        public var extra: [Stack]
        public var z: Int? = nil
        public var origin: MonthOrigin? = nil
        public var uid: Int? = nil
        public var artifacts: [Int]? = nil
        /// The guards of a mine / dwelling / bank being fought (Monster.bank).
        public var bank: String? = nil
    }
    public struct ScriptSave: Codable {
        public var numbers: [String: Int], flags: [String: Bool], messages: [String]
        public var victoryText: String?, lossText: String?, standardVictoryOn: Bool
        public var mapEventsEnabled: [Bool]
        public var townEventsEnabled: [String: [Bool]]
        public var placedEventsEnabled: [Bool]? = nil
        public var heroEventsEnabled: [String: [Bool]]? = nil
        public var armyEventsEnabled: [String: [Bool]]? = nil
    }

    public func write(to url: URL) throws {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: url, options: .atomic)
    }
    public static func read(_ url: URL) throws -> SaveGame {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(SaveGame.self, from: Data(contentsOf: url))
    }
}

extension GameState {
    /// Everything that changed since the scenario started.
    public func snapshot(mapPath: String) -> SaveGame {
        let heroStates: [SaveGame.HeroState] = heroes.map { SaveGame.state(of: $0) }
        var townStates: [SaveGame.TownState] = []
        for t in towns {
            let g: [SaveGame.Stack] = t.garrison.map { SaveGame.Stack($0) }
            townStates.append(SaveGame.TownState(x: t.x, y: t.y, name: t.name, owned: t.owned, owner: t.owner, buildings: Array(t.buildings).sorted(),
                                                 available: t.available, builtToday: t.builtToday, guildSpells: t.guildSpells, garrison: g,
                                                 garrisonHeroes: t.garrisonHeroes.map { garrisonState($0) }, garrisonBackpack: savedGarrisonBackpack(t),
                                                 growthRemainder: t.growthRemainder,
                                                  prisoners: t.prisoners.isEmpty ? nil : t.prisoners.map { SaveGame.state(of: $0.hero) },
                                                  prisonerPlayers: t.prisoners.isEmpty ? nil : t.prisoners.map(\.player)))
        }
        let mineFlags: [SaveGame.CellFlag] = mines.map { SaveGame.CellFlag(x: $0.x, y: $0.y, on: $0.owned) }
        let dwellingCounts: [SaveGame.CellCount] = dwellings.map { SaveGame.CellCount(x: $0.x, y: $0.y, count: $0.available, owned: $0.owned, fourteenths: $0.fourteenths, owner: $0.owner, guards: $0.guards, guardFraction: $0.guardFraction, visited: $0.visited.sorted()) }
        var monsterStates: [SaveGame.MonsterState] = []
        for m in monsters {
            let extra: [SaveGame.Stack] = m.extra.map { SaveGame.Stack(creature: $0.creature, count: $0.count) }
            monsterStates.append(SaveGame.MonsterState(x: m.x, y: m.y, name: m.name, creature: m.creature, count: m.count, extra: extra, z: m.z, origin: m.origin, uid: m.uid, artifacts: m.artifacts.isEmpty ? nil : m.artifacts, bank: m.bank))
        }
        var townEv: [String: [Bool]] = [:]
        for (k, v) in scripts.townEvents { townEv["\(k)"] = v.map { $0.enabled } }
        let sc = SaveGame.ScriptSave(numbers: scripts.numbers, flags: scripts.flags, messages: scripts.messages,
                                     victoryText: scripts.victoryText, lossText: scripts.lossText, standardVictoryOn: scripts.standardVictoryOn,
                                     mapEventsEnabled: scripts.mapEvents.map { $0.enabled }, townEventsEnabled: townEv,
                                     placedEventsEnabled: scripts.placedEvents.map { $0.enabled },
                                     heroEventsEnabled: scripts.heroEvents.mapValues { $0.map(\.enabled) },
                                     armyEventsEnabled: scripts.armyEvents.mapValues { $0.map(\.enabled) })
        var s = SaveGame(mapPath: mapPath, day: day, resources: resources, heroes: heroStates, towns: townStates, mines: mineFlags,
                         dwellings: dwellingCounts, monsters: monsterStates, removed: scene.removed, moved: scene.moved, scripts: sc,
                         outcome: outcome, victoryDays: victoryDays)
        s.removedByLevel = scenes.map { $0.removed }; s.movedByLevel = scenes.map { $0.moved }; s.level = level
        s.victoryTeam = victoryTeam; s.winningTeam = winningTeam
        s.eliminatedPlayers = eliminatedPlayers.sorted(); s.lostPlayers = lostPlayers.sorted()
        s.battlesWon = battlesWon; s.battlePoints = battlePoints; s.questsCompleted = questsCompleted; s.carriedIn = carriedIn
        s.objectStates = objectStates; s.usedArtifacts = Array(usedArtifacts).sorted()
        s.enemyHeroes = enemyHeroes.map { SaveGame.state(of: $0) }; s.aiResources = aiResources; s.difficulty = difficulty; s.playerKeys = keys.mapValues { Array($0).sorted() }
        s.mineOwners = mines.map { $0.owner }
        if mines.contains(where: { !$0.guards.isEmpty }) { s.mineGuards = mines.map { $0.guards.map { SaveGame.Stack(creature: $0.creature, count: $0.count) } } }
        s.boats = boats
        s.obeliskVisits = obeliskVisits; s.digSites = digSites; s.dug = Array(dug).sorted()
        s.shroudVisits = shroudVisits
        s.sanctuaryGuests = sanctuaryGuests.mapValues { SaveGame.state(of: $0) }; s.sanctuaryPaid = Array(sanctuaryPaid).sorted()
        s.fog = fog.map { Data($0).base64EncodedString() }
        s.monthCreature = monthCreature; s.nextMonthCreature = nextMonthCreature; s.monthSpawns = monthSpawns
        s.addedByLevel = scenes.map { $0.added }
        s.caravans = caravans.map { c in
            SaveGame.CaravanState(id: c.id, owner: c.owner, town: .init(x: towns[c.destination].x, y: towns[c.destination].y), origin: c.origin,
                                  arrivalDay: c.arrivalDay, slots: c.slots.map { sl in
                                      sl.map { SaveGame.SlotState(stack: $0.stack.map { SaveGame.Stack($0) }, hero: $0.hero.map { SaveGame.state(of: $0) }) } })
        }
        s.nextCaravanId = nextCaravanId
        s.cheated = cheated ? true : nil
        s.patrols = true
        return s
    }

    /// Put a saved game's state over this freshly started scenario.
    public func restore(_ s: SaveGame) {
        day = s.day
        resources = s.resources
        let playing = level
        for l in scenes.indices {
            level = l
            let moved = s.movedByLevel.map { l < $0.count ? $0[l] : [] } ?? (l == 0 ? s.moved ?? [] : [])
            let removed = s.removedByLevel.map { l < $0.count ? $0[l] : [] } ?? (l == 0 ? s.removed : [])
            for m in moved {
                if let p = scene.placed.first(where: { $0.cellX == m.fromX && $0.cellY == m.fromY && $0.name == m.name }) {
                    passability.free(m.fromX, m.fromY); passability.block(m.toX, m.toY)
                    scene.relocate(p, toX: m.toX, y: m.toY)
                }
            }
            // stacks the months added go back first: `removed` may take some off again
            for a in (s.addedByLevel.map { l < $0.count ? $0[l] : [] } ?? []) where scene.addCreature(a.creature, x: a.x, y: a.y, facing: a.facing) != nil {
                passability.block(a.x, a.y); passability.openTrigger(a.x, a.y, object: Int.max)
            }
            scene.removeAll(removed)
            for o in removed { passability.free(o.x, o.y) }
        }
        level = s.level ?? playing
        heroes = s.heroes.map { SaveGame.hero(from: $0, tables: tables) }
        for t in s.towns {
            guard let i = towns.firstIndex(where: { $0.x == t.x && $0.y == t.y }) else { continue }
            towns[i].name = t.name; towns[i].owned = t.owned; towns[i].owner = t.owner
            towns[i].buildings = Set(t.buildings); towns[i].available = t.available; towns[i].builtToday = t.builtToday
            if let gs = t.guildSpells { towns[i].guildSpells = gs }
            if let g = t.garrison { towns[i].garrison = g.map { $0.stack } }
            towns[i].garrisonHeroes = (t.garrisonHeroes ?? []).map { SaveGame.hero(from: $0, tables: tables) }
            towns[i].garrisonBackpack = t.garrisonBackpack ?? []
            towns[i].growthRemainder = t.growthRemainder ?? [:]
            towns[i].prisoners = (t.prisoners ?? []).enumerated().map { k, s in
                let h = SaveGame.hero(from: s, tables: tables)
                return Prisoner(hero: h, player: t.prisonerPlayers.flatMap { k < $0.count ? $0[k] : nil } ?? h.owner)
            }
        }
        for m in s.mines { if let i = mines.firstIndex(where: { $0.x == m.x && $0.y == m.y }) { mines[i].owned = m.on } }
        for d in s.dwellings { if let i = dwellings.firstIndex(where: { $0.x == d.x && $0.y == d.y }) { dwellings[i].available = d.count; dwellings[i].owned = d.owned ?? false; dwellings[i].fourteenths = d.fourteenths ?? 0
            if d.guards != nil || d.owner != nil || d.owned == true { dwellings[i].owner = d.owner ?? (d.owned == true ? map.humanColour : nil); dwellings[i].guards = d.guards ?? 0 }
            dwellings[i].guardFraction = d.guardFraction ?? 0; dwellings[i].visited = Set(d.visited ?? []) } }
        // the monsters as saved: the beaten ones are gone (their objects are in `removed`), the rest keep their size
        monsters = s.monsters.map { st in
            var m = Monster(x: st.x, y: st.y, name: st.name, creature: st.creature, count: st.count, extra: st.extra.map { ($0.creature, $0.count) })
            m.z = st.z ?? 0; m.origin = st.origin; m.artifacts = st.artifacts ?? []; m.bank = st.bank
            if let u = st.uid { m.uid = u }
            return m
        }
        Monster.lastUID = max(Monster.lastUID, monsters.map(\.uid).max() ?? 0)
        scripts.numbers = s.scripts.numbers; scripts.flags = s.scripts.flags; scripts.messages = s.scripts.messages
        scripts.victoryText = s.scripts.victoryText; scripts.lossText = s.scripts.lossText
        scripts.standardVictoryOn = s.scripts.standardVictoryOn
        for (i, e) in s.scripts.mapEventsEnabled.enumerated() where i < scripts.mapEvents.count { scripts.mapEvents[i].enabled = e }
        for (i, e) in (s.scripts.placedEventsEnabled ?? []).enumerated() where i < scripts.placedEvents.count { scripts.placedEvents[i].enabled = e }
        for (k, list) in s.scripts.townEventsEnabled {
            guard let t = Int(k), var evs = scripts.townEvents[t] else { continue }
            for (i, e) in list.enumerated() where i < evs.count { evs[i].enabled = e }
            scripts.townEvents[t] = evs
        }
        for (k, list) in s.scripts.heroEventsEnabled ?? [:] {
            guard var evs = scripts.heroEvents[k] else { continue }
            for (i, e) in list.enumerated() where i < evs.count { evs[i].enabled = e }
            scripts.heroEvents[k] = evs
        }
        for (k, list) in s.scripts.armyEventsEnabled ?? [:] {
            guard var evs = scripts.armyEvents[k] else { continue }
            for (i, e) in list.enumerated() where i < evs.count { evs[i].enabled = e }
            scripts.armyEvents[k] = evs
        }
        outcome = s.outcome; victoryDays = s.victoryDays
        // a save from before the teams: a running hold was the human's
        victoryTeam = s.victoryTeam ?? (s.victoryDays != nil ? team(of: map.humanColour) : nil)
        winningTeam = s.winningTeam
        eliminatedPlayers = Set(s.eliminatedPlayers ?? []); lostPlayers = Set(s.lostPlayers ?? [])
        battlesWon = s.battlesWon ?? [:]; battlePoints = s.battlePoints ?? [:]; questsCompleted = s.questsCompleted ?? [:]
        carriedIn = s.carriedIn
        cheated = s.cheated ?? false
        if let c = s.monthCreature { monthCreature = c }
        if let c = s.nextMonthCreature { nextMonthCreature = c }
        if let r = s.monthSpawns { monthSpawns = r }
        if let o = s.objectStates { objectStates = o }
        if let u = s.usedArtifacts { usedArtifacts = Set(u) }
        if let e = s.enemyHeroes {
            for h in enemyHeroes { if h.z < passabilities.count { passabilities[h.z].free(h.x, h.y) } }
            enemyHeroes = []
            for st in e { place(enemy: SaveGame.hero(from: st, tables: tables)) }
        }
        if let a = s.aiResources { aiResources = a }
        if let d = s.difficulty { difficulty = d }
        if let k = s.playerKeys { keys = k.mapValues { Set($0) } } else if let k = s.keys { keys = [map.humanColour: Set(k)] }
        if let o = s.obeliskVisits { obeliskVisits = o }
        if let v = s.shroudVisits { shroudVisits = v }
        if let d = s.digSites { digSites = d }
        if let d = s.dug { dug = Set(d) }
        sanctuaryGuests = (s.sanctuaryGuests ?? [:]).mapValues { SaveGame.hero(from: $0, tables: tables) }
        sanctuaryPaid = Set(s.sanctuaryPaid ?? [])
        reapplyGarrisons()
        applyBorderGates(for: map.humanColour)
        if let f = s.fog { fog = f.compactMap { Data(base64Encoded: $0).map { [UInt8]($0) } }; fogLevel = []; updateVision() }
        if let bs = s.boats { boats = bs; for b in bs where b.z < passabilities.count { passabilities[b.z].block(b.x, b.y) } }
        caravans = (s.caravans ?? []).compactMap { c in
            guard let t = towns.firstIndex(where: { $0.x == c.town.x && $0.y == c.town.y }) else { return nil }
            let slots: [ArmySlot?] = c.slots.map { sl in
                if let h = sl?.hero { return .hero(SaveGame.hero(from: h, tables: tables)) }
                if let st = sl?.stack { return .stack(st.stack) }
                return nil
            }
            return Caravan(id: c.id, owner: c.owner, destination: t, origin: c.origin, arrivalDay: c.arrivalDay, slots: slots)
        }
        nextCaravanId = s.nextCaravanId ?? ((caravans.map(\.id).max() ?? 0) + 1)
        if let mo = s.mineOwners { for (i, o) in mo.enumerated() where i < mines.count { mines[i].owner = o } }
        if let mg = s.mineGuards { for (i, g) in mg.enumerated() where i < mines.count { mines[i].guards = g.map { Hero.Stack(creature: $0.creature, count: $0.count) } } }
        else { for i in mines.indices { mines[i].guards = [] } }
        if s.patrols == nil { backfillPatrols() }
        if let c = s.combat { resumeBattle(c) }
    }

    /// A save made before the armies kept their patrols: each army the map places gets its
    /// record's patrol back when exactly one army of the save is it -- the same owner and level,
    /// and for a hero's army its lead hero's name, for an army without a hero one that is still
    /// homed on (or standing on) its start cell; several such: the one whose creatures all come
    /// from the record. Still ambiguous, or none: left without (no limit), as nothing in the
    /// save tells them apart. Armies formed later (from towns, splits) start free in the
    /// original too (t_army ctor 0x51fa90 -> 0x63f3c0: type 0, radius 255).
    func backfillPatrols() {
        let names = RuleTables.creatureIds
        for o in map.objects where o.type == "hero_army" {
            guard let p = Hero.Patrol(placed: o), p.type != 0 || p.radius != 255 else { continue }
            let owner = o.owner ?? -1
            let pool = (owner == map.humanColour ? heroes : enemyHeroes).filter { $0.owner == owner && $0.z == o.level && $0.patrol == nil }
            var found: [Hero]
            if let lead = o.heroes.first?.name, !lead.isEmpty {
                found = pool.filter { !$0.heroless && $0.name == lead }
            } else if o.heroes.isEmpty {
                found = pool.filter { $0.heroless && ($0.home == (o.x, o.y) || ($0.x, $0.y) == (o.x, o.y)) }
                if found.count > 1 {
                    let placed = Set((o.army ?? []).compactMap { $0 }.compactMap { $0.creature < names.count ? names[$0.creature] : nil })
                    found = found.filter { Set($0.army.map(\.creature)).isSubset(of: placed) }
                }
            } else { found = [] }   // a hero the map leaves unnamed: no way to know which it became
            if found.count == 1 { found[0].patrol = p }
        }
    }
}

extension SaveGame {
    static func state(of h: Hero) -> HeroState {
        var st = HeroState(actor: h.actor, name: h.name, keyword: h.keyword, alignment: h.alignment,
                           army: h.army.map { SaveGame.Stack($0) }, skills: h.skills,
                           experience: h.experience, home: .init(x: h.home.x, y: h.home.y), x: h.x, y: h.y, facing: h.facing,
                           movement: h.movement, maxMovement: h.maxMovement,
                           plan: (h.path.isEmpty ? h.plan : h.path).map { .init(x: $0.x, y: $0.y) },
                           target: h.target.map { .init(x: $0.x, y: $0.y) }, targetName: h.target?.name)
        st.level = h.level; st.heroClass = h.heroClass; st.lastCombatOffer = h.lastCombatOffer
        st.equipped = h.equipped; st.backpack = h.backpack
        st.companions = h.companions.map { state(of: $0) }
        st.z = h.z
        st.owner = h.owner
        st.boat = h.boat
        st.heroless = h.heroless ? true : nil; st.listRank = h.listRank
        st.bonuses = [h.attackBonus, h.defenseBonus, h.speedBonus, h.spellPointBonus, h.dreamTeachers, h.spellPoints ?? -1, h.manaRestoredToday]
        st.visitedObjects = Array(h.visitedObjects).sorted(); st.eluded = h.eluded.isEmpty ? nil : h.eluded.sorted(); st.fountainEffects = Array(h.fountainEffects).sorted(); st.timedEffects = h.timedEffects; st.universitySlots = h.universitySlots.isEmpty ? nil : h.universitySlots
        st.armyLuck = h.armyLuck; st.armyMorale = h.armyMorale; st.templeAlignment = h.templeAlignment
        st.spells = Array(h.spells).sorted()
        st.adventureEffects = h.adventureEffects.isEmpty ? nil : h.adventureEffects.sorted()
        if !h.heroless, h.actor.hasPrefix("hero.") { st.male = h.isMale }
        st.patrol = h.patrol.map { [$0.type, $0.radius, $0.home.x, $0.home.y] }
        return st
    }
    /// A saved hero; `tables` puts right the sex of a hero saved before the sex fix (`male` absent):
    /// its record's (the remake had read the map's sex byte reversed, 1 being male).
    static func hero(from st: HeroState, tables: RuleTables?) -> Hero {
        let h = Hero(actor: st.actor, x: st.x, y: st.y, movement: st.maxMovement)
        h.name = st.name; h.keyword = st.keyword; h.alignment = st.alignment
        if st.male == nil, !(st.heroless ?? false), let r = h.record(in: tables) { h.setSex(male: r.sex == "male") }
        h.army = st.army.map { $0.stack }
        h.skills = st.skills; h.experience = st.experience; h.home = (st.home.x, st.home.y)
        h.level = st.level ?? Hero.level(for: st.experience)
        h.heroClass = st.heroClass ?? -1; h.lastCombatOffer = st.lastCombatOffer ?? 0
        if let e = st.equipped { h.equipped = e }
        h.backpack = st.backpack ?? []
        h.companions = (st.companions ?? []).map { hero(from: $0, tables: tables) }
        h.z = st.z ?? 0
        h.owner = st.owner ?? 0
        h.boat = st.boat
        h.heroless = st.heroless ?? false; h.listRank = st.listRank ?? 0
        if let p = st.patrol, p.count == 4 { h.patrol = Hero.Patrol(type: p[0], radius: p[1], home: (p[2], p[3])) }
        if let b = st.bonuses, b.count >= 7 {
            h.attackBonus = b[0]; h.defenseBonus = b[1]; h.speedBonus = b[2]; h.spellPointBonus = b[3]; h.dreamTeachers = b[4]
            h.spellPoints = b[5] < 0 ? nil : b[5]; h.manaRestoredToday = b[6]
        }
        h.visitedObjects = Set(st.visitedObjects ?? []); h.eluded = Set(st.eluded ?? []); h.fountainEffects = Set(st.fountainEffects ?? []); h.timedEffects = st.timedEffects ?? [:]; h.universitySlots = st.universitySlots ?? [:]
        h.armyLuck = st.armyLuck ?? [:]; h.armyMorale = st.armyMorale ?? [:]; h.templeAlignment = st.templeAlignment
        h.spells = Set(st.spells ?? [])
        h.adventureEffects = Set(st.adventureEffects ?? [])
        h.facing = st.facing; h.movement = st.movement; h.maxMovement = st.maxMovement
        h.plan = st.plan.map { ($0.x, $0.y) }
        if let t = st.target, let n = st.targetName { h.target = (t.x, t.y, n) }
        return h
    }
}
