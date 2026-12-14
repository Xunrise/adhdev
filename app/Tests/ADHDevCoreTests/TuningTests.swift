import Testing
@testable import ADHDevCore

/// Snapshot of the tuned values. If this fails, a feel-defining number changed.
struct TuningTests {
    @Test func check() {
        typealias T = Tuning.Check
        #expect([T.size, T.slot, T.pop, T.hoverScale] == [24, 196, 1.3, 1.08])
        #expect([T.stroke, T.sparkDistance, T.burst] == [0.16, 30, 0.45])
    }

    @Test func hold() {
        typealias T = Tuning.Hold
        #expect([T.width, T.height] == [160, 34])
        #expect([T.duration, T.firstStep, T.lastStep] == [0.8, 0.13, 0.04])
        #expect([T.tremble, T.trembleInterval, T.squeeze, T.pop] == [3, 0.03, 0.06, 1.12])
        #expect([T.grindGainBase, T.grindGainSlope, T.grindFreqBase, T.grindFreqSlope] == [0.35, 0.65, 38, 70])
        #expect([T.nopeAbove, T.drainResponse, T.drainDamping, T.burst] == [0.08, 0.4, 0.7, 0.55])
    }

    @Test func juice() {
        typealias T = Tuning.Juice
        #expect([T.hoverResponse, T.hoverDamping, T.hoverLift] == [0.22, 0.5, 1.03])
        #expect([T.pressResponse, T.pressDamping, T.pressScale] == [0.16, 0.45, 0.95])
        #expect([T.chargeCompletion, T.afterglow, T.afterglowPop, T.clickSlop, T.rippleDuration] == [0.07, 0.35, 0.09, 6, 0.55])
        #expect(T.sparks == 14)
        #expect([T.selectionResponse, T.selectionDamping] == [0.22, 0.75])
        #expect([T.screenResponse, T.screenDamping, T.barFill, T.barDrain, T.barNavigationDelay] == [0.38, 0.8, 0.4, 0.15, 0.09])
        #expect(T.barFillSteps == 8)
    }

    @Test func vim() {
        #expect(Tuning.Vim.pageOverlap == 2)
    }

    @Test func focus() {
        typealias T = Tuning.Focus
        #expect(T.presets == [15, 25, 50] && T.initial == 25)
        #expect([T.step, T.minimum, T.maximum] == [5, 5, 120])
        #expect([T.warnBelow, T.breakOfferWindow] == [60, 1800])
    }

    @Test func feedbackAndPolling() {
        #expect(Tuning.Feedback.undoToast == 8)
        #expect(Tuning.Feedback.levelUpBanner == 2.2)
        #expect([Tuning.Feedback.swipeDistance, Tuning.Feedback.swipeDominance] == [140, 2])
        #expect(Tuning.Feedback.tickLastSeconds == 10)
        #expect([Tuning.Mana.red, Tuning.Mana.amber] == [0.15, 0.30])
        #expect([Tuning.Poll.board, Tuning.Poll.clock] == [2, 1])
    }

    @Test func battle() {
        typealias T = Tuning.Battle
        #expect([T.revealRate, T.flight, T.letterGap, T.orbFlight] == [55, 0.5, 0.035, 0.35])
        #expect([T.miniCrabFPS, T.starfieldFPS, T.pickRadius, T.toastSeconds] == [5, 15, 90, 5])
        #expect([T.logSizeMin, T.logSizeMax, T.logSizeDefault] == [8, 18, 10] && T.poppingLetters == 160)
        #expect(Tuning.Poll.fights == 1)
        #expect(T.codeFoldLines == 7)
    }

    @Test func stage() {
        typealias T = Tuning.Stage
        #expect([T.stripMaxWidth, T.footprintWidth, T.footprintHeight, T.margin] == [220, 130, 140, 8])
        #expect([T.swayX, T.swayY, T.swayPeriod] == [18, 10, 6])
        #expect(T.shipReserve == 56)
    }

    @Test func round() {
        typealias T = Tuning.Round
        #expect([T.wordsPerMinute, T.readInputWindow, T.prepInputWindow, T.readBatch] == [230, 10, 20, 5])
        #expect(T.prepMinuteCap == 10 && T.meterMax == 2.2 && T.meterTicks == [0.5, 1.0, 1.6] && T.meterWidth == 120)
        #expect([T.xpPerMinute, T.bountyClaude, T.bountySolo, T.objectivesBonus, T.sweepPerBoss] == [2, 40, 25, 1.25, 0.25])
        #expect([T.countDuration, T.countStagger] == [0.5, 0.3])
    }

    @Test func manage() {
        typealias T = Tuning.Manage
        #expect([T.response, T.damping, T.openScale, T.closeScale, T.enterOffset] == [0.45, 0.78, 0.94, 0.97, 18])
        #expect([T.columnDelay, T.stagger, T.columnRise, T.backdropFade, T.closeDuration] == [0.08, 0.06, 14, 0.2, 0.16])
        #expect([T.glowRise, T.glowFade, T.glowRadius, T.width] == [0.2, 0.7, 16, 1040])
    }

    @Test func look() {
        typealias T = Tuning.Look
        #expect([T.topbarH, T.hintbarH, T.roleBandH, T.codeLineH] == [38, 28, 3, 20])
        #expect([T.gutterW, T.editorW, T.fileTreeW, T.minimapW] == [66, 760, 250, 176])
    }

    @Test func marks() {
        typealias T = Tuning.Marks
        #expect(T.linesDelay == 0.4)
        #expect([T.changeBarX, T.changeBarW, T.caretTextW, T.tickW, T.deletedTickW] == [57, 3, 380, 4, 6])
        #expect([T.whoX, T.whoW, T.youOpacity, T.claudeTint] == [18, 2, 0.7, 0.07])
        #expect(T.whoX + T.whoW <= T.changeBarX, "the stripe sits left of the change bar")
        #expect(T.changeBarX + T.changeBarW < Tuning.Look.gutterW, "the bar sits inside the gutter, left of the code")
    }

    @Test func veil() {
        typealias T = Tuning.Veil
        #expect([T.blurRadius, T.opacity] == [3.5, 0.42] && T.shortBlock == 3)
        #expect([T.cardBarWidth, T.cardFontSize, T.cardInset, T.cardTrail, T.cardCover, T.cardRadius] == [2, 12.5, 4, 16, 0.94, 3])
        #expect([T.eyeSize, T.eyeBlurred, T.pillFontSize, T.pillTrail] == [9, 0.8, 11.5, 16])
    }

    @Test func shell() {
        typealias T = Tuning.Shell
        #expect(T.switcherLimit == 6)
        #expect([T.switcherTile, T.switcherTileSelected, T.switcherGap, T.switcherPad, T.switcherMargin] == [290, 320, 10, 18, 24])
        #expect(T.repoRows == 10)
    }

    @Test func tree() {
        typealias T = Tuning.Tree
        #expect([T.reviewWidth, T.rowHeight, T.indent, T.stepWidth] == [216, 22, 12, 12])
        #expect(T.pathSteps == 14)
        #expect(T.filterLimit == 200)
    }

    @Test func intel() {
        typealias T = Tuning.Intel
        #expect(T.messageLimit == 120)
        #expect(T.listW == 340)
        #expect(Tuning.Vim.leaderTimeout == 1)
        #expect([T.typingDelay, T.popupW, T.popupGap] == [0.12, 460, 2] && T.popupRows == 8)
        #expect(T.actionsDelay == 0.5 && T.typingDelay < T.actionsDelay, "the completion comes back before the lightbulb")
        #expect(T.symbolDelay == 0.15 && T.listRows == 30)
        #expect([T.hintsDelay, T.hintFontSize, T.hintPad] == [0.3, 11, 3])
        #expect(T.typingDelay < T.hintsDelay && T.hintsDelay < T.actionsDelay, "what typing fires comes back first")
    }

    @Test func spots() {
        typealias T = Tuning.Spots
        #expect([T.pins, T.recent, T.dots, T.previewLines] == [4, 12, 4, 12] && T.hudDelay == 0.18)
    }

    @Test func lanes() {
        typealias T = Tuning.Lanes
        #expect(T.followDelay == 0.4 && T.hops == 2 && T.callersPerHop == 12)
        #expect([T.previewAround, T.previewLines, T.contextLines, T.contextAround] == [1, 4, 40, 12])
        #expect([T.columnW, T.dimmed] == [380, 0.55])
    }
}
