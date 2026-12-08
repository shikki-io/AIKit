#if canImport(SQLite3)
import SQLite3

/// Owns one SQLite connection and closes it when released; the owning actor is its only user.
final class SQLiteConnection {
    let pointer: OpaquePointer

    init(_ pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        sqlite3_close(pointer)
    }
}
#endif
