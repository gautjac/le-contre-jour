import OSLog

/// Lightweight, categorised logging used across the app. Mirrors the Atelier house style.
enum Log {
    static let app = Logger(subsystem: "com.jac.LeContreJour", category: "app")
    static let audio = Logger(subsystem: "com.jac.LeContreJour", category: "audio")
    static let depth = Logger(subsystem: "com.jac.LeContreJour", category: "depth")
    static let render = Logger(subsystem: "com.jac.LeContreJour", category: "render")
    static let export = Logger(subsystem: "com.jac.LeContreJour", category: "export")
}
