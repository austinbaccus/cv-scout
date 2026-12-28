using System.Text.Json;
using System.Text.Json.Nodes;
using ModelContextProtocol.Protocol;

namespace CVScout.AgentServer;

/// <summary>The arguments of a call, after they were checked against the tool's schema.</summary>
internal sealed class Arguments
{
    private readonly JsonObject values;

    public Arguments(IEnumerable<KeyValuePair<string, JsonElement>>? given, Tool tool)
    {
        var schema = JsonObject.Create(tool.InputSchema)!;
        var all = new JsonObject((given ?? []).Select(argument => KeyValuePair.Create(argument.Key, JsonNodeOf(argument.Value))));
        values = (JsonObject)new Schema(schema).Fit(all, schema, "")!;
    }

    private static JsonNode? JsonNodeOf(JsonElement value) => JsonSerializer.SerializeToNode(value);

    /// <summary>An argument that has to be there, or has a default.</summary>
    public T Get<T>(string name) => values[name] is null ? throw new Problem($"{name} is missing") : Read<T>(name)!;

    /// <summary>null when it's left out.</summary>
    public T? Find<T>(string name) where T : class => Read<T>(name);

    /// <summary>The same for numbers and choices.</summary>
    public T? FindValue<T>(string name) where T : struct => Read<T?>(name);

    private T? Read<T>(string name)
    {
        try
        {
            return values[name].Deserialize<T>(Json.Records);
        }
        catch (JsonException)
        {
            // The schema was checked, so this would be a mistake in it.
            throw new Problem($"{name} can't be read");
        }
    }

    /// <summary>An argument as the JSON it came as.</summary>
    public string JsonOf(string name) => values[name]?.ToJsonString(Json.Records) ?? "null";
}

/// <summary>
/// Checks a value against as much of JSON Schema as the tools use.
///
/// Models get types slightly wrong, such as "5" for 5, or a list written as text. What is meant is clear, so those are put right.
/// </summary>
internal sealed class Schema(JsonObject root)
{
    /// <summary>The value with the defaults filled in, or a problem that says which part is wrong.</summary>
    public JsonNode? Fit(JsonNode? value, JsonNode? schema, string path)
    {
        var rules = Resolved(schema);
        if (rules["anyOf"] is JsonArray choices) return FitOneOf(value, choices, path);
        value = Converted(value, (string?)rules["type"]);
        CheckType(value, (string?)rules["type"], path);
        var allowed = rules["enum"] as JsonArray ?? (rules["const"] is { } only ? new JsonArray(only.DeepClone()) : null);
        if (allowed?.Any(choice => JsonNode.DeepEquals(choice, value)) == false)
            throw Wrong(path, $"has to be one of: {string.Join(", ", allowed)}");
        CheckLimits(value, rules, path);
        return value switch
        {
            JsonArray items when rules["items"] is { } each => new JsonArray([.. items.Select((item, i) => Fit(item, each, $"{path}[{i}]"))]),
            JsonObject given when rules["properties"] is JsonObject properties => FitObject(given, properties, rules["required"] as JsonArray ?? [], path),
            // A part of a tree can't be in another one.
            _ => value?.DeepClone(),
        };
    }

    private JsonObject FitObject(JsonObject given, JsonObject properties, JsonArray required, string path)
    {
        var found = new JsonObject();
        foreach (var (name, schema) in properties.OrderBy(property => property.Key, StringComparer.Ordinal))
        {
            var place = path == "" ? name : $"{path}.{name}";
            if (given.TryGetPropertyValue(name, out var value)) found[name] = Fit(value, schema, place);
            else if (required.Any(needed => (string?)needed == name)) throw Wrong(place, "is missing");
            else if (schema!["default"] is { } usual) found[name] = usual.DeepClone();
        }
        return found;
    }

    private JsonNode? FitOneOf(JsonNode? value, JsonArray choices, string path)
    {
        bool IsNull(JsonNode? choice) => (string?)Resolved(choice)["type"] == "null";
        if (value is null && choices.Any(IsNull)) return null;
        Problem? first = null;
        foreach (var choice in choices.Where(choice => !IsNull(choice)))
        {
            try { return Fit(value, choice, path); } catch (Problem problem) { first ??= problem; }
        }
        throw first ?? Wrong(path, "isn't allowed");
    }

    private JsonObject Resolved(JsonNode? schema)
    {
        var rules = schema as JsonObject ?? [];
        return (string?)rules["$ref"] is { } link ? root["$defs"]?[link.Split('/')[^1]] as JsonObject ?? [] : rules;
    }

    private static JsonNode? Converted(JsonNode? value, string? type)
    {
        var text = value is JsonValue && value.GetValueKind() == JsonValueKind.String ? (string)value! : null;
        switch (type)
        {
            case "integer" when text is not null && long.TryParse(text, out var number): return number;
            // 5.0 is a whole number too.
            case "integer" when value is JsonValue && value.GetValueKind() == JsonValueKind.Number && (double)value is var number && number == Math.Floor(number) && Math.Abs(number) < 1e15:
                return (long)number;
            case "boolean" when bool.TryParse(text, out var isTrue): return isTrue;
            case "array" or "object" when text is not null:
                try { return JsonNode.Parse(text); } catch (JsonException) { return value; }
            default: return value;
        }
    }

    private static void CheckType(JsonNode? value, string? type, string path)
    {
        var kind = value?.GetValueKind() ?? JsonValueKind.Null;
        var (fits, name) = type switch
        {
            "string" => (kind == JsonValueKind.String, "text"),
            "integer" => (kind == JsonValueKind.Number && value!.AsValue().TryGetValue<long>(out _), "a whole number"),
            "boolean" => (kind is JsonValueKind.True or JsonValueKind.False, "true or false"),
            "array" => (kind == JsonValueKind.Array, "a list"),
            "object" => (kind == JsonValueKind.Object, "an object"),
            _ => (true, ""),
        };
        if (!fits) throw Wrong(path, $"has to be {name}");
    }

    private static void CheckLimits(JsonNode? value, JsonObject rules, string path)
    {
        void Check(string least, string most, long size, Func<long, string> tooLow, Func<long, string> tooHigh)
        {
            if ((long?)rules[least] is { } low && size < low) throw Wrong(path, tooLow(low));
            if ((long?)rules[most] is { } high && size > high) throw Wrong(path, tooHigh(high));
        }

        switch (value)
        {
            case JsonArray items: Check("minItems", "maxItems", items.Count, low => $"needs at least {low}", high => $"can have at most {high}"); break;
            case JsonValue number when number.TryGetValue<long>(out var size):
                Check("minimum", "maximum", size, low => $"has to be at least {low}", high => $"has to be at most {high}");
                break;
            case JsonValue text when text.TryGetValue<string>(out var words):
                Check("minLength", "maxLength", words.Length, low => $"needs at least {low} characters", high => $"can have at most {high} characters");
                break;
        }
    }

    private static Problem Wrong(string path, string what) => new($"{(path == "" ? "The input" : path)} {what}");
}
