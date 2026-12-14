//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Windows;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.ViewModels;

namespace Mad.Designer.Windows.Views;

/// <summary>The launch-time recovery offer.  Each row settles independently: Recover
/// marks the session for opening after the dialog closes, Discard removes only that
/// session, and Later leaves it for the next launch.  Closing the window keeps the
/// current choices, so the window's own close behaves like Later for the rest.</summary>
public partial class RecoveryWindow : Window
{
    public RecoveryWindow()
    {
        InitializeComponent();
        WindowSizing.FitToWorkArea(this);
    }

    private void Recover_Click(object sender, RoutedEventArgs e)
    {
        if (ItemFor(sender) is { } item) Offer.ChooseRecover(item);
    }

    private async void Discard_Click(object sender, RoutedEventArgs e)
    {
        if (ItemFor(sender) is { } item) await Offer.ChooseDiscardAsync(item);
    }

    private void ItemLater_Click(object sender, RoutedEventArgs e)
    {
        if (ItemFor(sender) is { } item) Offer.ChooseLater(item);
    }

    private void Later_Click(object sender, RoutedEventArgs e) => Close();

    private RecoveryOfferViewModel Offer
        => DataContext as RecoveryOfferViewModel ?? throw new InvalidOperationException("recovery offer is not bound");

    private static RecoveryOfferItem? ItemFor(object sender)
        => (sender as FrameworkElement)?.DataContext as RecoveryOfferItem;
}
