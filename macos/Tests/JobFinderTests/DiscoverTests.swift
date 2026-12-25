import CVScoutCore
import Foundation
import Testing
import ZIPFoundation

@testable import JobFinder

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Finding company boards in a pretend Common Crawl index.
struct DiscoverTests {
    /// A gzip file with this text.
    private static func packed(_ text: String) -> Data {
        let data = Data(text.utf8)
        var out = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3])
        _ = try! Data.compress(
            size: Int64(data.count), bufferSize: 65_536, provider: { data.subdata(in: Int($0)..<min(Int($0) + $1, data.count)) },
            consumer: { out.append($0) })
        return out + Data(count: 8)
    }

    @Test(arguments: [0, 3000])
    func boardsAreReadFromTheIndex(padding: Int) async throws {
        let greenhouse = "https://job-boards.greenhouse.io"
        let workday = "https://acme.wd1.myworkdayjobs.com"
        let others = { (name: String) in (0..<padding).map { [("\(name),site\(String(1_000_000 + $0)))/", "https://site.\(name)/")] } }
        let blocks = [
            // A system's first addresses can share a block with the ones before it.
            [("com,ashbyhq,app)/", "https://app.ashbyhq.com/"), ("com,ashbyhq,jobs)/notion", "https://jobs.ashbyhq.com/Notion/1?x=2")],
            ["en-US/Careers/job/1", "careers", "Private_Site", "Second", "wday/cxs", "en-US"].map { ("com,myworkdayjobs,wd1,acme)/careers", "\(workday)/\($0)") },
            [("com,smartrecruiters,jobs)/visa", "https://jobs.smartrecruiters.com/Visa/123-engineer")],
            [("io,greenhouse,job-boards)/a", "\(greenhouse)/acme/jobs/1"), ("io,greenhouse,job-boards)/b", "\(greenhouse)/embed/job_app?for=x")],
            [("io,greenhouse,job-boards)/c", "\(greenhouse)/stripe"), ("io,other)/", "https://other.io/nothing")],
        ]
        var content = Data()
        var index = ""
        for block in others("aa") + blocks + others("zz") {
            let packed = Self.packed(block.map { "\($0.0) 20261201 {\"url\": \"\($0.1)\", \"status\": \"200\"}" }.joined(separator: "\n"))
            index += "\(block[0].0) 20261201\tcdx-00000.gz\t\(content.count)\t\(packed.count)\t1\n"
            content += packed
        }
        let files = ["cluster.idx": Data(index.utf8), "cdx-00000.gz": content]
        let web = PretendWeb { request in
            let name = request.url!.lastPathComponent
            if name == "index.html" { return .init(status: 200, body: Data("CC-MAIN-2026-47/ CC-MAIN-2026-51/ CC-MAIN-2025-05/".utf8)) }
            #expect(request.url!.path.contains("/CC-MAIN-2026-51/"))
            if request.httpMethod == "HEAD" { return .init(status: 200, length: files[name]!.count) }
            let range = request.value(forHTTPHeaderField: "Range")!.dropFirst(6).split(separator: "-").map { Int($0)! }
            return .init(status: 206, body: files[name]!.subdata(in: range[0]..<min(range[1] + 1, files[name]!.count)))
        }.web
        let found = try await Discover.searchTheWeb(web, step: 5000)
        #expect(
            found.map { "\($0.feed) \($0.board)" } == [
                "greenhouse acme", "greenhouse stripe", "ashby Notion", "smartrecruiters Visa", "workday acme.wd1/Careers", "workday acme.wd1/Second",
            ])
    }

    @Test func aRealGzipFileIsUnpacked() throws {
        let file = Data(base64Encoded: "H4sIAAAAAAAC/8s4vDInJ5+rPL8oJ4ULAIB6Q0YNAAAA")!
        #expect(String(decoding: try Discover.unpacked(file), as: UTF8.self) == "héllo\nworld\n")
        #expect(throws: SiteProblem.self) { try Discover.unpacked(Data("<html>".utf8)) }
    }

    @Test func theListThatComesWithTheAppIsComplete() throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../finder/finder/companies.csv").standardizedFileURL
        let companies = Discover.boards(inTable: try String(contentsOf: file, encoding: .utf8))
        #expect(companies.count == 9994)
        #expect(companies.allSatisfy { $0.name != nil })
        #expect(Set(companies.map { "\($0.feed) \($0.board.lowercased())" }).count == companies.count)
        #expect(Set(companies.map { $0.industry ?? "" }) == ["", "defense", "space", "manufacturing"])
        #expect(!companies.contains { $0.name!.contains("\"") })
    }
}
