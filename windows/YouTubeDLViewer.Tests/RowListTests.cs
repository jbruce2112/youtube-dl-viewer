using System.Collections.Specialized;

namespace YouTubeDLViewer.Tests;

public class RowListTests
{
    private static readonly string[] Names = Enumerable.Range(0, 200).Select(index => "row " + index).ToArray();

    private static (List<NotifyCollectionChangedAction> Actions, RowList<string> Rows) Listed(IEnumerable<string> start)
    {
        var rows = new RowList<string>();
        rows.Show(start.ToList());
        var actions = new List<NotifyCollectionChangedAction>();
        rows.CollectionChanged += (_, change) => actions.Add(change.Action);
        return (actions, rows);
    }

    [Fact]
    public void TheSameListReportsNothing()
    {
        var (actions, rows) = Listed(Names);
        Assert.False(rows.Show(Names));
        Assert.Empty(actions);
    }

    [Fact]
    public void ASmallChangeKeepsTheOtherRows()
    {
        var (actions, rows) = Listed(Names[..100]);
        var wanted = Names[..100].Where(name => name != Names[5]).Prepend(Names[150]).Append(Names[151]).ToList();
        Assert.True(rows.Show(wanted));
        Assert.Equal(wanted, rows);
        Assert.Equal(
            [NotifyCollectionChangedAction.Remove, NotifyCollectionChangedAction.Add, NotifyCollectionChangedAction.Add],
            actions);
    }

    [Theory]
    [InlineData(3, 40)]
    [InlineData(40, 3)]
    [InlineData(3, 4)]
    [InlineData(0, 99)]
    public void OneRowThatChangesPlaceIsMoved(int from, int to)
    {
        var (actions, rows) = Listed(Names[..100]);
        var wanted = Names[..100].ToList();
        wanted.RemoveAt(from);
        wanted.Insert(to, Names[from]);
        Assert.True(rows.Show(wanted));
        Assert.Equal(wanted, rows);
        Assert.Equal([NotifyCollectionChangedAction.Move], actions);
    }

    [Fact]
    public void ANewOrderAndANewListAreOneReset()
    {
        var (actions, rows) = Listed(Names[..100]);
        rows.Show(Names[..100].Reverse().ToList());
        rows.Show(Names[100..]);
        rows.Show([]);
        Assert.Empty(rows);
        Assert.Equal(Enumerable.Repeat(NotifyCollectionChangedAction.Reset, 3), actions);
    }
}
