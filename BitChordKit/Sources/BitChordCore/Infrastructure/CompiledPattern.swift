import Foundation

/// Compiles patterns defined in source. Use the throwing initializer for external input.
package func compiledPattern(
    pattern: String, options: NSRegularExpression.Options = [],
    file: StaticString = #fileID, line: UInt = #line
) -> NSRegularExpression {
    do {
        return try NSRegularExpression(pattern: pattern, options: options)
    } catch {
        preconditionFailure("Invalid built-in regular expression: \(error)", file: file, line: line)
    }
}
