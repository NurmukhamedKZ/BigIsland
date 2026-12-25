import SwiftUI

/// Разговор с Gatekeeper вместо обычного экрана Фокуса — как Check In на телефоне: крупные реплики без пузыря,
/// свои в тёмном пузыре, Pass и Hold — в арке (на широком острове она стоит справа, а не под разговором).
/// После блокировки поле появляется только по клику: до него остров не забирает клавиатуру у другого окна.
struct GateView: View {
    @ObservedObject var feature: FocusFeature
    /// Открыт кнопкой «Спросить»: поле показываем сразу.
    var typeNow = false
    @State private var typing = false
    @FocusState private var focused: Bool

    var body: some View {
        if let chat = feature.chat {
            VStack(spacing: 8) {
                PanelBar(title: "\(chat.name) · Gatekeeper", closeLabel: "Закрыть разговор", close: feature.dismissChat)
                HStack(alignment: .bottom, spacing: 24) {
                    VStack(spacing: 8) {
                        messages(chat)
                        footer(chat)
                    }
                    .frame(maxWidth: 440)
                    verdict(chat)
                }
                .frame(maxWidth: .infinity)
            }
            .foregroundStyle(Theme.text)
            .onAppear { typing = typeNow }
            // Новый разговор снова ждёт клика в поле.
            .onChange(of: chat.id) { typing = false }
        }
    }

    private func messages(_ chat: GateChat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(chat.messages.indices, id: \.self) { i in
                        message(chat.messages[i].content, user: chat.messages[i].role == "user").id(i)
                    }
                    if chat.state == .sending {
                        ProgressView().controlSize(.small).tint(Theme.muted)
                            .accessibilityLabel("Жду ответа")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .onAppear { scroll.scrollTo(chat.messages.count - 1, anchor: .bottom) }
            .onChange(of: chat.messages.count) { _, count in scroll.scrollTo(count - 1, anchor: .bottom) }
        }
    }

    @ViewBuilder
    private func message(_ text: String, user: Bool) -> some View {
        if user {
            Text(text).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true).userBubble()
        } else {
            Text(text)
                .font(.system(size: 19, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .leading)
        }
    }

    @ViewBuilder
    private func footer(_ chat: GateChat) -> some View {
        switch chat.state {
        case .talking, .sending:
            field(sending: chat.state == .sending)
        case .passed, .held:
            EmptyView()
        case .failed:
            let wait = feature.cooldownUntil?.timeIntervalSince(feature.tickNow) ?? 0
            VStack(alignment: .leading, spacing: 8) {
                Text("Сервер не отвечает").caption()
                // В одну строку: в столбик разговору не остаётся места.
                HStack(spacing: 8) {
                    Button("Повторить", action: feature.retrySend)
                        .buttonStyle(PrimaryButtonStyle(height: 36, wide: false))
                    HoldButton(
                        title: wait > 0.5
                            ? "Удержание через \(countdown(wait))"
                            : "Удерживай \(Int(feature.settings.overrideHoldSec)) с · открыть на \(Int(feature.settings.overridePassSec)) с",
                        holdSeconds: feature.settings.overrideHoldSec,
                        enabled: feature.canOverride(now: feature.tickNow)
                    ) {
                        _ = feature.grantFallbackPass(now: Date())
                    }
                }
            }
            .card(padding: 12)
        }
    }

    /// Арка Pass или Hold с отсчётом; пока идёт разговор, её нет.
    @ViewBuilder
    private func verdict(_ chat: GateChat) -> some View {
        if chat.state == .passed || chat.state == .held {
            let passed = chat.state == .passed
            let until = (passed ? feature.passes : feature.holds)[chat.target]
            // Телефон: радиус 160 при ширине 342, здесь та же пропорция на 240.
            let arch = UnevenRoundedRectangle(topLeadingRadius: 112, bottomLeadingRadius: 22,
                                              bottomTrailingRadius: 22, topTrailingRadius: 112)
            VStack(spacing: 4) {
                Text(countdown(until?.timeIntervalSince(feature.tickNow) ?? 0))
                    .bigDigits(52)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text("\(passed ? "Pass · открыт" : "Hold · закрыт")\(until.map { " до \($0.formatted(date: .omitted, time: .shortened))" } ?? "")")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .padding(.bottom, 8)
                if passed {
                    Button("Готово", action: feature.dismissChat).buttonStyle(PrimaryButtonStyle())
                } else {
                    Button("Закрыть", action: feature.dismissChat).buttonStyle(QuietButtonStyle())
                }
            }
            .padding(.top, 28)
            .padding([.horizontal, .bottom], 12)
            .frame(width: 240)
            .background(LinearGradient(stops: [.init(color: Theme.doorTop, location: 0), .init(color: Theme.surface, location: 0.75)],
                                       startPoint: .top, endPoint: .bottom), in: arch)
            .overlay { arch.strokeBorder(Theme.press) }
        }
    }

    private func field(sending: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if typing {
                    TextField("Ответ", text: $feature.draft, prompt: Text("Ответ").foregroundStyle(Theme.muted))
                        .textFieldStyle(.plain)
                        .inputCapsule()
                        .focused($focused)
                        .onSubmit {
                            feature.send()
                            focused = true // Enter снимает фокус, а разговор может продолжиться
                        }
                        .onAppear { focused = true }
                } else {
                    Button {
                        NSApp.currentEvent?.window?.makeKey() // иначе клавиатура не дойдёт до панели
                        typing = true
                    } label: {
                        Text(feature.draft.isEmpty ? "Нажми, чтобы ответить" : feature.draft)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .inputCapsule()
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .font(.system(size: 15))
            Button(action: feature.send) { Image(systemName: "arrow.up") }
                .buttonStyle(RoundButtonStyle())
                .disabled(sending || feature.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Отправить")
        }
    }
}

/// Верхняя строка разговора и выбора, как в Check In: круглый крестик, подпись по центру.
struct PanelBar: View {
    let title: String
    let closeLabel: String
    let close: () -> Void

    var body: some View {
        HStack {
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(RoundButtonStyle())
                .accessibilityLabel(closeLabel)
            Spacer()
            Text(title).caption().lineLimit(1)
            Spacer()
            Color.clear.frame(width: 32, height: 32)
        }
    }
}
