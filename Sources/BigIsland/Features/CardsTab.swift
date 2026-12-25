import SwiftUI

/// Вкладка из нескольких фич, каждая в своей карточке. `.horizontal` — группы это колонки, `.vertical` — ряды.
/// Последняя карточка колонки (последний ряд) занимает оставшуюся высоту, остальные — по содержимому.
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
                HStack(spacing: 8) {
                    ForEach(groups.indices, id: \.self) { column in
                        VStack(spacing: 8) {
                            ForEach(groups[column].indices, id: \.self) { row in
                                Self.card(groups[column][row])
                                    .fixedSize(horizontal: false, vertical: row < groups[column].count - 1)
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(groups.indices, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(groups[row].indices, id: \.self) { Self.card(groups[row][$0]) }
                        }
                        .fixedSize(horizontal: false, vertical: row < groups.count - 1)
                    }
                }
            }
        })
    }

    private static func card(_ feature: any IslandFeature) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(feature.title, systemImage: feature.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.faint)
            feature.makeView()
        }
        .card()
    }
}
