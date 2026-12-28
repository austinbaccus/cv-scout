using System.Collections.Concurrent;
using System.Reflection;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CVScout.Core;

/// <summary>The names of choices in the database, in files and for agents: "needs_resume" for NeedsResume, and "round_1" for Round1.</summary>
public static class Wire
{
    private static class Names<T> where T : struct, Enum
    {
        public static readonly Dictionary<T, string> ByValue = Enum.GetValues<T>().ToDictionary(
            value => value,
            value => typeof(T).GetField(value.ToString())!.GetCustomAttribute<JsonStringEnumMemberNameAttribute>()?.Name ?? SnakeCase(value.ToString()));
        public static readonly Dictionary<string, T> ByName = ByValue.ToDictionary(pair => pair.Value, pair => pair.Key);
    }

    public static string Name<T>(this T value) where T : struct, Enum => Names<T>.ByValue[value];

    public static T? Find<T>(string? name) where T : struct, Enum => name is not null && Names<T>.ByName.TryGetValue(name, out var value) ? value : null;

    public static IEnumerable<string> All<T>() where T : struct, Enum => Enum.GetValues<T>().Select(Name);

    private static string SnakeCase(string name)
    {
        var snake = new StringBuilder();
        foreach (var letter in name)
        {
            if (snake.Length > 0 && !char.IsLower(letter)) snake.Append('_');
            snake.Append(char.ToLowerInvariant(letter));
        }
        return snake.ToString();
    }
}

public static class Json
{
    /// <summary>For lists and answers in the database, and for the files that people export.</summary>
    public static readonly JsonSerializerOptions Options = New(new TimeConverter(time => PostgresText.Write(time).Replace(' ', 'T') + ":00"));

    /// <summary>Indented, because people open the file to see what's in it.</summary>
    public static readonly JsonSerializerOptions Readable = new(Options) { WriteIndented = true, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    /// <summary>For agents.</summary>
    public static readonly JsonSerializerOptions Records = New(new TimeConverter(time => PostgresText.Write(time).Replace(' ', 'T').Replace("+00", "Z")));

    public static string Write<T>(T value) => JsonSerializer.Serialize(value, Options);

    public static T Read<T>(string text) => JsonSerializer.Deserialize<T>(text, Options) ?? throw new JsonException();

    private static JsonSerializerOptions New(TimeConverter times) => new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        RespectNullableAnnotations = true,
        RespectRequiredConstructorParameters = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new ChoiceConverters(), new ItemsConverters(), times },
    };

    private sealed class TimeConverter(Func<DateTimeOffset, string> write) : JsonConverter<DateTimeOffset>
    {
        public override DateTimeOffset Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) =>
            reader.TokenType == JsonTokenType.String && PostgresText.Time(reader.GetString()!) is { } time ? time : throw new JsonException();

        public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) => writer.WriteStringValue(write(value));
    }

    private abstract class Converters(Type converter) : JsonConverterFactory
    {
        private readonly ConcurrentDictionary<Type, JsonConverter> made = [];

        protected JsonConverter Make(Type type) =>
            made.GetOrAdd(type, type => (JsonConverter)Activator.CreateInstance(converter.MakeGenericType(type))!);
    }

    private sealed class ChoiceConverters() : Converters(typeof(ChoiceConverter<>))
    {
        public override bool CanConvert(Type type) => type.IsEnum;
        public override JsonConverter CreateConverter(Type type, JsonSerializerOptions options) => Make(type);
    }

    private sealed class ChoiceConverter<T> : JsonConverter<T> where T : struct, Enum
    {
        public override T Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) =>
            (reader.TokenType == JsonTokenType.String ? Wire.Find<T>(reader.GetString()) : null) ?? throw new JsonException();

        public override void Write(Utf8JsonWriter writer, T value, JsonSerializerOptions options) => writer.WriteStringValue(value.Name());

        public override void WriteAsPropertyName(Utf8JsonWriter writer, T value, JsonSerializerOptions options) => writer.WritePropertyName(value.Name());
    }

    private sealed class ItemsConverters() : Converters(typeof(ItemsConverter<>))
    {
        public override bool CanConvert(Type type) => type.IsGenericType && type.GetGenericTypeDefinition() == typeof(Items<>);
        public override JsonConverter CreateConverter(Type type, JsonSerializerOptions options) => Make(type.GetGenericArguments()[0]);
    }

    private sealed class ItemsConverter<T> : JsonConverter<Items<T>>
    {
        public override Items<T> Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options)
        {
            T[] items;
            try
            {
                items = JsonSerializer.Deserialize<T[]>(ref reader, options) ?? throw new JsonException();
            }
            catch (JsonException error)
            {
                // Without a place of its own, it gets the one where the list is.
                throw new JsonException(null, error);
            }
            return items.Contains(default) && default(T) is null ? throw new JsonException() : new(items);
        }

        public override void Write(Utf8JsonWriter writer, Items<T> value, JsonSerializerOptions options)
        {
            writer.WriteStartArray();
            foreach (var item in value) JsonSerializer.Serialize(writer, item, options);
            writer.WriteEndArray();
        }
    }
}
