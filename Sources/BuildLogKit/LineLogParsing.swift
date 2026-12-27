package protocol LineLogParsing: ReportParsing {}

extension LineLogParsing {
    // Line-oriented logs can contain arbitrary non-diagnostic text.
    package mutating func finalizeReport() -> Result<[Diagnostic], ReportError> {
        .success(finalize())
    }
}
