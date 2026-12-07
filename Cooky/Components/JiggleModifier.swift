import SwiftUI

public struct JiggleModifier: ViewModifier {
    public let isJiggling: Bool
    public let seed: Int
    
    public init(isJiggling: Bool, seed: Int = 0) {
        self.isJiggling = isJiggling
        self.seed = abs(seed)
    }
    
    public func body(content: Content) -> some View {
        let period = 0.25 + Double(seed % 4) * 0.03
        let phase = Double(seed % 5) * 0.6
        
        if isJiggling {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let wave = sin((t / period) * 2.0 * .pi + phase)
                content
                    .rotationEffect(.degrees(wave * 1.3))
                    .offset(x: wave * 0.5, y: -wave * 0.4)
            }
        } else {
            content
        }
    }
}

public extension View {
    func jiggle(isJiggling: Bool, seed: Int = 0) -> some View {
        self.modifier(JiggleModifier(isJiggling: isJiggling, seed: seed))
    }
    
    func jiggle(isJiggling: Bool, index: Int) -> some View {
        self.modifier(JiggleModifier(isJiggling: isJiggling, seed: index))
    }
}

public struct DeleteBadgeButton: View {
    public let action: () -> Void
    
    public init(action: @escaping () -> Void) {
        self.action = action
    }
    
    public var body: some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action()
        }) {
            ZStack {
                Circle()
                    .fill(Color(uiColor: .systemRed))
                    .frame(width: 24, height: 24)
                    .shadow(color: Color.black.opacity(0.22), radius: 3, y: 1)
                
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
            }
        }
        .buttonStyle(.plain)
        .transition(.scale.combined(with: .opacity))
    }
}
