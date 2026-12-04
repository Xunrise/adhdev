import Foundation

/// The workflow's gates: the button, and the canned reply it sends (the contract with the prompt layer).
public enum Gate: CaseIterable, Hashable, Sendable {
    case feelsRight, writeRequirements, planIt, buildIt, shipIt

    public var text: String {
        switch self {
        case .feelsRight: "Feels right. That's the behavior I want."
        case .writeRequirements: "Write the requirements from what we confirmed."
        case .planIt: "Requirements look good. Plan it."
        case .buildIt: "Plan approved. Build it."
        case .shipIt: "Ship it."
        }
    }
}

public extension Phase {
    var next: Phase? { Phase.allCases.firstIndex(of: self).flatMap { Phase.allCases.indices.contains($0 + 1) ? Phase.allCases[$0 + 1] : nil } }
}

public enum Workflow {
    /// The gate to show, and whether it can be pressed. Nil: no workflow, Ship, or Claude has not stopped at a gate.
    public static func gate(phase: Phase?, ready: Bool?, confirmed: Bool?, state: SessionState) -> (gate: Gate, enabled: Bool)? {
        guard let phase, phase != .ship else { return nil }
        if phase == .build {
            if state == .working { return (.shipIt, false) }
            return ready == true ? (.shipIt, true) : nil
        }
        guard ready == true else { return nil }
        switch phase {
        case .proto: return (confirmed == true ? .writeRequirements : .feelsRight, true)
        case .spec: return (.planIt, true)
        default: return (.buildIt, true)
        }
    }

    /// A gate sends through the ACP session; solo and terminal sessions are read-only (a click would start a second Claude).
    public static func canSend(state: SessionState) -> Bool {
        switch state {
        case .starting, .working, .turn, .needs, .ended: true
        case .solo, .none, .other: false
        }
    }

    /// The defeat slider unlocks at Ship, and for tickets without a workflow.
    public static func defeatUnlocked(phase: Phase?) -> Bool { phase == nil || phase == .ship }

    /// A shipped boss waiting on its PR is fleeing, not defeated.
    public static func fleeing(phase: Phase?, pr: Int?) -> Bool { phase == .ship && pr != nil }

    /// Gates the lineup still has to pass: one clear each (a boss without a workflow or at Ship has none).
    public static func clears(_ phases: [Phase?]) -> Int { phases.compactMap { $0 }.compactMap { nextGate(after: $0) }.count }

    /// The next gate of each lineup boss, for the Start line; bosses without one are skipped, repeats kept once.
    public static func nextGates(_ phases: [Phase?]) -> [Gate] {
        var out: [Gate] = []
        for g in phases.compactMap({ $0 }).compactMap({ nextGate(after: $0) }) where !out.contains(g) { out.append(g) }
        return out
    }

    public static func nextGate(after p: Phase) -> Gate? {
        switch p {
        case .proto: .feelsRight
        case .spec: .planIt
        case .plan: .buildIt
        case .build: .shipIt
        case .ship: nil
        }
    }
}

/// Where a ticket's code is, as the where chip shows it.
public enum WhereState: Equatable, Sendable {
    case throwaway, ahead(Int), prOpen(Int), onMain, worktreeLeft

    public enum Tone: Sendable { case xp, warn, primary, good, danger }

    public var tone: Tone {
        switch self {
        case .throwaway: .xp
        case .ahead: .warn
        case .prOpen: .primary
        case .onMain: .good
        case .worktreeLeft: .danger
        }
    }

    /// From the daemon's `state` (`proto|unshipped|pr_open|shipped|leftover`); an unknown value reads as unshipped.
    public static func of(_ w: Where) -> WhereState {
        switch w.state {
        case "proto": .throwaway
        case "pr_open": .prOpen(w.pr?.number ?? 0)
        case "shipped": .onMain
        case "leftover": .worktreeLeft
        default: .ahead(w.ahead)
        }
    }
}
