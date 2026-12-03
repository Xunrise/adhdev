import DashCore
import SwiftUI

/// One board project; `flat` when the account has no other project and the account and the project read as one.
struct ProjectScreen: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let account: String
    let project: String
    let flat: Bool

    private var acc: Account? { store.board?.accounts.first { $0.name == account } }
    private var proj: Project? { acc?.projects.first { $0.name == project } }

    var body: some View {
        if let a = acc, let p = proj {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !flat {
                        Button(a.title) { nav.go(.client(a.name)) }.buttonStyle(.plain).font(skin.font(.label, 11, .heavy)).foregroundColor(skin.account(a.color))
                    }
                    Text(flat ? a.title : p.name).font(skin.font(.numeral, 24, .black))
                    ForEach(p.items) { ItemRow(entry: Entry(item: $0, account: a.name, project: p.name), showWhere: false) }
                }
                .padding(20)
            }
        }
    }
}
