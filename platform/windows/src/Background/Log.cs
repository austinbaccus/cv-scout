namespace CVScout.Background;

/// <summary>What the app did, to send along with a bug report. Never write anything about the user or their jobs here.</summary>
public sealed class Log(string file)
{
    private const int Largest = 1_000_000;
    private readonly Lock writing = new();

    /// <summary>Of an error only its kind is written, because its message can have personal details.</summary>
    public void Write(string text, Exception? error = null)
    {
        var kind = error is null ? "" : $" ({error.GetType().Name}, {error.HResult:X8})";
        lock (writing)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                if (new FileInfo(file) is { Exists: true, Length: > Largest }) File.Move(file, Path.ChangeExtension(file, ".old.log"), overwrite: true);
                File.AppendAllText(file, $"{DateTimeOffset.UtcNow:yyyy-MM-ddTHH:mm:ssZ} {text}{kind}\n");
            }
            catch (Exception problem) when (problem is IOException or UnauthorizedAccessException)
            {
                // The app goes on without its log.
            }
        }
    }
}
