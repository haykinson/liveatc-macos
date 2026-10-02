import SwiftUI

public struct AudioVisualizerView: View {
    public let level: Float        // 0.0 to 1.0 (Real RMS speech modulation)
    public let isTransmitting: Bool
    public let barCount: Int
    public let accentColor: Color
    
    public init(level: Float, isTransmitting: Bool, barCount: Int = 18, accentColor: Color = .green) {
        self.level = level
        self.isTransmitting = isTransmitting
        self.barCount = barCount
        self.accentColor = accentColor
    }
    
    public var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<barCount, id: \.self) { index in
                barView(index: index)
            }
        }
        .frame(height: 28)
        .padding(.horizontal, 4)
    }
    
    private func barView(index: Int) -> some View {
        let normalizedIndex = Double(index) / Double(barCount)
        // Airband speech formant curve (centered around voice mid frequencies)
        let curveFactor = 0.5 + 0.5 * sin(normalizedIndex * .pi)
        let effectiveLevel = Double(level) * curveFactor
        // Idle is 3px dim dot; Active speech jumps boldly between 7px and 27px
        let barHeight = isTransmitting ? min(27.0, max(7.0, 7.0 + effectiveLevel * 20.0)) : 3.0
        
        let color: Color = {
            if !isTransmitting {
                return Color.secondary.opacity(0.25)
            }
            if normalizedIndex > 0.82 {
                return Color.red
            } else if normalizedIndex > 0.65 {
                return Color.orange
            } else {
                return accentColor
            }
        }()
        
        return RoundedRectangle(cornerRadius: 1.5)
            .fill(color)
            .frame(width: 4, height: CGFloat(barHeight))
            .animation(.easeOut(duration: 0.05), value: level)
    }
}
