import SwiftUI

struct IslandView: View {
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.8)

    @ObservedObject var model: IslandModel

    var body: some View {
        let size = model.size
        let radius: CGFloat = model.isExpanded ? 28 : 8
        ZStack(alignment: .top) {
            if model.isExpanded {
                expanded
                    // Фиксированный размер: при изменении формы контент не перестраивается, а только масштабируется.
                    .frame(width: model.expandedSize.width, height: model.expandedSize.height)
                    // Появляется из камеры и уезжает в неё — быстрее формы, чтобы не отставать.
                    .transition(.scale(scale: 0.3, anchor: .top).combined(with: .opacity)
                        .animation(.easeIn(duration: 0.15)))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(.black)
        // Контент не вылезает за остров, пока тот растёт.
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous))
        // Без выреза в свёрнутом виде остров полностью невидим.
        .opacity(!model.isExpanded && !model.hasNotch ? 0 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Self.spring, value: model.isExpanded)
        .environment(\.colorScheme, .dark)
    }

    private var expanded: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Spacer(minLength: model.notch.width + 20) // центр занят камерой
                ForEach(model.features, id: \.id) { feature in
                    if let status = feature.headerView() {
                        // Клик по статусу открывает вкладку этой фичи.
                        Button { select(feature) } label: { status.id(model.flashToken) }
                            .buttonStyle(PressStyle())
                            .animation(.easeOut(duration: 0.25), value: model.flashToken)
                    }
                }
                // Кнопки выхода здесь нет: выход — удержание в настройках «Фокуса» (или Force Quit).
            }
            .frame(height: model.notch.height)
            .padding(.horizontal, 16)

            model.selectedFeature?.makeView()
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            tabBar
                .frame(height: IslandModel.barHeight, alignment: .top)
        }
        .foregroundStyle(Theme.text)
    }

    /// Вкладки «пузырём» внизу острова.
    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(model.features, id: \.id) { feature in
                let selected = feature.id == model.selectedFeature?.id
                Button { select(feature) } label: {
                    Label(feature.title, systemImage: feature.icon)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .tracking(-0.12)
                        .foregroundStyle(selected ? Theme.onAccent : Theme.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(Capsule().fill(selected ? Theme.accent : .clear))
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .surface(Capsule())
    }

    private func select(_ feature: any IslandFeature) {
        withAnimation(.easeOut(duration: 0.15)) { model.selectedFeatureID = feature.id }
    }
}
