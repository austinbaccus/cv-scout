using System.Reflection;

namespace CVScout.Core;

/// <summary>Brings the tables up to date. The number of the last migration is kept in the database's user_version.</summary>
internal static class Schema
{
    private static readonly string[] migrations =
        [.. Assembly.GetExecutingAssembly().GetManifestResourceNames().Where(name => name.EndsWith(".sql")).Order(StringComparer.Ordinal)];

    public static void Migrate(Database database)
    {
        var done = (int)database.Read(db => db.Number("PRAGMA user_version"));
        if (done > migrations.Length) throw new Problem("The data was saved by a newer version of CV Scout. Update the app to open it");
        for (var number = done; number < migrations.Length; number++)
        {
            using var reader = new StreamReader(Assembly.GetExecutingAssembly().GetManifestResourceStream(migrations[number])!);
            var sql = reader.ReadToEnd();
            database.Write(db =>
            {
                db.Run(sql);
                db.Run($"PRAGMA user_version = {number + 1}");
            });
        }
    }
}
