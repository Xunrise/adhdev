import ADHDevCore

/// ␣w then a, g, p or y picks what the editor shows of a wishlang file; the key of the view you are in goes back to all code.
/// The keys exist only while the open project is a wishlang one.
@MainActor
extension EditorKeys {
    func bindWish(_ session: WishSession?) {
        let keys: [(Character, String)] = [("a", "all code"), ("g", "hide generated"), ("p", "hide prototype"), ("y", "yours only")]
        guard let session else {
            unbind("␣w")
            for (k, _) in keys { unbind("␣w\(k)") }
            return
        }
        group("␣w", "wish view")
        for (k, label) in keys { bind("␣w\(k)", label) { _ in session.view = session.view.pressed(k) } }
    }
}
