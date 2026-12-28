using System.Collections.ObjectModel;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Windows.System;

namespace CVScout.Desktop;

/// <param name="Width">In pixels, or a share of the room that's left, such as "2*".</param>
/// <param name="Cell">Makes what a row shows here.</param>
internal sealed record Column<T>(string Name, string Width, Func<T, FrameworkElement> Cell)
{
    public bool IsNumber { get; init; }

    /// <summary>What the page sorts by when the title is clicked. Without it, the title can't be clicked.</summary>
    public object? Sort { get; init; }
}

/// <summary>
/// Rows under titles, on WinUI's normal list. It only makes the rows that are in the window, so there can be thousands. When the data
/// changes, it keeps its place and the row that was picked.
/// </summary>
internal sealed partial class Table<T> : Grid where T : class
{
    private const double Gap = 16;
    private const double Side = 12;

    private static readonly DataTemplate emptyRow = (DataTemplate)XamlReader.Load(
        """<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><Grid /></DataTemplate>""");

    private readonly Func<T, object> key;
    private readonly double rowHeight;
    private readonly Grid titles = new() { ColumnSpacing = Gap, Height = 32, Padding = new(Side, 0, Side, 0) };
    private readonly ObservableCollection<T> rows = [];
    private readonly ListView list;
    private Items<Column<T>> columns = [];
    private object? picked;
    private (object? By, bool IsDescending) sort;
    private bool isChanging;

    /// <summary>A click, or the arrow keys inside the list.</summary>
    public Action<T>? Picked { get; init; }

    /// <summary>A double click, or Enter.</summary>
    public Action<T>? Opened { get; init; }
    public Action<object>? Sorted { get; init; }
    public Func<T, MenuFlyout>? Menu { get; init; }

    /// <param name="key">What stays the same when a row changes, such as its number.</param>
    /// <param name="spoken">What a screen reader calls a row.</param>
    public Table(string name, Func<T, object> key, Func<T, string> spoken, double rowHeight, bool scrolls = true)
    {
        (this.key, this.rowHeight) = (key, rowHeight);
        list = new()
        {
            ItemsSource = rows, ItemTemplate = emptyRow, ItemContainerStyle = RowStyle(rowHeight), SelectionMode = ListViewSelectionMode.Single,
            ItemContainerTransitions = [], Padding = new(0),
        };
        ScrollViewer.SetVerticalScrollMode(list, scrolls ? ScrollMode.Auto : ScrollMode.Disabled);
        ScrollViewer.SetVerticalScrollBarVisibility(list, scrolls ? ScrollBarVisibility.Auto : ScrollBarVisibility.Hidden);
        list.ContainerContentChanging += (_, change) =>
        {
            if (change.InRecycleQueue) return;
            Fill((Grid)change.ItemContainer.ContentTemplateRoot, (T)change.Item);
            change.ItemContainer.Named(spoken((T)change.Item));
        };
        list.SelectionChanged += (_, _) =>
        {
            if (isChanging || list.SelectedItem is not T row) return;
            picked = key(row);
            Picked?.Invoke(row);
        };
        list.DoubleTapped += (_, tap) => { if (RowAt(tap.OriginalSource) is { } row && !IsInButton(tap.OriginalSource)) Opened?.Invoke(row); };
        list.KeyDown += (_, press) =>
        {
            if (press.Key != VirtualKey.Enter || Opened is null || list.SelectedItem is not T row || press.OriginalSource is not ListViewItem) return;
            press.Handled = true;
            Opened(row);
        };
        list.ContextRequested += (_, asked) =>
        {
            if (Menu is null || RowAt(asked.OriginalSource) is not { } row) return;
            asked.Handled = true;
            if (asked.TryGetPosition(list, out var place)) Menu(row).ShowAt(list, place);
            else Menu(row).ShowAt((FrameworkElement)asked.OriginalSource);
        };
        list.Named(name);

        RowDefinitions.Add(new() { Height = GridLength.Auto });
        RowDefinitions.Add(new() { Height = new(1, GridUnitType.Star) });
        SetRow(list, 1);
        Children.Add(titles);
        Children.Add(list);
    }

    private static Style RowStyle(double height)
    {
        var style = new Style(typeof(ListViewItem)) { BasedOn = (Style)WindowsApp.Current.Resources["DefaultListViewItemStyle"] };
        (DependencyProperty, object)[] settings =
        [
            (PaddingProperty, new Thickness(Side, 0, Side, 0)), (MarginProperty, new Thickness(0)), (MinHeightProperty, height), (HeightProperty, height),
            (Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Stretch), (Control.VerticalContentAlignmentProperty, VerticalAlignment.Stretch),
        ];
        foreach (var (property, value) in settings) style.Setters.Add(new Setter(property == PaddingProperty ? Control.PaddingProperty : property, value));
        return style;
    }

    /// <summary>Which columns there are. They change with the width of the window.</summary>
    public void Use(IEnumerable<Column<T>> wanted)
    {
        var next = wanted.ToItems();
        var isSame = next.Select(column => (column.Name, column.Width)).SequenceEqual(columns.Select(column => (column.Name, column.Width)));
        columns = next;
        if (isSame) return;
        titles.ColumnDefinitions.Clear();
        foreach (var column in columns) titles.ColumnDefinitions.Add(new() { Width = Ui.Length(column.Width) });
        ShowTitles();
        Redraw();
    }

    public void ShowSort(object? by, bool isDescending)
    {
        if (sort == (by, isDescending)) return;
        sort = (by, isDescending);
        ShowTitles();
    }

    private void ShowTitles()
    {
        titles.Children.Clear();
        foreach (var (place, column) in columns.Index())
        {
            var isSorted = column.Sort is not null && Equals(column.Sort, sort.By);
            var text = Ui.Line(column.Name.ToUpperInvariant() + (isSorted ? sort.IsDescending ? " ↓" : " ↑" : ""), isSorted ? Look.Ink : Look.MutedSoft, 11);
            text.CharacterSpacing = 80;
            var side = column.IsNumber ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            FrameworkElement title = text;
            if (column.Sort is { } by)
            {
                var button = Ui.Bare(text, $"Sort by {column.Name}{(isSorted ? sort.IsDescending ? ", descending" : ", ascending" : "")}", () => Sorted?.Invoke(by));
                (button.Foreground, button.Height) = (isSorted ? Look.Ink : Look.MutedSoft, 24);
                title = button;
            }
            SetColumn(title.To(side), place);
            titles.Children.Add(title);
        }
    }

    private void Fill(Grid row, T item)
    {
        row.Children.Clear();
        (row.ColumnSpacing, row.VerticalAlignment, row.Height) = (Gap, VerticalAlignment.Center, rowHeight);
        if (row.ColumnDefinitions.Count != columns.Count || !row.ColumnDefinitions.Select(column => column.Width).SequenceEqual(titles.ColumnDefinitions.Select(column => column.Width)))
        {
            row.ColumnDefinitions.Clear();
            foreach (var column in columns) row.ColumnDefinitions.Add(new() { Width = Ui.Length(column.Width) });
        }
        foreach (var (place, column) in columns.Index())
        {
            var cell = column.Cell(item).Middle();
            if (column.IsNumber) cell.HorizontalAlignment = HorizontalAlignment.Right;
            SetColumn(cell, place);
            row.Children.Add(cell);
        }
    }

    public void Show(IReadOnlyList<T> wanted)
    {
        isChanging = true;
        for (var i = 0; i < wanted.Count; i++)
        {
            if (i >= rows.Count) rows.Add(wanted[i]);
            else if (!rows[i].Equals(wanted[i])) rows[i] = wanted[i];
        }
        while (rows.Count > wanted.Count) rows.RemoveAt(rows.Count - 1);
        isChanging = false;
        Pick(picked);
    }

    /// <summary>Makes the rows again, because what they show depends on more than the data.</summary>
    public void Redraw()
    {
        isChanging = true;
        (list.ItemsSource, list.ItemsSource) = (null, rows);
        isChanging = false;
        Pick(picked);
    }

    /// <summary>Marks a row without saying so to the page.</summary>
    public void Pick(object? wanted)
    {
        picked = wanted;
        isChanging = true;
        list.SelectedItem = wanted is null ? null : rows.FirstOrDefault(row => key(row).Equals(wanted));
        isChanging = false;
    }

    private static T? RowAt(object source) => source switch
    {
        ListViewItem { Content: T row } => row,
        FrameworkElement { DataContext: T row } => row,
        _ => null,
    };

    private static bool IsInButton(object source)
    {
        for (var element = source as DependencyObject; element is not null and not ListViewItem; element = VisualTreeHelper.GetParent(element))
        {
            if (element is ButtonBase) return true;
        }
        return false;
    }
}
