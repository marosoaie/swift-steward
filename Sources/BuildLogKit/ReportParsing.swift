/// Checks need to distinguish a broken document from a valid empty report.
package protocol ReportParsing: LogParsing {
    mutating func finalizeReport() -> Result<[Diagnostic], ReportError>
}
