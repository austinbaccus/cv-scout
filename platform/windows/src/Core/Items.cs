using System.Collections;
using System.Runtime.CompilerServices;

namespace CVScout.Core;

/// <summary>A list that never changes, and equals another one with the same items. So records that have lists can be compared.</summary>
[CollectionBuilder(typeof(Items), nameof(Items.Create))]
public sealed class Items<T>(T[] items) : IReadOnlyList<T>, IEquatable<Items<T>>
{
    public int Count => items.Length;
    public T this[int index] => items[index];
    public bool Equals(Items<T>? other) => other is not null && items.AsSpan().SequenceEqual(other.All, EqualityComparer<T>.Default);
    public override bool Equals(object? other) => Equals(other as Items<T>);
    public override int GetHashCode() => items.Length == 0 ? 0 : HashCode.Combine(items.Length, items[0], items[^1]);
    public static bool operator ==(Items<T>? a, Items<T>? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(Items<T>? a, Items<T>? b) => !(a == b);
    public IEnumerator<T> GetEnumerator() => ((IEnumerable<T>)items).GetEnumerator();
    IEnumerator IEnumerable.GetEnumerator() => items.GetEnumerator();
    public override string ToString() => $"[{string.Join(", ", items)}]";
    private ReadOnlySpan<T> All => items;
}

public static class Items
{
    public static Items<T> Create<T>(ReadOnlySpan<T> items) => new(items.ToArray());
    public static Items<T> ToItems<T>(this IEnumerable<T> items) => new([.. items]);
}
