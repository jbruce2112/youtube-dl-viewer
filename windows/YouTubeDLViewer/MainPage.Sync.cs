using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace YouTubeDLViewer;

public sealed partial class MainPage
{
    private bool _askingAboutMissing;

    private string SubfolderNote => _session.ServerKeepsSubfolders
        ? "Kept on the index server for every app. Applies from the next rescan."
        : "Applies the next time you rescan.";

    private void Window_Activated(object sender, WindowActivatedEventArgs args)
    {
        if (args.WindowActivationState != WindowActivationState.Deactivated)
        {
            _session.WindowActivated();
        }
    }

    /// <summary>Asks once for each rescan that kept missing videos.</summary>
    private async void AskAboutMissingVideos()
    {
        if (_askingAboutMissing || _session.MissingVideos is not int count)
        {
            return;
        }

        _askingAboutMissing = true;
        try
        {
            // Only one dialog can be open at a time, and Settings may be.
            while (DialogIsOpen())
            {
                await Task.Delay(300);
            }

            if (XamlRoot == null || _session.MissingVideos != count)
            {
                return;
            }

            var dialog = new ContentDialog
            {
                Title = $"{DisplayFormat.Decimal(count)} Videos Are Missing",
                Content = new TextBlock
                {
                    Text = "Their files are not in the archive folder, so the library kept them. If a drive isn't mounted on the "
                        + "server, keep them, mount it, and rescan. Removing them also removes their watch progress and favorites.",
                    TextWrapping = TextWrapping.Wrap,
                },
                PrimaryButtonText = "Remove from Library",
                CloseButtonText = "Keep Them",
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = XamlRoot,
            };
            var answer = await dialog.ShowAsync();
            if (_session.MissingVideos != count)
            {
                return;
            }

            if (answer == ContentDialogResult.Primary)
            {
                _session.RemoveMissingVideos();
            }
            else
            {
                _session.KeepMissingVideos();
            }
        }
        finally
        {
            _askingAboutMissing = false;
        }
    }

    private bool DialogIsOpen() =>
        XamlRoot is { } root && VisualTreeHelper.GetOpenPopupsForXamlRoot(root).Any(popup => popup.Child is ContentDialog);
}
