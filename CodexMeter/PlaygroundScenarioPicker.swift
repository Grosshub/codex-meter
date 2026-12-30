import AppKit
import SwiftUI

struct PlaygroundScenarioPicker: View {
    let select: (UsageSource) -> Void
    let delay: TimeInterval = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a usage scenario")
                .font(.headline)
            Button("Success") {
                select(.mock(data: .sample(), delay: self.delay))
            }
            Menu("Failed") {
                ForEach(UsageFailure.allCases, id: \.self) { reason in
                    Button(reason.message(for: .codex)) {
                        select(.mockError(.failed(reason), delay: self.delay))
                    }
                }
            }
            Button("Setup Required") {
                select(.mockError(.setupRequired, delay: self.delay))
            }
            Divider()
            HStack {
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Quit CodexMeter")
                .help("Quit CodexMeter")
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 320, alignment: .leading)
    }
}
