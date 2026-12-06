import CoreKit
import Foundation

/// A directory another tool owns below the home directory, which AIKit only reads unless a host says otherwise.
public enum ToolLocation: Sendable, CaseIterable {
    /// Claude Code's session transcripts.
    case claudeProjects
    /// Where whisper.cpp keeps its weights once installed.
    case whisperCPPModels
    /// The weights directory earlier AIKit setups used.
    case aikitWhisperModels

    public var path: VirtualPath {
        switch self {
        case .claudeProjects: VirtualPath(".claude", "projects")
        case .whisperCPPModels: VirtualPath(".local", "share", "whisper-cpp", "models")
        case .aikitWhisperModels: VirtualPath(".aikit", "whisper-models")
        }
    }

    /// This location below `home`.
    public func url(under home: URL = URL.homeDirectory) -> URL {
        path.fileURL(under: home)
    }
}
