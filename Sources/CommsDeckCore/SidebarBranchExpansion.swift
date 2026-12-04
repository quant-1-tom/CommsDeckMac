import Foundation

/// Expansion for a branch whose activity includes its descendants.
public struct SidebarBranchExpansion: Equatable, Sendable {
    public private(set) var isExpanded = true
    private var collapseAt: TimeInterval?

    public init() {}

    public mutating func update(isWorking: Bool, now: TimeInterval) {
        if isWorking {
            isExpanded = true
            collapseAt = nil
        } else if isExpanded {
            let deadline = collapseAt ?? now + 60
            isExpanded = now < deadline
            collapseAt = isExpanded ? deadline : nil
        }
    }

    /// Reopening an idle branch starts a fresh grace period.
    public mutating func toggle(now: TimeInterval) {
        isExpanded.toggle()
        collapseAt = isExpanded ? now + 60 : nil
    }
}
