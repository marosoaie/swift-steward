package enum ReportError: Error, CustomStringConvertible {
    case malformedSonar

    package var description: String {
        switch self {
        case .malformedSonar:
            """
            Invalid SonarQube report. Expected a JSON array of issues or an object with an \
            issues array. Each issue must have a string component and valid field types.
            """
        }
    }
}
