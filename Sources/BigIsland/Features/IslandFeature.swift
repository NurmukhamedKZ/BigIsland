import AppKit
import SwiftUI

/// Фича острова: вкладка или карточка внутри `CardsTab`.
@MainActor
protocol IslandFeature: AnyObject {
    var id: String { get }
    var title: String { get }
    /// SF Symbol
    var icon: String { get }
    func start()
    func stop()
    func makeView() -> AnyView
    /// Компактный статус в шапке острова (справа от камеры), виден на любой вкладке.
    func headerView() -> AnyView?
}

extension IslandFeature {
    func headerView() -> AnyView? { nil }
}
