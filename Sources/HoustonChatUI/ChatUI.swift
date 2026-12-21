import AppKit
import HoustonChatEngine
import SwiftUI

/// The chat UI's link to the app hosting it: what happens when a message
/// asks for something only the app can do. Set these once at launch.
@MainActor
public enum ChatUI {
    /// Open a file a reply links to, at a line when it names one.
    /// Default: the system's handler for the file.
    public static var openFile: (_ path: String, _ line: Int?) -> Void = { path, _ in
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// The user's chat colors (6-digit hex, empty = the defaults), read
    /// once and written on every change. Default: not persisted.
    public static var loadStyle: () -> (bubble: String, text: String) = { ("", "") }
    public static var saveStyle: ((bubble: String, text: String)) -> Void = { _ in }
}

public extension Notification.Name {
    /// Open a capsule's transcript in the right sheet (`object` is the
    /// capsule's source-file path) — posted by chips in chat transcripts.
    static let houstonOpenCapsule = Notification.Name("houstonOpenCapsule")
}
