import SwiftUI

public struct FrequencyDisplayView: View {
    public let frequency: String?
    public let label: String
    public let isTransmitting: Bool
    public let isLive: Bool
    
    public init(frequency: String?, label: String = "VHF", isTransmitting: Bool = false, isLive: Bool = false) {
        self.frequency = frequency
        self.label = label
        self.isTransmitting = isTransmitting
        self.isLive = isLive
    }
    
    public var body: some View {
        HStack(spacing: 8) {
            // Radio Channel & Status Indicator (Fixed 48px width so OFF / STANDBY / RX never shifts layout)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                
                HStack(spacing: 4) {
                    Circle()
                        .fill(isTransmitting ? Color.green : (isLive ? Color.orange : Color.gray.opacity(0.4)))
                        .frame(width: 6, height: 6)
                        .shadow(color: isTransmitting ? .green : .clear, radius: 3)
                    
                    Text(isTransmitting ? "RX" : (isLive ? "STANDBY" : "OFF"))
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(isTransmitting ? .green : .secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 48, alignment: .leading)
            
            // Frequency Value (Monospaced display, firmly aligned)
            Text(frequency ?? "118.000")
                .font(.system(size: 18, weight: .bold, design: .monospaced))
                .foregroundStyle(isLive ? Color.primary : Color.secondary.opacity(0.6))
                .tracking(0.5)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: 200, height: 42)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(isTransmitting ? Color.green.opacity(0.4) : Color.gray.opacity(0.3), lineWidth: 1)
                )
        )
    }
}
