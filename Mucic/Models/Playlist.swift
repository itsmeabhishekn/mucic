import Foundation
import SwiftData

@Model
final class Playlist {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    /// Ordered song ids. The same song may appear more than once.
    var trackIDs: [UUID]

    init(name: String, trackIDs: [UUID] = []) {
        self.id = UUID()
        self.name = name
        self.createdAt = Date()
        self.trackIDs = trackIDs
    }
}
