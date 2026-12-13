//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Collections.ObjectModel;
using System.Globalization;
using Mad.Designer.Windows.Engine;
using Mad.Designer.Windows.Infrastructure;
using Mad.Designer.Windows.Models;

namespace Mad.Designer.Windows.ViewModels;

/// <summary>What the user decided for one abandoned recovery session.</summary>
public enum RecoveryDecision
{
    /// <summary>Nothing yet: the session stays available for a later launch.</summary>
    Later,
    /// <summary>The user asked to open the recovered work.</summary>
    Recover,
    /// <summary>The user discarded the session; the engine removed its checkpoints.</summary>
    Discarded,
}

/// <summary>One abandoned session in the recovery offer, with its own independent
/// Recover / Discard / Decide Later choice.  A settled item keeps its decision until
/// the dialog closes; a failed discard shows the engine's message and stays actionable.</summary>
public sealed class RecoveryOfferItem : ObservableObject
{
    private RecoveryDecision _decision = RecoveryDecision.Later;
    private string? _error;

    public RecoveryOfferItem(RecoverySessionInfo session)
    {
        Session = session;
    }

    public RecoverySessionInfo Session { get; }

    public string Name => string.IsNullOrWhiteSpace(Session.Name) ? "Untitled" : Session.Name;

    /// <summary>The saved document this work belongs to, or an empty string for work
    /// that was never saved.  Shown as-is; it is a local path, not a caption.</summary>
    public string SourceText => Session.SourcePath ?? "";

    /// <summary>When the checkpoint was written and how large it is, on one line.</summary>
    public string DetailText
    {
        get
        {
            string when = Session.UpdatedAt == DateTimeOffset.MinValue
                ? ""
                : Session.UpdatedAt.ToLocalTime().ToString("g", CultureInfo.CurrentCulture);
            string size = FormatBytes(Session.Bytes);
            return when.Length == 0 ? size : $"{when} · {size}";
        }
    }

    public RecoveryDecision Decision
    {
        get => _decision;
        private set
        {
            if (!Set(ref _decision, value)) return;
            OnPropertyChanged(nameof(IsRecovered));
            OnPropertyChanged(nameof(IsDiscarded));
            OnPropertyChanged(nameof(IsSettled));
            OnPropertyChanged(nameof(CanDecide));
        }
    }

    public bool IsRecovered => _decision == RecoveryDecision.Recover;
    public bool IsDiscarded => _decision == RecoveryDecision.Discarded;
    public bool IsSettled => _decision != RecoveryDecision.Later;

    /// <summary>Discard is final for this dialog; Recover and Later remain a choice
    /// until the user closes it.</summary>
    public bool CanDecide => _decision != RecoveryDecision.Discarded;

    public string? Error
    {
        get => _error;
        private set
        {
            if (Set(ref _error, value)) OnPropertyChanged(nameof(HasError));
        }
    }

    public bool HasError => !string.IsNullOrEmpty(_error);

    internal void MarkRecovered()
    {
        if (!CanDecide) return;
        Error = null;
        Decision = RecoveryDecision.Recover;
    }

    internal void MarkLater()
    {
        if (!CanDecide) return;
        Error = null;
        Decision = RecoveryDecision.Later;
    }

    internal void MarkDiscarded() => Decision = RecoveryDecision.Discarded;

    internal void ReportDiscardFailure(string message) => Error = message;

    private static string FormatBytes(long bytes)
    {
        if (bytes < 1024) return $"{bytes} B";
        double value = bytes;
        foreach (string unit in new[] { "KB", "MB", "GB" })
        {
            value /= 1024;
            if (value < 1024) return $"{value:0.#} {unit}";
        }
        return $"{value:0.#} TB";
    }
}

/// <summary>The recovery offer presented at launch.  Every abandoned session carries
/// its own decision, so one report's recovery never silently replaces another and a
/// discard removes only the session the user chose.  A live session is never offered.</summary>
public sealed class RecoveryOfferViewModel : ObservableObject
{
    private readonly EngineService _engine;

    public RecoveryOfferViewModel(EngineService engine, IReadOnlyList<RecoverySessionInfo> sessions)
    {
        _engine = engine;
        Items = new ObservableCollection<RecoveryOfferItem>(
            sessions.Select(session => new RecoveryOfferItem(session)));
        foreach (RecoveryOfferItem item in Items)
        {
            item.PropertyChanged += (_, args) =>
            {
                if (args.PropertyName == nameof(RecoveryOfferItem.Decision))
                {
                    OnPropertyChanged(nameof(CloseText));
                }
            };
        }
    }

    public ObservableCollection<RecoveryOfferItem> Items { get; }

    public string Title => Localizer.Get("Recovery.Title");

    public string Message => Localizer.Format("Recovery.Message", Items.Count);

    /// <summary>The dialog's close action names what closing will do.  While a session is
    /// marked Recover, closing opens it; with no marked session it leaves them for later.</summary>
    public string CloseText => Items.Any(item => item.IsRecovered)
        ? Localizer.Get("Recovery.OpenSelected")
        : Localizer.Get("Recovery.Later");

    /// <summary>The sessions the user asked to recover, in listing order.</summary>
    public IReadOnlyList<RecoveryOfferItem> Recovered
        => Items.Where(item => item.Decision == RecoveryDecision.Recover).ToList();

    public void ChooseRecover(RecoveryOfferItem item) => item.MarkRecovered();

    /// <summary>Leaves one session for a later launch (the default).</summary>
    public void ChooseLater(RecoveryOfferItem item) => item.MarkLater();

    /// <summary>Discards exactly one session.  Live work is refused by the engine;
    /// that failure is shown on the item rather than swallowed or retried as a bulk
    /// discard.</summary>
    public async Task<bool> ChooseDiscardAsync(RecoveryOfferItem item)
    {
        if (!item.CanDecide) return false;
        try
        {
            await _engine.RecoveryDiscardAsync(item.Session.Session);
            item.MarkDiscarded();
            return true;
        }
        catch (Exception exception)
        {
            item.ReportDiscardFailure(exception.Message);
            return false;
        }
    }
}
