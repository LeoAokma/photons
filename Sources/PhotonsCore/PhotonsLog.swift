import os

/// Unified logging for the app (650). Subsystem is the app's canonical bundle id.
public enum PhotonsLog {
    public static let subsystem = "com.nousresearch.photons"

    public enum Category: String, CaseIterable, Sendable {
        case decode, render, catalog, export, ui, auto
    }

    /// The `Logger` for one category (subsystem = `PhotonsLog.subsystem`).
    public static func logger(_ category: Category) -> Logger {
        Logger(subsystem: subsystem, category: category.rawValue)
    }

    public static let decode: Logger = logger(.decode)
    public static let render: Logger = logger(.render)
    public static let catalog: Logger = logger(.catalog)
    public static let export: Logger = logger(.export)
    public static let ui: Logger = logger(.ui)
    public static let auto: Logger = logger(.auto)
    public static let signposter = OSSignposter(logger: render)
}
