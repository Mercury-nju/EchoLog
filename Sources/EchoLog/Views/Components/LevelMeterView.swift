import SwiftUI
import Combine

/// Dedicated high-frequency observable so 15Hz audio meter redraws NEVER re-render parent views or lists.
@MainActor
public final class AudioMeterModel: ObservableObject {
    @Published public var level: Float = 0
}

public struct LevelMeterView: View {
    @ObservedObject public var meter: AudioMeterModel
    public let isRecording: Bool
    public var barCount: Int = 18

    private static let weights: [Float] = [
        0.35, 0.50, 0.68, 0.82, 0.95, 1.00, 0.92, 0.78, 0.88,
        1.00, 0.94, 0.85, 0.72, 0.80, 0.65, 0.52, 0.42, 0.30
    ]

    public init(meter: AudioMeterModel, isRecording: Bool, barCount: Int = 18) {
        self.meter = meter
        self.isRecording = isRecording
        self.barCount = barCount
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(0..<barCount, id: \.self) { index in
                let weight = Self.weights[index % Self.weights.count]
                let activeHeight = isRecording
                    ? max(0.14, min(1.0, CGFloat(meter.level * weight * 1.15)))
                    : 0.14

                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(barColor(for: activeHeight))
                    .frame(width: 3, height: max(3, activeHeight * 22))
                    .animation(.easeOut(duration: 0.09), value: activeHeight)
            }
        }
        .frame(height: 24)
    }

    private func barColor(for height: CGFloat) -> Color {
        guard isRecording else {
            return Color.secondary.opacity(0.28)
        }
        if height > 0.82 {
            return Color.red
        } else if height > 0.55 {
            return Color.orange
        } else {
            return Color.red.opacity(0.75)
        }
    }
}
