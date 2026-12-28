namespace CVScout.Core;

public sealed record StorageUse(
    long DatabaseBytes, long ResumesBytes, int OldResumes, long OldResumesBytes, int OldDescriptions, long OldDescriptionsBytes);

public sealed record Cleared(int Resumes, long ResumesBytes, int Descriptions);

/// <summary>
/// Clearing what nothing needs any more. Only the user starts this, in Settings. It never touches an application, the resume that was sent
/// with one, the user's documents and answers, or a file in the resumes folder that the app didn't make.
/// </summary>
public sealed partial class Store
{
    /// <summary>A posting sometimes comes back after a few days, so a job isn't over right away.</summary>
    public const int KeepDays = 30;

    /// <summary>
    /// Jobs that were never applied to, and that closed or were rejected and not seen since. A job whose application may have been sent is
    /// kept until the user has checked.
    /// </summary>
    private const string Over = """
        (NOT EXISTS (SELECT 1 FROM applications a WHERE a.job_id = j.id)
          AND NOT EXISTS (SELECT 1 FROM drafts d WHERE d.job_id = j.id AND d.state IN ('sending', 'unknown'))
          AND (j.closed_at < $before OR (j.status = 'rejected' AND j.last_seen_at < $before)))
        """;

    /// <summary>Resumes that a newer finished one replaced, and those of jobs that are over. One that went out with an application stays.</summary>
    private const string OldResumes = $"""
        FROM resumes r JOIN jobs j ON j.id = r.job_id
         WHERE r.state <> 'waiting' AND NOT EXISTS (SELECT 1 FROM applications a WHERE a.resume = r.file)
           AND NOT EXISTS (SELECT 1 FROM drafts d WHERE d.job_id = j.id AND d.state IN ('sending', 'unknown'))
           AND ({Over} OR EXISTS (SELECT 1 FROM resumes n WHERE n.job_id = r.job_id AND n.id > r.id AND n.state = 'ready'))
        """;

    private (string, object?) Before => ("before", Now - KeepDays * Day);

    /// <summary>Files that were already deleted by hand don't count.</summary>
    private Items<FileInfo> OldResumeFiles(Db db) =>
        db.All($"SELECT r.file {OldResumes} AND r.file IS NOT NULL", row => row.Text("file"), Before)
            .Select(FindResumeFile).OfType<string>().Select(path => new FileInfo(path)).ToItems();

    /// <summary>How much space is in use, and what clearing would free.</summary>
    public StorageUse StorageUse() => Database.Read(db =>
    {
        var files = OldResumeFiles(db);
        var texts = db.First(
            $"""
            SELECT count(*) AS count, coalesce(sum(octet_length(j.description)), 0) AS bytes FROM jobs j
             WHERE j.description IS NOT NULL AND {Over}
            """, row => new { Count = row.Number("count"), Bytes = row.Id("bytes") }, Before)!;
        return new StorageUse(
            db.Number("PRAGMA page_count") * db.Number("PRAGMA page_size"), ResumeFiles().Sum(file => file.Size), files.Count,
            files.Sum(file => file.Length), texts.Count, texts.Bytes);
    });

    /// <summary>Delete what StorageUse counts as old. The jobs themselves stay, or the finder would bring them back as new.</summary>
    public Cleared ClearOldFiles()
    {
        var cleared = Database.Write(db =>
        {
            var files = OldResumeFiles(db);
            db.Run($"DELETE FROM resumes WHERE id IN (SELECT r.id {OldResumes})", Before);
            var descriptions = db.Run($"UPDATE jobs AS j SET description = NULL WHERE j.description IS NOT NULL AND {Over}", Before);
            // Last, so a database error deletes no files. If a file can't be deleted, the records stay and it can be tried again.
            var freed = 0L;
            foreach (var file in files)
            {
                try
                {
                    freed += file.Length;
                    file.Delete();
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                {
                    throw new Problem($"CV Scout can't delete from the resumes folder ({error.Message})");
                }
                RemoveIfEmpty(file.Directory!);
            }
            return new Cleared(files.Count, freed, descriptions);
        });
        if (cleared.Descriptions > 0) Database.Vacuum();
        return cleared;
    }

    /// <summary>The user may keep something else in it.</summary>
    private void RemoveIfEmpty(DirectoryInfo folder)
    {
        if (folder.FullName == Path.GetFullPath(Folders.Resumes) || folder.EnumerateFileSystemInfos().Any()) return;
        try { folder.Delete(); } catch (IOException) { }
    }
}
