import ADHDevCore
import AppKit
import SwiftUI

/// The language server's keys.
@MainActor
extension EditorKeys {
    func bindIntel(_ model: WorkbenchModel) {
        let intel = model.intel
        bind("]d", "next problem", hint: .init("]d [d", "problems", order: 65)) { [weak intel] tv in intel?.jumpDiagnostic(forward: true, in: tv) }
        bind("[d", "previous problem") { [weak intel] tv in intel?.jumpDiagnostic(forward: false, in: tv) }
    }
}
