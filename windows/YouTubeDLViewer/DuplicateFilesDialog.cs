using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace YouTubeDLViewer;

/// <summary>The files of every marked copy, with paths for the machine that holds the archive.</summary>
public sealed partial class DuplicateFilesDialog : ContentDialog
{
    private readonly LibrarySession _session;
    private readonly RemoteIndex _server;
    private readonly StackPanel _body = new() { Spacing = 12, Visibility = Visibility.Collapsed };
    private readonly ProgressRing _loading = new() { IsActive = true };
    private readonly TextBlock _summary = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBox _folder = new() { PlaceholderText = "/path/to/youtube-dl", Header = "Archive folder on the server" };
    private readonly Button _saveFolder = new() { Content = "Save Folder", VerticalAlignment = VerticalAlignment.Bottom };
    private readonly TextBlock _folderHint = new() { FontSize = 12, TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock _losing = Warning("SystemFillColorCautionBrush");
    private readonly TextBlock _skipped = Warning("TextFillColorSecondaryBrush");
    private readonly TextBlock _paths = new() { FontFamily = new FontFamily("Consolas"), IsTextSelectionEnabled = true };
    private readonly TextBlock _problem = Warning("SystemFillColorCriticalBrush");
    private readonly Button _copyPaths = new() { Content = "Copy Paths", IsEnabled = false };
    private readonly Button _copyCommands = new() { Content = "Copy rm Commands", IsEnabled = false };
    private readonly TextBlock _copied = new() { Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _rescan = new() { Content = "Rescan", HorizontalAlignment = HorizontalAlignment.Right };
    private DuplicateFileList? _list;
    private bool _busy;

    public DuplicateFilesDialog(LibrarySession session, RemoteIndex server)
    {
        _session = session;
        _server = server;
        Style = (Style)Application.Current.Resources["DefaultContentDialogStyle"];
        Resources["ContentDialogMaxWidth"] = 860.0;
        Title = "Files to Delete";
        CloseButtonText = "Done";
        DefaultButton = ContentDialogButton.Close;

        var folderRow = new Grid { ColumnSpacing = 8 };
        folderRow.ColumnDefinitions.Add(new ColumnDefinition());
        folderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        folderRow.Children.Add(_folder);
        Grid.SetColumn(_saveFolder, 1);
        folderRow.Children.Add(_saveFolder);

        _body.Children.Add(_summary);
        _body.Children.Add(folderRow);
        _body.Children.Add(_folderHint);
        _body.Children.Add(Scrolling(_losing, 70));
        _body.Children.Add(Scrolling(_skipped, 70));
        _body.Children.Add(new Border
        {
            Background = (Brush)Application.Current.Resources["ControlFillColorSecondaryBrush"],
            CornerRadius = new CornerRadius(6),
            Child = new ScrollViewer
            {
                Height = 180,
                Padding = new Thickness(8),
                HorizontalScrollMode = ScrollMode.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = _paths,
            },
        });

        var buttons = new Grid { ColumnSpacing = 8 };
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        buttons.ColumnDefinitions.Add(new ColumnDefinition());
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        FrameworkElement[] row = [_copyPaths, _copyCommands, _copied, _rescan];
        for (var i = 0; i < row.Length; i++)
        {
            Grid.SetColumn(row[i], i);
            buttons.Children.Add(row[i]);
        }

        Content = new StackPanel { Width = 780, Spacing = 12, Children = { _loading, _body, _problem, buttons } };

        ToolTipService.SetToolTip(_copyCommands, "One quoted command for each file, to paste into a shell on the server");
        ToolTipService.SetToolTip(_rescan, "Press this after you delete the files");
        _copyPaths.Click += (_, _) => Copy(_list?.Paths, "Paths copied");
        _copyCommands.Click += (_, _) => Copy(_list?.Commands, "Commands copied");
        _folder.TextChanged += (_, _) => Enable();
        _saveFolder.Click += (_, _) => Load(() => _server.SetArchiveFolder(_folder.Text));
        _rescan.Click += (_, _) =>
        {
            _session.Rescan();
            Hide();
        };
        Opened += (_, _) =>
        {
            _session.Changed += Enable;
            Load(_server.DuplicateFiles);
        };
        Closed += (_, _) => _session.Changed -= Enable;
        Enable();
    }

    private async void Load(Func<Task<DuplicateFileList>> request)
    {
        _busy = true;
        Enable();
        try
        {
            _list = await request();
            _folder.Text = _list.ArchiveFolder ?? "";
            SetText(_problem, "");
            Show(_list);
        }
        catch (StoreError ex)
        {
            SetText(_problem, ex.Message);
        }

        _busy = false;
        _copied.Text = "";
        _loading.Visibility = Visibility.Collapsed;
        Enable();
    }

    private void Show(DuplicateFileList list)
    {
        _body.Visibility = Visibility.Visible;
        _summary.Text =
            $"{list.Videos} {(list.Videos == 1 ? "video" : "videos")} and the files that belong to them: "
            + $"{list.Files} {(list.Files == 1 ? "file" : "files")}, {Format.Bytes(list.Bytes)}. "
            + "This app does not delete them. Run the commands on the server, then rescan. "
            + "Watch progress and favorites move to the copy you keep during that rescan.";
        _folderHint.Text = list.ArchiveFolder == null
            ? $"Enter the folder that is mounted as {list.ServerFolder}. It is on the left of “:{list.ServerFolder}” in compose.yaml on the server."
            : $"This folder is {list.ServerFolder} to the index server.";
        _folderHint.Opacity = list.ArchiveFolder == null ? 1 : 0.7;
        SetText(_losing, Lines("No copy of these would be left:", list.Losing));
        SetText(_skipped, Lines("Left out of the list:", list.Skipped));
        _paths.Text = list.Paths;
    }

    private void Enable()
    {
        _saveFolder.IsEnabled = !_busy && _list != null && _folder.Text.Trim() != (_list.ArchiveFolder ?? "");
        _copyPaths.IsEnabled = !_busy && _list is { CanCopy: true };
        _copyCommands.IsEnabled = _copyPaths.IsEnabled;
        _rescan.IsEnabled = !_session.IsScanning && _session.CanUseIndex;
        _rescan.Content = _session.IsScanning ? "Scanning…" : "Rescan";
    }

    private void Copy(string? text, string done)
    {
        try
        {
            ShellActions.CopyText(text ?? "");
            _copied.Text = done;
        }
        catch (COMException)
        {
            _copied.Text = "Another app is using the clipboard. Try again.";
        }
    }

    private static string Lines(string title, List<string> lines) =>
        lines.Count == 0 ? "" : title + "\n" + string.Join("\n", lines);

    private static void SetText(TextBlock block, string text)
    {
        block.Text = text;
        block.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private static TextBlock Warning(string brush) => new()
    {
        TextWrapping = TextWrapping.Wrap,
        Visibility = Visibility.Collapsed,
        Foreground = (Brush)Application.Current.Resources[brush],
    };

    private static ScrollViewer Scrolling(TextBlock block, double height) => new() { MaxHeight = height, Content = block };
}
