using System.IO.Compression;
using System.Text;
using CVScout.JobFinder;

namespace CVScout.Tests.JobFinder;

/// <summary>Finding company boards in a pretend Common Crawl index.</summary>
public class DiscoverTests
{
    private static byte[] Packed(string text)
    {
        using var packed = new MemoryStream();
        using (var file = new GZipStream(packed, CompressionLevel.Fastest)) file.Write(Encoding.UTF8.GetBytes(text));
        return packed.ToArray();
    }

    [Theory, InlineData(0), InlineData(3000)]
    public async Task BoardsAreReadFromTheIndex(int padding)
    {
        const string greenhouse = "https://job-boards.greenhouse.io";
        const string workday = "https://acme.wd1.myworkdayjobs.com";
        IEnumerable<(string Key, string Url)[]> Others(string name) =>
            Enumerable.Range(1_000_000, padding).Select(n => new[] { ($"{name},site{n})/", $"https://site.{name}/") });
        (string Key, string Url)[][] blocks =
        [
            // A system's first addresses can share a block with the ones before it.
            [("com,ashbyhq,app)/", "https://app.ashbyhq.com/"), ("com,ashbyhq,jobs)/notion", "https://jobs.ashbyhq.com/Notion/1?x=2")],
            [.. new[] { "en-US/Careers/job/1", "careers", "Private_Site", "Second", "wday/cxs", "en-US" }
                .Select(path => ("com,myworkdayjobs,wd1,acme)/careers", $"{workday}/{path}"))],
            [("com,smartrecruiters,jobs)/visa", "https://jobs.smartrecruiters.com/Visa/123-engineer")],
            [("io,greenhouse,job-boards)/a", $"{greenhouse}/acme/jobs/1"), ("io,greenhouse,job-boards)/b", $"{greenhouse}/embed/job_app?for=x")],
            [("io,greenhouse,job-boards)/c", $"{greenhouse}/stripe"), ("io,other)/", "https://other.io/nothing")],
        ];
        using var content = new MemoryStream();
        var index = new StringBuilder();
        foreach (var block in Others("aa").Concat(blocks).Concat(Others("zz")))
        {
            var packed = Packed(string.Join('\n', block.Select(page => $$"""{{page.Key}} 20261201 {"url": "{{page.Url}}", "status": "200"}""")));
            index.Append($"{block[0].Key} 20261201\tcdx-00000.gz\t{content.Length}\t{packed.Length}\t1\n");
            content.Write(packed);
        }
        var files = new Dictionary<string, byte[]> { ["cluster.idx"] = Encoding.UTF8.GetBytes(index.ToString()), ["cdx-00000.gz"] = content.ToArray() };
        var web = new PretendWeb(request =>
        {
            var name = request.RequestUri!.Segments[^1];
            if (name == "index.html") return new(200, "CC-MAIN-2026-47/ CC-MAIN-2026-51/ CC-MAIN-2025-05/"u8.ToArray());
            Assert.Contains("/CC-MAIN-2026-51/", request.RequestUri.AbsolutePath);
            if (request.Method == HttpMethod.Head) return new(200, Length: files[name].Length);
            var range = request.Headers.Range!.Ranges.Single();
            return new(206, files[name][(int)range.From!..(int)Math.Min(range.To!.Value + 1, files[name].Length)]);
        });
        var found = await Discover.SearchTheWeb(web.Web, default, step: 5000);
        Assert.Equal(
            ["greenhouse acme", "greenhouse stripe", "ashby Notion", "smartrecruiters Visa", "workday acme.wd1/Careers", "workday acme.wd1/Second"],
            found.Select(board => $"{board.Feed} {board.Board}"));
    }

    [Fact]
    public void ARealGzipFileIsUnpacked()
    {
        var file = Convert.FromBase64String("H4sIAAAAAAAC/8s4vDInJ5+rPL8oJ4ULAIB6Q0YNAAAA");
        Assert.Equal("héllo\nworld\n", Encoding.UTF8.GetString(Discover.Unpacked(file)));
        Assert.Throws<SiteProblem>(() => Discover.Unpacked("<html>"u8.ToArray()));
    }

    [Fact]
    public void TheListThatComesWithTheAppIsComplete()
    {
        var companies = Discover.BoardsInTable(File.ReadAllText(Path.Combine(Installation.Repository, "shared", "companies.csv"))).ToList();
        Assert.Equal(9994, companies.Count);
        Assert.Equal(companies.Count, companies.DistinctBy(company => (company.Feed, company.Board.ToLowerInvariant())).Count());
        Assert.Equal(["", "defense", "manufacturing", "space"], companies.Select(company => company.Industry ?? "").Distinct().Order());
        Assert.DoesNotContain(companies, company => company.Name is null || company.Name.Contains('"'));
    }
}
