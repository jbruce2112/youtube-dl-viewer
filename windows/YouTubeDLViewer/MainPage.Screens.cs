using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.System;

namespace YouTubeDLViewer;

/// <summary>The library menu, Library Status, keyboard shortcuts, tags, and the choice of player.</summary>
public sealed partial class MainPage
{
    private const VirtualKey Comma = (VirtualKey)188;

    private LibraryStatusWindow? _status;
    private string _librariesShown = "";

    private void RefreshScreens()
    {
        StatusButton.IsEnabled = _session.CanUseIndex;
        LibraryButton.Visibility = _session.ServerLibraries.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        var shown = string.Join("\n", _session.ServerLibraries.Select(entry => entry.Database));
        if (shown != _librariesShown)
        {
            _librariesShown = shown;
            var menu = new MenuFlyout();
            foreach (var entry in _session.ServerLibraries)
            {
                var item = new RadioMenuFlyoutItem
                {
                    Text = LibrarySession.LibraryTitle(entry),
                    GroupName = "library",
                    Tag = entry.Database,
                };
                item.Click += (_, _) => _session.OpenLibrary(entry.Database);
                menu.Items.Add(item);
            }

            LibraryButton.Flyout = menu;
        }

        // Another library opens while this menu is still closing, so the menu stays and only its mark moves.
        foreach (var item in (LibraryButton.Flyout as MenuFlyout)?.Items.OfType<RadioMenuFlyoutItem>() ?? [])
        {
            var open = (string)item.Tag == _session.DatabaseName;
            if (item.IsChecked != open)
            {
                item.IsChecked = open;
            }
        }
    }

    private void Status_Click(object sender, RoutedEventArgs e) => ShowStatus();

    private void ShowStatus()
    {
        if (!_session.CanUseIndex)
        {
            return;
        }

        if (_status == null)
        {
            _status = new LibraryStatusWindow(_session, id =>
            {
                _session.ShowVideo(id);
                App.Window?.Activate();
            });
            _status.Closed += (_, _) => _status = null;
        }

        _status.Activate();
    }

    /// <summary>The Mac app's shortcuts, with Ctrl for Command.</summary>
    private bool HandleShortcut(KeyRoutedEventArgs e)
    {
        if (e.KeyStatus.WasKeyDown || ModifierDown(VirtualKey.Menu) || _session.OpenVisible)
        {
            return false;
        }

        var control = ModifierDown(VirtualKey.Control);
        var shift = ModifierDown(VirtualKey.Shift);
        Action? action = (e.Key, control, shift) switch
        {
            (VirtualKey.R, true, false) or (VirtualKey.F5, false, false) => _session.Rescan,
            (VirtualKey.I, true, true) => ShowStatus,
            (VirtualKey.F, true, false) => () =>
            {
                App.Window?.Activate();
                SearchBox.Focus(FocusState.Keyboard);
            },
            (Comma, true, false) => () => Settings_Click(this, new RoutedEventArgs()),
            (VirtualKey.Enter, true, false) when _session.Selection.Count > 0 => () => _ = PlaySelection([.. _session.Selection], false),
            _ => null,
        };
        if (action == null)
        {
            return false;
        }

        action();
        e.Handled = true;
        return true;
    }

    /// <summary>
    /// The details are built again after each change. If the button that was just used goes away with the focus, no key
    /// reaches this window, so the page takes the focus first.
    /// </summary>
    private void KeepFocus()
    {
        if (XamlRoot == null)
        {
            return;
        }

        for (var element = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject; element != null; element = VisualTreeHelper.GetParent(element))
        {
            if (element == DetailBody)
            {
                IsTabStop = true;
                Focus(FocusState.Programmatic);
                return;
            }
        }
    }

    private void AddCapsules(VideoDetail detail)
    {
        var row = new WrapRow();
        foreach (var capsule in TagCapsule.For(detail, _session.Collections))
        {
            if (capsule.CollectionTag is { } tag)
            {
                var button = MakeButton(capsule.Title, () => _session.ShowCollection(tag));
                button.Padding = new Thickness(10, 3, 10, 4);
                ToolTipService.SetToolTip(button, $"Show the {capsule.Title} collection");
                row.Children.Add(button);
            }
            else
            {
                row.Children.Add(new Border
                {
                    Padding = new Thickness(10, 4, 10, 5),
                    CornerRadius = new CornerRadius(12),
                    Background = (Brush)Application.Current.Resources["SubtleFillColorSecondaryBrush"],
                    Child = new TextBlock { Text = capsule.Title },
                });
            }
        }

        if (row.Children.Count > 0)
        {
            DetailBody.Children.Add(row);
        }
    }

    private void AddOpenWithMenu(IReadOnlyList<long> ids)
    {
        var menu = new MenuFlyoutSubItem { Text = "Open With" };
        foreach (var player in _session.Players.Where(player => player.Id != ExternalPlayer.SystemId))
        {
            var item = new MenuFlyoutItem { Text = player.Title };
            item.Click += (_, _) => OpenOrPlay(_session.OpenIn(player.Id, ids), ids);
            menu.Items.Add(item);
        }

        if (menu.Items.Count > 0)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
        }

        var choose = new MenuFlyoutItem { Text = "Choose App…" };
        choose.Click += (_, _) => OpenOrPlay(_session.OpenWith(WindowHandle, ids), ids);
        menu.Items.Add(choose);
        _menu.Items.Add(menu);
    }

    private void AddPlayerSetting(StackPanel panel)
    {
        var players = new ComboBox { Header = "Play with", HorizontalAlignment = HorizontalAlignment.Stretch };
        var filling = false;
        void Fill()
        {
            filling = true;
            var options = _session.Players;
            players.ItemsSource = options.Select(player => player.Title).ToList();
            players.SelectedIndex = options.ToList().FindIndex(player => player.Id == _session.PreferredPlayer);
            players.Tag = options;
            filling = false;
        }

        Fill();
        players.SelectionChanged += (_, _) =>
        {
            if (!filling && players.SelectedIndex >= 0 && players.Tag is IReadOnlyList<ExternalPlayer> options)
            {
                _session.PreferredPlayer = options[players.SelectedIndex].Id;
            }
        };
        panel.Children.Add(players);
        panel.Children.Add(MakeButton("Choose another app…", async () =>
        {
            var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.ComputerFolder };
            picker.FileTypeFilter.Add(".exe");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WindowHandle);
            if (await picker.PickSingleFileAsync() is { } file)
            {
                _session.UseCustomPlayer(file.Path);
                Fill();
            }
        }));
        panel.Children.Add(new TextBlock
        {
            Text = "Play streams the video from the index server. Open in External Player uses the app chosen here when the file is on this PC. "
                + "VLC starts at your saved place, and the app saves how far you got.",
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.75,
        });
    }
}
