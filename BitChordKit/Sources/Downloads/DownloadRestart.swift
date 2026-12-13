import Foundation

/// Resumption and HTTP entity-validator checks for interrupted downloads.
enum DownloadRestart {
    /// How many partial bytes on disk remain usable on resume.
    ///
    /// When the remote entity's validator no longer matches the checkpoint that produced those
    /// bytes, returns `0` so the transfer restarts from byte 0 instead of splicing two files.
    static func resumeOffset(written: Int, validatorMatches: Bool) -> Int {
        validatorMatches ? max(0, written) : 0
    }

    static func normalizedValidator(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func validatorsMatch(
        expectedETag: String?,
        expectedLastModified: String?,
        actualETag: String?,
        actualLastModified: String?
    ) -> Bool {
        let e1 = normalizedValidator(expectedETag)
        let e2 = normalizedValidator(actualETag)
        if let e1, let e2, e1 != e2 { return false }

        let m1 = normalizedValidator(expectedLastModified)
        let m2 = normalizedValidator(actualLastModified)
        if let m1, let m2, m1 != m2 { return false }

        return true
    }

    static func entityMatches(
        expectedETag: String?,
        expectedLastModified: String?,
        expectedLength: Int64?,
        actualETag: String?,
        actualLastModified: String?,
        actualLength: Int64?
    ) -> Bool {
        guard
            validatorsMatch(
                expectedETag: expectedETag,
                expectedLastModified: expectedLastModified,
                actualETag: actualETag,
                actualLastModified: actualLastModified
            )
        else { return false }
        if let expectedLength, let actualLength, expectedLength != actualLength {
            return false
        }
        return true
    }
}
