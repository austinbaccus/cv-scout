using System.Security.Cryptography;

namespace CVScout.Core;

/// <summary>
/// The passwords of the accounts that agents make on job sites.
///
/// Agents never see them. They type a password's name, and the Playwright MCP server, which reads this file, types the password in its
/// place. It only reads the file when it starts, so the file always has unused passwords in it, for the accounts to come.
/// </summary>
internal sealed class SitePasswords(string file)
{
    /// <summary>How many unused ones there are for the accounts to come.</summary>
    public const int Spare = 200;

    private const string About =
        "# Passwords of the accounts that agents make for you on job sites. CV Scout's Accounts page shows which is which.\n"
        + "# Keep this file to yourself, and don't change it.\n";
    private const string Letters = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789";

    /// <summary>With what sites ask for. None of the signs means something in this kind of file.</summary>
    private static readonly string[] kinds = ["abcdefghijkmnpqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ", "23456789", "!@*-_"];

    /// <summary>In the order they were made.</summary>
    public Items<(string Name, string Password)> All() => !File.Exists(file) ? [] : File.ReadAllLines(file)
        .Where(line => !line.StartsWith('#') && line.Contains('=')).Select(line => line.Split('=', 2)).Select(parts => (parts[0], parts[1])).ToItems();

    /// <summary>Adds unused ones until there are enough.</summary>
    public void Fill(IReadOnlyCollection<string> used)
    {
        var all = All();
        var missing = Spare - all.Count(item => !used.Contains(item.Name));
        if (missing > 0) Save([.. all, .. Enumerable.Range(0, missing).Select(_ => (NewName(), NewPassword()))]);
    }

    public void Remove(string name) => Save([.. All().Where(item => item.Name != name)]);

    /// <summary>In the user's own folder, which other users of the computer can't read. A stop halfway leaves the old file.</summary>
    private void Save(Items<(string Name, string Password)> passwords)
    {
        var made = $"{file}-{Guid.NewGuid():N}";
        try
        {
            var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };
            if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using (var writer = new StreamWriter(made, options))
            {
                writer.Write(About);
                foreach (var (name, password) in passwords) writer.Write($"{name}={password}\n");
            }
            File.Move(made, file, overwrite: true);
        }
        finally
        {
            File.Delete(made);
        }
    }

    /// <summary>Not numbered, so a name never comes back with another password. A browser that started earlier would type the old one.</summary>
    private static string NewName() => "CV_SCOUT_PASSWORD_" + RandomNumberGenerator.GetString("abcdefghjkmnpqrstuvwxyz23456789", 10);

    private static string NewPassword()
    {
        char[] password = [.. kinds.Select(kind => RandomNumberGenerator.GetString(kind, 1)[0]), .. RandomNumberGenerator.GetString(Letters, 16)];
        RandomNumberGenerator.Shuffle(password.AsSpan());
        return new(password);
    }
}
