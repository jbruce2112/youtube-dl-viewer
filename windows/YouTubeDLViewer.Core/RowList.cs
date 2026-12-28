using System.Collections.ObjectModel;
using System.Collections.Specialized;
using System.ComponentModel;

namespace YouTubeDLViewer;

/// <summary>
/// A list on screen. <see cref="Show"/> reports small changes one at a time, so the window keeps its scroll position,
/// and a large change as one reset, so the window does not lay itself out once for every row.
/// </summary>
public sealed class RowList<T> : ObservableCollection<T>
    where T : class
{
    private const int MostSteps = 60;

    /// <summary>Makes this list the same objects, in the same order, as <paramref name="wanted"/>. Returns false when it already was.</summary>
    public bool Show(IReadOnlyList<T> wanted)
    {
        if (Items.SequenceEqual(wanted, ReferenceEqualityComparer.Instance))
        {
            return false;
        }

        if (!ShowInSteps(wanted))
        {
            Items.Clear();
            foreach (var item in wanted)
            {
                Items.Add(item);
            }

            OnPropertyChanged(new PropertyChangedEventArgs(nameof(Count)));
            OnPropertyChanged(new PropertyChangedEventArgs("Item[]"));
            OnCollectionChanged(new NotifyCollectionChangedEventArgs(NotifyCollectionChangedAction.Reset));
        }

        return true;
    }

    private bool ShowInSteps(IReadOnlyList<T> wanted)
    {
        var before = new HashSet<object>(Items, ReferenceEqualityComparer.Instance);
        var after = new HashSet<object>(wanted, ReferenceEqualityComparer.Instance);
        var removed = Items.Count(item => !after.Contains(item));
        var added = wanted.Count(item => !before.Contains(item));
        if (removed + added > MostSteps || removed == Items.Count)
        {
            return false;
        }

        var kept = Items.Where(after.Contains).ToList();
        var target = wanted.Where(before.Contains).ToList();
        if (!OneMove(kept, target, out var from, out var to))
        {
            return false;
        }

        for (var i = Count - 1; i >= 0 && removed > 0; i--)
        {
            if (!after.Contains(this[i]))
            {
                RemoveAt(i);
                removed--;
            }
        }

        if (from != to)
        {
            Move(from, to);
        }

        for (var i = 0; i < wanted.Count; i++)
        {
            if (i >= Count || !ReferenceEquals(this[i], wanted[i]))
            {
                Insert(i, wanted[i]);
            }
        }

        return true;
    }

    /// <summary>True when moving at most one item turns one order into the other. That is a row whose progress changed.</summary>
    private static bool OneMove(List<T> current, List<T> target, out int from, out int to)
    {
        from = 0;
        to = 0;
        var first = 0;
        while (first < current.Count && ReferenceEquals(current[first], target[first]))
        {
            first++;
        }

        if (first == current.Count)
        {
            return true;
        }

        var last = current.Count - 1;
        while (ReferenceEquals(current[last], target[last]))
        {
            last--;
        }

        (from, to) = ReferenceEquals(current[first], target[last]) ? (first, last) : (last, first);
        var moved = current[from];
        current.RemoveAt(from);
        current.Insert(to, moved);
        return current.SequenceEqual(target, ReferenceEqualityComparer.Instance);
    }
}
