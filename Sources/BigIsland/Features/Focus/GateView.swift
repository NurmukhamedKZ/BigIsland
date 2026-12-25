import SwiftUI

/// Разговор с Gatekeeper вместо обычного экрана Фокуса.
/// Поле появляется только по клику: до него остров не забирает клавиатуру у другого окна.
struct GateView: View {
    @ObservedObject var feature: FocusFeature
    @State private var typing = false
    @FocusState private var focused: Bool

    var body: some View {
        if let chat = feature.chat {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button(action: feature.dismissChat) {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .padding(6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Закрыть разговор")
                    Text(chat.name)
                        .font(.system(size: 17, weight: .semibold)).tracking(-0.374)
                    Spacer(minLength: 0)
                    Text("Gatekeeper")
                        .font(.system(size: 11, weight: .semibold)).tracking(-0.12)
                        .foregroundStyle(Theme.faint)
                }
                messages(chat)
                footer(chat)
            }
            .foregroundStyle(Theme.text)
            // Новый разговор снова ждёт клика в поле.
            .onChange(of: chat.id) { typing = false }
            // Прочитанный Pass или Hold не должен встречать при следующем наведении.
            .onDisappear { if chat.state == .passed || chat.state == .held { feature.dismissChat() } }
        }
    }

    private func messages(_ chat: GateChat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(chat.messages.indices, id: \.self) { i in
                        bubble(chat.messages[i].content, user: chat.messages[i].role == "user").id(i)
                    }
                }
            }
            .scrollIndicators(.never)
            .onAppear { scroll.scrollTo(chat.messages.count - 1, anchor: .bottom) }
            .onChange(of: chat.messages.count) { _, count in scroll.scrollTo(count - 1, anchor: .bottom) }
        }
    }

    private func bubble(_ text: String, user: Bool) -> some View {
        Text(text)
            .font(.system(size: 13)).tracking(-0.12)
            .foregroundStyle(user ? Theme.onAccent : Theme.text)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(user ? Theme.accent : Theme.line))
            .fixedSize(horizontal: false, vertical: true)
            .padding(user ? .leading : .trailing, 80)
            .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }

    @ViewBuilder
    private func footer(_ chat: GateChat) -> some View {
        let now = feature.tickNow
        switch chat.state {
        case .talking, .sending:
            field(sending: chat.state == .sending)
        case .passed:
            let left = feature.passes[chat.target]?.timeIntervalSince(now) ?? 0
            verdict("checkmark.circle.fill", "Pass", "\(chat.name) открыт ещё \(countdown(left))", passed: true)
        case .held:
            let left = feature.holds[chat.target]?.timeIntervalSince(now) ?? 0
            verdict("lock.fill", "Hold", "\(chat.name) закрыт ещё \(countdown(left))", passed: false)
        case .failed:
            let wait = feature.cooldownUntil?.timeIntervalSince(now) ?? 0
            HStack(spacing: 8) {
                Text("Сервер не отвечает")
                    .font(.system(size: 12, weight: .semibold)).tracking(-0.12)
                    .foregroundStyle(Theme.muted)
                    .fixedSize()
                PillButton(title: "Повторить", icon: "arrow.clockwise", primary: false, action: feature.retrySend)
                    .fixedSize()
                HoldButton(
                    title: wait > 0.5
                        ? "Удержание через \(countdown(wait))"
                        : "Удерживай \(Int(feature.settings.overrideHoldSec)) с · открыть на \(Int(feature.settings.overridePassSec)) с",
                    icon: "hand.tap",
                    holdSeconds: feature.settings.overrideHoldSec,
                    enabled: feature.canOverride(now: now)
                ) {
                    feature.grantFallbackPassFromUI()
                }
            }
        }
    }

    private func verdict(_ icon: String, _ word: String, _ detail: String, passed: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 13))
            Text(word).font(.system(size: 14, weight: .semibold)).tracking(-0.224)
            Text(detail).font(.system(size: 13)).tracking(-0.12).monospacedDigit()
        }
        .foregroundStyle(passed ? Theme.onAccent : Theme.text)
        .frame(maxWidth: .infinity, minHeight: 32)
        .background(Capsule().fill(passed ? Theme.accent : Theme.line))
        .overlay(Capsule().strokeBorder(passed ? .clear : Theme.press, lineWidth: 1))
    }

    private func field(sending: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if typing {
                    TextField("Ответ", text: $feature.draft)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Capsule().fill(Theme.line))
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
                            .foregroundStyle(Theme.faint)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .background(Capsule().fill(Theme.line))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .font(.system(size: 13)).tracking(-0.12)
            if sending {
                Text("Думает…")
                    .font(.system(size: 12)).tracking(-0.12)
                    .foregroundStyle(Theme.faint)
            } else {
                Button(action: feature.send) {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Theme.accent))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Отправить")
            }
        }
    }
}
