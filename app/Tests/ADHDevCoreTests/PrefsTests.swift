import Foundation
import Testing
@testable import ADHDevCore

private func suite() -> UserDefaults {
    let name = "PrefsTests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

struct SoundGainTests {
    typealias L = Prefs.Level

    @Test func isTheProductOfMasterGroupAndSound() {
        #expect(Prefs.gain(master: L(), group: L(), sound: L()) == 1)
        #expect(Prefs.gain(master: L(vol: 0.5), group: L(vol: 0.5), sound: L(vol: 1.5)) == 0.375)
    }

    @Test func isZeroWhenAnyLevelIsOff() {
        #expect(Prefs.gain(master: L(on: false), group: L(), sound: L()) == 0)
        #expect(Prefs.gain(master: L(), group: L(on: false, vol: 0.5), sound: L()) == 0)
        #expect(Prefs.gain(master: L(), group: L(), sound: L(on: false, vol: 1.5)) == 0)
    }

    @Test func readsTheStoredLevelsAndDefaultsToFullVolume() {
        let d = suite()
        #expect(Prefs.gain(.hover, in: d) == 1)
        d.set(0.5, forKey: Prefs.volKey(SoundGroup.interface.key))
        d.set(0.5, forKey: Prefs.volKey(SoundID.hover.key))
        #expect(Prefs.gain(.hover, in: d) == 0.25)
        #expect(Prefs.gain(.press, in: d) == 0.5)
        d.set(false, forKey: Prefs.onKey(Prefs.masterKey))
        #expect(Prefs.gain(.hover, in: d) == 0)
    }

    @Test func everySoundBelongsToAGroup() {
        #expect(SoundID.allCases.count == 24)
        for g in SoundGroup.allCases { #expect(SoundID.allCases.contains { $0.group == g }) }
    }
}

struct PrefsTests {
    @Test func keysAreUniqueAndEveryOneHasADefault() {
        #expect(Set(Prefs.keys).count == Prefs.keys.count)
        #expect(Set(Prefs.defaults.keys) == Set(Prefs.keys))
        for id in SoundID.allCases {
            #expect(Prefs.defaults[Prefs.onKey(id.key)] as? Bool == true)
            #expect(Prefs.defaults[Prefs.volKey(id.key)] as? Double == 1)
        }
    }

    @Test func defaultsKeepTheTunedBehaviour() {
        let d = Prefs.defaults
        #expect(d[Prefs.Key.focusLength] as? Int == Tuning.Focus.initial)
        #expect(d[Prefs.Key.typeRate] as? Double == Tuning.Battle.revealRate)
        #expect(d[Prefs.Key.undoSeconds] as? Double == Tuning.Feedback.undoToast)
        #expect(d[Prefs.Key.logSize] as? Double == Tuning.Battle.logSizeDefault)
        #expect(Prefs.presets(d[Prefs.Key.presets] as? String ?? "") == Tuning.Focus.presets)
    }

    @Test func resetRestoresARegisteredDefault() {
        let d = suite()
        d.register(defaults: Prefs.defaults)
        d.set(false, forKey: Prefs.Key.haptics)
        d.set(0.3, forKey: Prefs.Key.shake)
        Prefs.reset(.motion, in: d)
        #expect(d.bool(forKey: Prefs.Key.haptics) && d.double(forKey: Prefs.Key.shake) == 1)
    }

    @Test func presetsFallBackUnlessThereAreThreeNumbers() {
        #expect(Prefs.presets("10, 30,60") == [10, 30, 60])
        #expect(Prefs.presets("1,30,500") == [5, 30, 120])
        #expect(Prefs.presets("10,30") == Tuning.Focus.presets)
        #expect(Prefs.presets("a,b,c") == Tuning.Focus.presets)
    }
}

struct SkinPrefTests {
    @Test func defaultsToNeonAndKeepsTheStoredSkin() {
        let d = suite()
        d.register(defaults: Prefs.defaults)
        #expect(Prefs.skin(in: d) == .neon)
        d.set(SkinID.cozy.rawValue, forKey: Prefs.Key.skin)
        #expect(Prefs.skin(in: d) == .cozy)
        Prefs.reset(.appearance, in: d)
        #expect(Prefs.skin(in: d) == .neon)
    }

    @Test func anUnknownStoredValueFallsBackToNeon() {
        let d = suite()
        d.set("sepia", forKey: Prefs.Key.skin)
        #expect(Prefs.skin(in: d) == .neon)
    }
}

struct PrefsMigrationTests {
    @Test func copiesOldKeysWithoutOverwriting() {
        let d = UserDefaults(suiteName: "adhdev.test.migrate")!
        d.removePersistentDomain(forName: "adhdev.test.migrate")
        d.set("new", forKey: "a")
        Prefs.migrate(from: ["a": "old", "b": 2], into: d)
        #expect(d.string(forKey: "a") == "new" && d.integer(forKey: "b") == 2)
        Prefs.migrate(from: nil, into: d)
        #expect("cockpit:X-1".ticketKey == "X-1" && "adhd:X-1".ticketKey == "X-1" && "src:1".ticketKey == nil)
    }
}
