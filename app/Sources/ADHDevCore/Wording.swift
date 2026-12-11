import Foundation

/// Every game phrase of the UI, per skin. Neon is the arcade vocabulary; Cozy is cats and tea. Both tables set every
/// field, so a phrase missing from one fails to compile.
///
/// Text that was ALL CAPS is stored in sentence case; the views apply `Skin.caps` (upper in Neon, unchanged in Cozy).
/// Strings that were already mixed case are stored as they were drawn.
public struct Wording: Sendable {
    // MARK: Session states
    public let stateNeeds, stateTurn, stateWorking, stateStarting, stateEnded, stateSolo, stateNone: String

    // MARK: XP, level, combo
    public let xp: String
    public let xpAmount: @Sendable (Int) -> String
    public let xpToday, xpPerHour, xpByHourToday, xpByHourDay, xp30Days, totalXp: String
    public let prepXp: @Sendable (Int) -> String
    public let level, levelBanner, levelShort: String
    public let xpOf: @Sendable (Int, Int) -> String
    public let combo: String

    // MARK: Boss bars and the fight screen
    public let hpNone: String
    public let hpProgress: @Sendable (Int, Int) -> String
    public let manaBar: @Sendable (String) -> String
    public let manaWord: String
    public let defeated, sent: String
    public let quest, hideQuest, combatLog, hideLog, logAll, objectives: String
    public let leaveFight: String
    public let flee: String
    /// Prefixes: the target's key follows, as typed.
    public let defeat, fleeFrom: String
    public let interrupt: String
    public let replyHint: @Sendable (String) -> String
    public let objectivesHint: String
    /// The Reader: tab names, the teaser's call to read on, the "asks you" box, the answer pin, the typed-letters count
    /// and the permission strip's lead ("KEY" + this).
    public let readerThread, readerTicket, readerAll, readAll, asksYou, answering: String
    public let ammo: @Sendable (Int) -> String
    public let wantsTo: String

    // MARK: Claude panel
    public let noSessionHint, soloBossHint, quickTask, enterFight, newFight: String

    // MARK: Prep screen
    public let prepTheRound, pickBosses, breakPrep, startRound, adventure, pickBossesHint, pickProjectToAccept: String
    public let prepNote: @Sendable (Int) -> String
    public let lineupTitle: @Sendable (Int) -> String
    public let objectivesBonus, round: String
    public let roundPreviewNote: String
    public let estimateBase: @Sendable (_ base: Int, _ bounties: Int, _ claude: Int, _ solo: Int) -> String
    public let estimateMultipliers: @Sendable (_ sweep: String, _ prep: Int) -> String
    public let estimateTotal: @Sendable (_ tier1: Int, _ tier3: Int) -> String
    public let roundRunning: String
    public let questGiver: String
    public let acceptQuests: @Sendable (Int) -> String
    public let oneRound: @Sendable (Int) -> String
    public let stepPick, stepLineUp, stepStart, allChip, lateOnly, addToLineup, mirrorNote, dragHint, receiptBase, receiptTier1, receiptTier3: String
    public let startWill: @Sendable (_ bosses: Int, _ claude: Int, _ minutes: Int) -> String
    public let startWhyEmpty, startWhyStarting: String
    public let splitAsk, bringObjectives, lastSession: String
    /// The second line under a length preset (Cozy names the pot); nil when the skin does not.
    public let presetCaption: @Sendable (Int) -> String?

    // MARK: Round card and focus timer
    public let roundOn, prepRound, roundComplete, roundAbandoned, prepNextRound, breakTime, breakWord, breaks: String
    public let breakAndPrep, breakMinutes: @Sendable (Int) -> String
    public let sumBounties, sumCombo, sumSweep, sumPrep: String
    public let noBossFell, abandonedPays, planningBefore: String
    public let wholeLineup: @Sendable (Int) -> String
    public let defeatedCount: @Sendable (Int, Int) -> String

    // MARK: Settings
    public let crabsSetting, shakeSetting, logSizeSetting, logTargetSetting, battleSection: String
    public let groupBattle, groupFocus, soundLevelUp, soundAttack, soundRoundTick: String

    // MARK: Manage overlay
    public let manageButton, manageRevert, manageCancel: String
    public let manageUnsaved, manageSave: @Sendable (Int) -> String
    public let manageWas: @Sendable (String) -> String

    // MARK: Workflow
    public let phases: [Phase: String]
    public let gates: [Gate: String]
    public let phaseClear: @Sendable (Int) -> String
    public let defeatLocked, fleeing, looseEnds, cleanUp: String
    /// Unmerged, merged and not removed, doing with the session ended.
    public let looseGroups: [String]
    public let shipTitle, shipLocal, shipPR, afterShip: String
    /// The gate box's lead: "Next · build → ship" (the two phase labels).
    public let nextLead: @Sendable (_ from: String, _ to: String) -> String
    public let orTypeReply: String
    public let whereLabel: @Sendable (_ branch: String, _ state: WhereState) -> String

    public func state(_ s: SessionState) -> String {
        switch s {
        case .needs: stateNeeds
        case .turn: stateTurn
        case .working: stateWorking
        case .starting: stateStarting
        case .ended: stateEnded
        case .solo: stateSolo
        case .none, .other: stateNone
        }
    }

    public func soundGroup(_ g: SoundGroup) -> String {
        switch g {
        case .battle: groupBattle
        case .focus: groupFocus
        default: g.label
        }
    }

    public func sound(_ s: SoundID) -> String {
        switch s {
        case .levelUp: soundLevelUp
        case .attack: soundAttack
        case .roundTick: soundRoundTick
        default: s.label
        }
    }
}

// MARK: - Neon

public extension Wording {
    static let neon = Wording(
        stateNeeds: "Needs you", stateTurn: "Your turn", stateWorking: "Working", stateStarting: "Starting",
        stateEnded: "Ended", stateSolo: "Solo", stateNone: "No session",
        xp: "XP", xpAmount: { "\($0) XP" }, xpToday: "XP today", xpPerHour: "XP / hr",
        xpByHourToday: "XP by hour · today vs 14-day avg", xpByHourDay: "XP by hour · vs 14 days before",
        xp30Days: "XP · 30 days", totalXp: "Total XP", prepXp: { "Prep XP +\($0)" },
        level: "Level", levelBanner: "Level-up banner", levelShort: "Lv", xpOf: { "\($0) / \($1) XP" }, combo: "Combo",
        hpNone: "♥ HP · no objectives yet",
        hpProgress: { "♥ HP · \($0)/\($1) objectives done" },
        manaBar: { "🧠 MANA · \($0)" }, manaWord: "mana",
        defeated: "Defeated", sent: "Sent",
        quest: "📜 Quest", hideQuest: "📜 Hide quest", combatLog: "⚔ Combat log", hideLog: "⚔ Hide log",
        logAll: "All", objectives: "Objectives",
        leaveFight: "⟵ Leave · fight goes on  Esc", flee: "🏃 Flee",
        defeat: "Defeat", fleeFrom: "Flee from", interrupt: "⛔ Interrupt",
        replyHint: { "reply to \($0) · ⏎ to fire" },
        objectivesHint: "use \"- [ ] …\" lines for objectives (they become the boss's HP)",
        readerThread: "Thread", readerTicket: "Ticket", readerAll: "All", readAll: "⎵ read all", asksYou: "Asks you",
        answering: "answering", ammo: { "\($0) rounds" }, wantsTo: "wants to:",
        noSessionHint: "No session yet. A fight starts Claude on this ticket.",
        soloBossHint: "Solo boss: no Claude on it.",
        quickTask: "⚡ Quick task",
        enterFight: "⚔ Enter fight", newFight: "⚔ New fight",
        prepTheRound: "⚔ Prep the round", pickBosses: "Pick bosses",
        breakPrep: "BREAK · prep the next round while you rest",
        startRound: "⚔ Start round", adventure: "Adventure",
        pickBossesHint: "Pick bosses on the left, invent one below, or ask the quest giver.",
        pickProjectToAccept: "Pick a project (lineup panel) to accept.",
        prepNote: { "\($0)m prepping · counts while you use this screen" },
        lineupTitle: { "Lineup · \($0) boss\($0 == 1 ? "" : "es")" },
        objectivesBonus: "Objectives ×1.25", round: "Round",
        roundPreviewNote: "an estimate, the daemon scores the round",
        estimateBase: { "base \($0) + bounties \($1) (\($2)×40 + \($3)×25, ×1.25 with objectives)" },
        estimateMultipliers: { "× combo ×1–×3 · × sweep ×\($0) if every boss falls · + prep \($1)" },
        estimateTotal: { "every boss falls: \($0) XP at ×1 · \($1) XP at ×3" },
        roundRunning: "A round is running. Finish it first.",
        questGiver: "Quest giver",
        acceptQuests: { "Accept · \($0) quests" },
        oneRound: { "\($0) subtasks · one round" },
        stepPick: "Pick", stepLineUp: "Line up", stepStart: "Start", allChip: "All", lateOnly: "Late only", addToLineup: "Add",
        mirrorNote: "mirrors into the project when picked", dragHint: "drag to reorder", receiptBase: "Focus",
        receiptTier1: "at combo ×1", receiptTier3: "at combo ×3",
        startWill: { "starts \($0) boss\($0 == 1 ? "" : "es") (\($1) with Claude) · \($2) min" },
        startWhyEmpty: "Pick at least one boss first.", startWhyStarting: "Starting…",
        splitAsk: "Ask the quest giver to split it", bringObjectives: "Objectives to bring", lastSession: "Last session",
        presetCaption: { _ in nil },
        roundOn: "⚔ Round on", prepRound: "⚔ Prep round", roundComplete: "Round complete",
        roundAbandoned: "Round abandoned", prepNextRound: "⚔ Prep next round", breakTime: "☕ break time", breakWord: "Break", breaks: "Breaks",
        breakAndPrep: { "☕ \($0)-min break & prep" }, breakMinutes: { "☕ \($0)-min break" },
        sumBounties: "Bounties", sumCombo: "Combo", sumSweep: "Sweep", sumPrep: "Prep",
        noBossFell: "no boss fell", abandonedPays: "abandoned rounds pay 20%", planningBefore: "planning before the fight",
        wholeLineup: { "whole lineup of \($0) defeated" }, defeatedCount: { "\($0)/\($1) defeated" },
        crabsSetting: "Animated crabs", shakeSetting: "Battle shake strength", logSizeSetting: "Combat log text size",
        logTargetSetting: "Combat log shows the target only", battleSection: "Battle",
        groupBattle: "Battle", groupFocus: "Focus & rounds", soundLevelUp: "Level up", soundAttack: "Boss attack",
        soundRoundTick: "Round summary tick",
        manageButton: "⚙ Manage", manageRevert: "Revert", manageCancel: "Cancel",
        manageUnsaved: { "● \($0) unsaved" }, manageSave: { "Save · \($0)" }, manageWas: { "was: \($0)" },
        phases: [.proto: "Proto", .spec: "Spec", .plan: "Plan", .build: "Build", .ship: "Ship"],
        gates: [.feelsRight: "Feels right", .writeRequirements: "Write requirements", .planIt: "Plan it", .buildIt: "Build it", .shipIt: "Ship it"],
        phaseClear: { "Phase clear +\($0) XP" },
        defeatLocked: "Defeat · unlocks at Ship", fleeing: "Fleeing to CI", looseEnds: "Loose ends", cleanUp: "Clean up",
        looseGroups: ["Unmerged", "Merged, not removed", "Doing, session ended"],
        shipTitle: "Ship", shipLocal: "Local merge", shipPR: "Pull request", afterShip: "After ship, run",
        nextLead: { "Next · \($0) → \($1)" }, orTypeReply: "or type a reply",
        whereLabel: { branch, state in
            switch state {
            case .throwaway: "\(branch) · throwaway"
            case .ahead(let n): "\(branch) · \(n) ahead · not on main"
            case .prOpen(let n): "\(branch) · PR #\(n) open"
            case .onMain: "on main ✓"
            case .worktreeLeft: "\(branch) · merged · worktree left"
            }
        })
}

// MARK: - Cozy

public extension Wording {
    static let cozy = Wording(
        stateNeeds: "Wants you", stateTurn: "Your turn to talk", stateWorking: "Purring", stateStarting: "Waking up",
        stateEnded: "Asleep", stateSolo: "On its own", stateNone: "Not here yet",
        xp: "warmth", xpAmount: { "\($0) warmth" }, xpToday: "Warmth today", xpPerHour: "Warmth / hr",
        xpByHourToday: "Warmth by hour · today vs 14-day avg", xpByHourDay: "Warmth by hour · vs 14 days before",
        xp30Days: "Warmth · 30 days", totalXp: "Total warmth", prepXp: { "Planning warmth +\($0)" },
        level: "Cozy level", levelBanner: "Cozy level-up banner", levelShort: "Cozy lv", xpOf: { "\($0) / \($1) warmth" }, combo: "Purr streak",
        hpNone: "♥ Tea · no little things yet",
        hpProgress: { "♥ Tea · \($0)/\($1) little things done" },
        manaBar: { "🧠 Attention · \($0)" }, manaWord: "attention",
        defeated: "Tucked in", sent: "+1 purr",
        quest: "📖 Story", hideQuest: "📖 Hide story", combatLog: "💬 Chat", hideLog: "💬 Hide chat",
        logAll: "Everyone", objectives: "Little things",
        leaveFight: "⟵ Leave · the visit goes on  Esc", flee: "💤 Let it nap",
        defeat: "Tuck in", fleeFrom: "Let it nap ·", interrupt: "🤫 Hush",
        replyHint: { "reply to \($0) · ⏎ to send" },
        objectivesHint: "use \"- [ ] …\" lines for the little things (they fill the cat's tea)",
        readerThread: "Chat", readerTicket: "Story", readerAll: "Everyone", readAll: "⎵ read all", asksYou: "Asks you",
        answering: "answering", ammo: { _ in "" }, wantsTo: "would like to:",
        noSessionHint: "No session yet. A visit wakes Claude up on this ticket.",
        soloBossHint: "Solo cat: no Claude on it.",
        quickTask: "☕ Quick visit",
        enterFight: "🍵 Join the visit", newFight: "🍵 New visit",
        prepTheRound: "🍵 Who's coming over?", pickBosses: "Pick cats",
        breakPrep: "Stretch & refill · plan the next tea break while you rest",
        startRound: "☕ Put the kettle on", adventure: "Long story",
        pickBossesHint: "Pick cats on the left, invent one below, or ask the wise old cat.",
        pickProjectToAccept: "Pick a project (guest list) to accept.",
        prepNote: { "\($0)m planning · counts while you use this screen" },
        lineupTitle: { "Guest list · \($0) cat\($0 == 1 ? "" : "s")" },
        objectivesBonus: "Little things ×1.25", round: "Tea break",
        roundPreviewNote: "an estimate, the daemon scores the tea break",
        estimateBase: { "base \($0) + treats \($1) (\($2)×40 + \($3)×25, ×1.25 with little things)" },
        estimateMultipliers: { "× purr streak ×1–×3 · × full house ×\($0) if every cat is tucked in · + planning \($1)" },
        estimateTotal: { "every cat tucked in: \($0) warmth at ×1 · \($1) warmth at ×3" },
        roundRunning: "A tea break is running. Finish it first.",
        questGiver: "The wise old cat",
        acceptQuests: { "Accept · \($0) stories" },
        oneRound: { "\($0) subtasks · one tea break" },
        stepPick: "pick cats", stepLineUp: "line them up", stepStart: "put the kettle on", allChip: "Everyone", lateOnly: "Late only", addToLineup: "Invite",
        mirrorNote: "a stray cat · moves into the project when invited", dragHint: "drag to reorder", receiptBase: "the pot itself",
        receiptTier1: "calm", receiptTier3: "purr streak ×3",
        startWill: { "wakes \($1) cat\($1 == 1 ? "" : "s") and starts a \($2) min pot" },
        startWhyEmpty: "Invite at least one cat first.", startWhyStarting: "Putting the kettle on…",
        splitAsk: "Ask the wise old cat to split it", bringObjectives: "Little things to bring", lastSession: "Last time",
        presetCaption: { ["15": "a cup", "25": "a pot", "50": "an afternoon"][String($0)] },
        roundOn: "🍵 Tea break on", prepRound: "🍵 Plan tea break", roundComplete: "Tea break complete",
        roundAbandoned: "Tea break cut short", prepNextRound: "🍵 Plan the next tea break", breakTime: "☕ Stretch & refill", breakWord: "Stretch & refill", breaks: "Stretches",
        breakAndPrep: { "☕ \($0)-min stretch & plan" }, breakMinutes: { "☕ \($0)-min stretch" },
        sumBounties: "Treats", sumCombo: "Purr streak", sumSweep: "Full house", sumPrep: "Planning",
        noBossFell: "no cat tucked in", abandonedPays: "cut-short tea breaks pay 20%", planningBefore: "planning before the visit",
        wholeLineup: { "all \($0) cats tucked in" }, defeatedCount: { "\($0)/\($1) tucked in" },
        crabsSetting: "Animated cats", shakeSetting: "Shake strength", logSizeSetting: "Chat text size",
        logTargetSetting: "Chat shows the target only", battleSection: "Visit",
        groupBattle: "Visit", groupFocus: "Focus & tea breaks", soundLevelUp: "Cozy level up", soundAttack: "Cat reply",
        soundRoundTick: "Tea break summary tick",
        manageButton: "⚙ Tidy up", manageRevert: "Undo changes", manageCancel: "Never mind",
        manageUnsaved: { "● \($0) changed" }, manageSave: { "Keep · \($0)" }, manageWas: { "was: \($0)" },
        phases: [.proto: "Sketch", .spec: "Recipe", .plan: "Plan", .build: "Bake", .ship: "Serve"],
        gates: [.feelsRight: "Feels right", .writeRequirements: "Write the recipe", .planIt: "Plan it", .buildIt: "Bake it", .shipIt: "Serve it"],
        phaseClear: { "Moved on · +\($0) warmth" },
        defeatLocked: "Tuck in · once it's served", fleeing: "Waiting for a taste", looseEnds: "Loose threads", cleanUp: "Tidy up",
        looseGroups: ["Not on main yet", "On main, still lying around", "Asleep, still in progress"],
        shipTitle: "How this project serves", shipLocal: "Merge it here", shipPR: "Open a pull request", afterShip: "Once it's served, run",
        nextLead: { "Next up · \($0) → \($1)" }, orTypeReply: "or just say something",
        whereLabel: { branch, state in
            switch state {
            case .throwaway: "\(branch) · just a sketch"
            case .ahead(let n): "\(branch) · \(n) ahead · not on main yet"
            case .prOpen(let n): "\(branch) · PR #\(n) waiting"
            case .onMain: "on main ✓"
            case .worktreeLeft: "\(branch) · on main · worktree still out"
            }
        })
}
