import Testing
@testable import DashCore

/// Snapshot of the tuned values. If this fails, a feel-defining number changed.
struct TuningTests {
    @Test func slider() {
        typealias T = Tuning.Slider
        #expect([T.width, T.knob, T.travel] == [196, 34, 158])
        #expect(T.travel == T.width - T.knob - 4)
        #expect([T.stick, T.stickFriction, T.resistance] == [45, 0.06, 0.35])
        #expect([T.knobResponse, T.knobDamping, T.commitAt] == [0.42, 0.92, 0.9])
        #expect(T.detents == 8)
        #expect([T.grindGainBase, T.grindGainSlope, T.grindFreqBase, T.grindFreqSlope] == [0.35, 0.65, 38, 70])
        #expect(T.nopeAbove == 0.08)
        #expect([T.returnResponse, T.returnDamping, T.lockResponse, T.lockDamping, T.completeDelay] == [0.5, 0.72, 0.26, 0.5, 0.12])
    }

    @Test func juice() {
        typealias T = Tuning.Juice
        #expect([T.hoverResponse, T.hoverDamping, T.hoverLift] == [0.22, 0.5, 1.03])
        #expect([T.pressResponse, T.pressDamping, T.pressScale] == [0.16, 0.45, 0.95])
        #expect([T.chargeCompletion, T.actionDelay, T.clickSlop, T.rippleDuration] == [0.07, 0.16, 6, 0.55])
        #expect(T.sparks == 14)
        #expect([T.screenResponse, T.screenDamping, T.barFill, T.barNavigationDelay] == [0.38, 0.8, 0.2, 0.09])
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
        #expect([T.windowWidthFraction, T.windowHeightFraction, T.windowMinWidth, T.windowMinHeight] == [0.4, 0.24, 140, 70])
        #expect([T.windowTop, T.windowGap, T.shipReserve] == [16, 12, 56])
        #expect([T.lampWidth, T.lampTop] == [36, 26])
    }

    @Test func round() {
        typealias T = Tuning.Round
        #expect([T.wordsPerMinute, T.readInputWindow, T.prepInputWindow, T.readBatch] == [230, 10, 20, 5])
        #expect(T.prepMinuteCap == 10 && T.meterMax == 2.2 && T.meterTicks == [0.5, 1.0, 1.6] && T.meterWidth == 120)
        #expect([T.xpPerMinute, T.bountyClaude, T.bountySolo, T.objectivesBonus, T.sweepPerBoss] == [2, 40, 25, 1.25, 0.25])
        #expect([T.countDuration, T.countStagger] == [0.5, 0.3])
    }

    @Test func cozy() {
        typealias T = Tuning.Cozy
        #expect([T.revealRate, T.flight, T.letterGap] == [40, 1.2, 0.06])
        #expect([T.hoverResponse, T.hoverDamping, T.hoverLift, T.pressScale] == [0.4, 0.9, 1.01, 0.98])
        #expect([T.pressDamping, T.popLift, T.popDamping] == [0.85, 0.01, 0.85])
        #expect(T.needsRepeat == 45 && [T.twitchEvery, T.twitchLength, T.earTurnHold] == [3, 0.35, 1])
        #expect(T.hearts == 3 && [T.tuckDuration, T.lampFade] == [1.2, 8])
    }

    @Test func manage() {
        typealias T = Tuning.Manage
        #expect([T.response, T.damping, T.openScale, T.closeScale, T.enterOffset] == [0.45, 0.78, 0.94, 0.97, 18])
        #expect([T.columnDelay, T.stagger, T.columnRise, T.backdropFade, T.closeDuration] == [0.08, 0.06, 14, 0.2, 0.16])
        #expect([T.glowRise, T.glowFade, T.glowRadius, T.width] == [0.2, 0.7, 16, 1040])
        #expect([Tuning.Cozy.manageResponse, Tuning.Cozy.manageDamping, Tuning.Cozy.manageStagger] == [0.75, 1, 0.1])
    }
}
