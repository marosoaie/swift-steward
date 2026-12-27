import Testing
@testable import GitHubAPI

@Suite("The summary marker counts on the first line only")
struct SummaryMarkerTests {
    let marker = SummaryMarker.steward

    @Test("marked text gives back exactly the body", arguments: ["", "a", "a\nb", "\n", "\r\n", "ünïcode 🚀\n\n"])
    func roundTrip(body: String) {
        #expect(marker.body(ofMarked: marker.marking(body)) == body)
    }

    @Test("a CRLF after the marker counts, as GitHub's web editor writes it")
    func crlf() {
        #expect(marker.body(ofMarked: "<!-- steward-summary -->\r\nbody\r\nmore") == "body\r\nmore")
    }

    @Test("the marker alone, without a line ending, is an empty summary")
    func markerOnly() {
        #expect(marker.body(ofMarked: "<!-- steward-summary -->")?.isEmpty == true)
    }

    @Test("text that doesn't start with the marker line isn't a summary", arguments: [
        "",
        "LGTM",
        "> <!-- steward-summary -->\n> quoted in a reply",
        "See the summary:\n<!-- steward-summary -->\nbody",
        " <!-- steward-summary -->\nindented",
        "<!-- steward-summary --> trailing text\nbody",
        "<!-- steward-summary -- >\nbody",
        "<!-- STEWARD-SUMMARY -->\nbody",
        "<!-- steward-summary -->\r\r\nbody",
    ])
    func notSummaries(text: String) {
        #expect(marker.body(ofMarked: text) == nil)
    }

    @Test("a keyed marker gives back the body, after an LF or a CRLF as GitHub's web editor writes it")
    func keyed() {
        let ios = SummaryMarker(id: "ios")
        #expect(ios.marking("body") == "<!-- steward-summary:ios -->\nbody")
        #expect(ios.body(ofMarked: "<!-- steward-summary:ios -->\nbody") == "body")
        #expect(ios.body(ofMarked: "<!-- steward-summary:ios -->\r\nbody\r\nmore") == "body\r\nmore")
        #expect(SummaryMarker(id: nil) == .steward)
    }

    @Test("a marker finds its own comments only: none with another id, a prefix of it, or none", arguments: [
        (SummaryMarker(id: "ios"), "<!-- steward-summary:ios-2 -->\nbody"),
        (SummaryMarker(id: "ios-2"), "<!-- steward-summary:ios -->\nbody"),
        (SummaryMarker(id: "ios"), "<!-- steward-summary:io -->\nbody"),
        (SummaryMarker(id: "ios"), "<!-- steward-summary:IOS -->\nbody"),
        (SummaryMarker(id: "ios"), "<!-- steward-summary -->\nbody"),
        (SummaryMarker.steward, "<!-- steward-summary:ios -->\nbody"),
        (SummaryMarker.steward, "<!-- steward-summary: -->\nbody"),
    ])
    func keyedApart(marker: SummaryMarker, text: String) {
        #expect(marker.body(ofMarked: text) == nil)
    }

    @Test("an id is 1 to 64 ASCII letters, digits, '.', '_' and '-'", arguments: [
        "a",
        "ios",
        "macOS-14",
        "build_2.x",
        "-",
        "..",
        String(repeating: "z", count: 64),
    ])
    func validID(id: String) {
        #expect(SummaryMarker.isValid(id: id))
    }

    @Test("any other id is refused, so the marker's HTML comment can't end early", arguments: [
        "",
        "-->",
        "a-->b",
        "ios>",
        "a b",
        "a\nb",
        "a\tb",
        "<!--",
        "a:b",
        "a/b",
        "é",
        "ｉｏｓ",
        "１",
        "🚀",
        String(repeating: "z", count: 65),
    ])
    func invalidID(id: String) {
        #expect(!SummaryMarker.isValid(id: id))
    }

    @Test("of all 256 byte values, an id holds exactly the ASCII letters and digits, '.', '_' and '-'")
    func idBytes() {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-".utf8)
        let misread = (UInt8.min...UInt8.max).filter { SummaryMarker.isAllowedInID($0) != allowed.contains($0) }
        #expect(misread.isEmpty, "\(misread)")
        // And as a whole id, each byte that is a character by itself.
        let misjudged = (UInt8.min...0x7F).filter { byte in
            SummaryMarker.isValid(id: String(UnicodeScalar(byte))) != allowed.contains(byte)
        }
        #expect(misjudged.isEmpty, "\(misjudged)")
    }
}
