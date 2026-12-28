import Foundation
import Testing

@testable import CVScoutCore

@Suite struct FormTests {
    @Test func theProfileSurvivesTheForm() throws {
        let app = try Installation()
        let saved = try app.store.profile()
        var form = ProfileForm(saved)
        #expect(try form.profile() == saved)
        form.payMin = "$90,000"
        form.payMax = "200000"
        form.jobTitles = "Dental Hygienist\n\n  Dental Assistant \n"
        form.newPlace = " Reno, NV "
        form.addPlace()
        form.newPlace = "reno, nv"
        form.addPlace()
        form.newPlace = "Boise, ID"
        let new = try app.store.saveProfile(form.profile())
        #expect(new.payMin == 90_000 && new.jobTitles == ["Dental Hygienist", "Dental Assistant"])
        #expect(new.preferredPlaces.suffix(2) == ["Reno, NV", "Boise, ID"])
        form.removePlace("Reno, NV")
        #expect(try !form.profile().preferredPlaces.contains("Reno, NV"))
    }

    @Test func aNumberThatIsMissingIsRefused() async throws {
        var form = ProfileForm(try Installation().store.profile())
        form.yearsMax = ""
        await expectRefused("The most years has to be a whole number") { _ = try form.profile() }
    }

    @Test func documentsAreTakenApart() {
        let text = """
            # Sam **Doe**

            <!-- For agents:
            hidden -->
            First line
            goes on.

            ## Contact

            | Field | Value |
            |---|:--|
            | Email | a\\|b |
            | Phone |
            After it

            - One
              goes on
              - Deeper
            - Two

            1. First
            10) Tenth
            ---
            > Said
            > twice
            ```sh
            # not a heading
            ```
            """
        #expect(
            MarkdownBlock.blocks(text) == [
                .heading(1, "Sam **Doe**"), .paragraph("First line goes on."), .heading(2, "Contact"),
                .table(header: ["Field", "Value"], rows: [["Email", "a|b"], ["Phone", ""]]), .paragraph("After it"),
                .item(marker: "•", depth: 0, "One goes on"), .item(marker: "•", depth: 1, "Deeper"), .item(marker: "•", depth: 0, "Two"),
                .item(marker: "1.", depth: 0, "First"), .item(marker: "10)", depth: 0, "Tenth"), .line, .quote("Said twice"),
                .code("# not a heading"),
            ])
        #expect(MarkdownBlock.blocks("```\nnever closed") == [.code("never closed")] && MarkdownBlock.blocks("") == [])
        #expect(MarkdownBlock.blocks("|") == [.paragraph("|")] && MarkdownBlock.blocks("a | b") == [.paragraph("a | b")])
    }
}
