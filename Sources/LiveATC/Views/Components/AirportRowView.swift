import SwiftUI

public struct AirportRowView: View, Equatable {
    public let airport: Airport
    public let isSelected: Bool
    public let isAirspaceActive: Bool
    public let isSyncing: Bool
    
    public init(
        airport: Airport,
        isSelected: Bool,
        isAirspaceActive: Bool,
        isSyncing: Bool
    ) {
        self.airport = airport
        self.isSelected = isSelected
        self.isAirspaceActive = isAirspaceActive
        self.isSyncing = isSyncing
    }
    
    nonisolated public static func == (lhs: AirportRowView, rhs: AirportRowView) -> Bool {
        lhs.airport.id == rhs.airport.id &&
        lhs.airport.feeds.count == rhs.airport.feeds.count &&
        lhs.isSelected == rhs.isSelected &&
        lhs.isAirspaceActive == rhs.isAirspaceActive &&
        lhs.isSyncing == rhs.isSyncing
    }
    
    public var body: some View {
        HStack(spacing: 12) {
            // ICAO Badge
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(isAirspaceActive ? Color.green : Color.secondary.opacity(0.15))
                    .frame(width: 48, height: 32)
                
                Text(airport.icao)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(isAirspaceActive ? Color.black : Color.primary)
            }
            
            // Name & City
            VStack(alignment: .leading, spacing: 2) {
                Text(airport.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                
                HStack(spacing: 6) {
                    Text(airport.city)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    
                    Text("•")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    
                    Text(airport.country)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
            
            // Feed Count Badge or Syncing Progress
            if isSyncing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text("\(airport.feeds.count)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
        )
    }
}
