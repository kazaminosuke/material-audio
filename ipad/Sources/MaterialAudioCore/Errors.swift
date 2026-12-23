// SPDX-License-Identifier: GPL-3.0-or-later
import Observation

/// What went wrong last, for the snackbar (the PC's ErrorCenter).
@MainActor
@Observable
public final class Errors {
    public private(set) var message = ""
    /// Changes with every report, so that the same words shown again are seen.
    public private(set) var serial = 0

    public init() {}

    /// Nothing to say takes away what is shown.
    public func show(_ message: String) {
        self.message = message
        guard !message.isEmpty else { return }
        serial += 1
    }

    public func clear() { message = "" }
}
