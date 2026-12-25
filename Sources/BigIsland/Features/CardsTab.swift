import SwiftUI

/// Вкладка из нескольких фич, каждая в своей карточке. `.horizontal` — группы это колонки, `.vertical` — ряды.
/// Карточки по содержимому, пустое место остаётся фоном; в ряду они одной высоты.
@MainActor
final class CardsTab: IslandFeature {
    let id: String
    let title: String
    let icon: String
    private let axis: Axis
    private let groups: [[any IslandFeature]]

    init(id: String, title: String, icon: String, _ axis: Axis, _ groups: [[any IslandFeature]]) {
        self.id = id
        self.title = title
        self.icon = icon
        self.axis = axis
        self.groups = groups
    }

    func start() { groups.joined().forEach { $0.start() } }
    func stop() { groups.joined().forEach { $0.stop() } }

    func makeView() -> AnyView {
        // Локальные копии: замыканиям SwiftUI не нужен self.
        let axis = axis, groups = groups
        return AnyView(Group {
            if axis == .horizontal {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(groups.indices, id: \.self) { column in
                        VStack(spacing: 8) {
                            ForEach(groups[column].indices, id: \.self) { Self.card(groups[column][$0]) }
                        }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(groups.indices, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(groups[row].indices, id: \.self) { Self.card(groups[row][$0], fill: true) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top))
    }

    private static func card(_ feature: any IslandFeature, fill: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(feature.title).font(.system(size: 15))
            feature.makeView()
        }
        .card(padding: 12, fill: fill)
    }
}
