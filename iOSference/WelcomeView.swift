import SwiftUI

/// The opening screen. The logo appears first, then moves up to make room for the models.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var logoShown = false
    @State private var wordsShown = false
    @State private var selected = ModelInfo.all.first { $0.id == UserDefaults.standard.string(forKey: "model") } ?? ModelInfo.all[0]

    private var choosing: Bool { app.stage == .models }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Image(.logo)
                .resizable().scaledToFit()
                .frame(width: choosing ? 92 : 208)
                .scaleEffect(logoShown ? 1 : 0.92)
                .opacity(logoShown ? 1 : 0)
                .accessibilityLabel("iOSference")
            if choosing {
                chooser.transition(.opacity.combined(with: .offset(y: 40)))
            } else {
                tagline.transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if choosing { continueButton.transition(.opacity.combined(with: .offset(y: 40))) }
        }
        .background(Color(.systemBackground))
        .contentShape(.rect)
        .onTapGesture { showModels() }
        .task { await playOpening() }
    }

    private var tagline: some View {
        VStack(spacing: 6) {
            Text("Complete Privacy & Security")
                .font(.title3.weight(.semibold))
            Text("Built by Aditya Guha")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 34)
        .opacity(wordsShown ? 1 : 0)
        .offset(y: wordsShown ? 0 : 10)
    }

    private var chooser: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text("Choose Your Model").font(.title.bold())
                Text("It runs entirely on your iPhone.\nYour chats never leave it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 28)
            .padding(.bottom, 16)
            ForEach(ModelInfo.all) { model in
                ModelCard(model: model, state: app.models.state(model.weights.id), seesImages: app.models.state(model.vision.id) == .ready, isSelected: model == selected) { selected = model }
                    .contextMenu {
                        if app.models.state(model.weights.id) == .ready {
                            Button("Remove from iPhone", systemImage: "trash", role: .destructive) { Task { await app.remove(model) } }
                        }
                    }
            }
        }
        .padding(.horizontal, 20)
        .sensoryFeedback(.selection, trigger: selected)
    }

    @ViewBuilder private var continueButton: some View {
        let state = app.models.state(selected.weights.id)
        VStack(spacing: 10) {
            switch state {
            case .downloading:
                Button("Cancel Download") { app.models.cancel(selected.weights) }.buttonStyle(.wide(filled: false))
            case .checking:
                Button("Checking Download…") {}.buttonStyle(.wide).disabled(true)
            case .ready:
                Button { Task { await app.open(selected) } } label: {
                    if app.isLoading { ProgressView().tint(Color(.systemBackground)) } else { Text("Continue") }
                }
                .buttonStyle(.wide)
                .disabled(app.isLoading)
            case .missing, .failed:
                Button("Download · \(selected.weights.size)") { app.models.download(selected.weights) }.buttonStyle(.wide)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .animation(.smooth, value: state)
    }

    private func playOpening() async {
        guard !choosing else { logoShown = true; return }
        withAnimation(.smooth(duration: 0.9)) { logoShown = true }
        try? await Task.sleep(for: .seconds(0.45))
        withAnimation(.smooth(duration: 0.8)) { wordsShown = true }
        try? await Task.sleep(for: .seconds(2.2))
        showModels()
    }

    private func showModels() {
        guard app.stage == .splash else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .smooth(duration: 0.7)) { app.stage = .models }
    }
}

private struct ModelCard: View {
    let model: ModelInfo
    let state: ModelStore.State
    let seesImages: Bool
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(model.name).font(.headline)
                        Text(model.size).font(.headline).foregroundStyle(.secondary)
                    }
                    Text(model.summary).font(.subheadline).foregroundStyle(.secondary)
                    status.font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(18)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.primary, lineWidth: 2)
                    .opacity(isSelected ? 1 : 0)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.smooth(duration: 0.25), value: isSelected)
    }

    @ViewBuilder private var status: some View {
        switch state {
        case .ready: Label(seesImages ? "On this iPhone · Sees images" : "On this iPhone", systemImage: "checkmark")
        case .missing: Label("\(model.weights.size) download", systemImage: "arrow.down.circle")
        case .downloading(let part):
            HStack(spacing: 10) {
                ProgressView(value: part)
                Text(part, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
        case .checking: Text("Checking download…")
        case .failed(let reason): Label(reason, systemImage: "exclamationmark.triangle")
        }
    }
}

struct WideButtonStyle: ButtonStyle {
    var filled = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(filled ? Color(.systemBackground) : .primary)
            .background(filled ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(.secondarySystemBackground)),
                        in: .rect(cornerRadius: 18, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.smooth(duration: 0.2), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == WideButtonStyle {
    static var wide: WideButtonStyle { .init() }
    static func wide(filled: Bool) -> WideButtonStyle { .init(filled: filled) }
}
