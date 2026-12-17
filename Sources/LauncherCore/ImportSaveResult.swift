import Foundation

public enum ImportSaveResult: Equatable, Sendable {
    case saved(UUID)
    case invalid([ProfileField: FieldIssue])
    case failed
}
