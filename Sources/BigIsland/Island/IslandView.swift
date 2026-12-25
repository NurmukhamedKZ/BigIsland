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
        // Пятна лежат на месте всего раскрытого острова: форма их открывает, а не тянет за собой.
        .background(alignment: .top) {
            haze
                .opacity(model.isExpanded ? 1 : 0)
                .animation(.easeIn(duration: 0.15), value: model.isExpanded)
        }
        .background(.black)
        // Контент не вылезает за остров, пока тот растёт.
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous))
        // Без выреза в свёрнутом виде остров полностью невидим.
        .opacity(!model.isExpanded && !model.hasNotch ? 0 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Self.spring, value: model.isExpanded)
        .environment(\.colorScheme, .dark)
    }

    /// Фон телефона под вырезом: у камеры чистый чёрный, ниже пятна проступают постепенно.
    private var haze: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: model.notch.height)
            Haze()
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 40)
                }
                .clipped()
        }
        .frame(width: model.expandedSize.width, height: model.expandedSize.height)
    }

    private var expanded: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Spacer(minLength: model.notch.width + 20) // центр занят камерой
                ForEach(model.features, id: \.id) { feature in
                    if let status = feature.headerView() {
                        // Клик по статусу открывает вкладку этой фичи.
                        Button { select(feature) } label: { status }
                            .buttonStyle(PressStyle())
                    }
                }
                // Кнопки выхода здесь нет: выход — удержание в настройках «Фокуса» (или Force Quit).
            }
            .frame(height: model.notch.height)
            .padding(.horizontal, 24)

            model.selectedFeature?.makeView()
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            tabBar
                .frame(height: IslandModel.barHeight, alignment: .top)
        }
        .foregroundStyle(Theme.text)
    }

    /// Вкладки: капсула с сегментами, выбранный — приподнят.
    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(model.features, id: \.id) { feature in
                let selected = feature.id == model.selectedFeature?.id
                Button { select(feature) } label: {
                    Label(feature.title, systemImage: feature.icon)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.text : Theme.muted)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Capsule().fill(selected ? Theme.press : .clear))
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
