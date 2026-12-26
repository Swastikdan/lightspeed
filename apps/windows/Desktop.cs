using System.IO;
using System.Net.Sockets;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace Lightspeed;

sealed partial class Desktop : Window
{
    sealed record LocalItem(string FullPath, string Name, bool Directory, long Size);
    const string RemoteDragFormat = "Lightspeed.RemoteEntries";

    readonly TextBox address = Theme.RoundedInput("Phone IP address (e.g. 192.168.1.8)", 34);
    readonly TextBox filterBox = Theme.RoundedInput("Filter files", 28);
    readonly TextBlock filterHint = new() { Text = "Filter files", Foreground = Theme.TextSubtle, FontSize = 12, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false, Margin = new Thickness(28, 0, 0, 0) };

    readonly TextBlock status = new() { Text = "", Foreground = Theme.TextMuted, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly TextBlock transferTitle = new() { Text = "", Foreground = Theme.TextPrimary, FontSize = 12.5, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly TextBlock transferMeta = new() { Text = "", Foreground = Theme.TextMuted, FontSize = 12, FontWeight = FontWeights.Medium };
    readonly TextBlock transferBytes = new() { Text = "", Foreground = Theme.TextMuted, FontSize = 12 };
    readonly TextBlock phoneTitle = new() { Text = "Android", Foreground = Theme.TextPrimary, FontSize = 13.5, FontWeight = FontWeights.SemiBold };
    readonly TextBlock localPathText = new() { Foreground = Theme.TextMuted, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock remotePathText = new() { Text = "Not connected", Foreground = Theme.TextMuted, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock localCount = new() { Foreground = Theme.TextSubtle, FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock remoteCount = new() { Foreground = Theme.TextSubtle, FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
    readonly StackPanel remoteEmpty = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 340 };
    readonly TextBlock emptyTitle = new() { Text = "Connect your Android", FontSize = 15, FontWeight = FontWeights.SemiBold, Foreground = Theme.TextPrimary, HorizontalAlignment = HorizontalAlignment.Center };
    readonly TextBlock emptyBody = new()
    {
        Text = "Open Lightspeed on Android and tap Start sharing. Connect by Wi-Fi IP to browse storage, or use Nearby to share directly.",
        FontSize = 12.5, Foreground = Theme.TextMuted, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center,
        Margin = new Thickness(0, 6, 0, 14),
    };
    readonly TextBlock pairingCodeText = new()
    {
        Visibility = Visibility.Collapsed,
        FontSize = 32, FontWeight = FontWeights.Bold, Foreground = Theme.Accent,
        HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 12),
    };
    readonly Button connectHeaderBtn = Theme.TextAction("Connect…", Theme.Accent, 12);

    readonly ListBox localEntries = new() { SelectionMode = SelectionMode.Extended, BorderThickness = new Thickness(0), Background = Brushes.White, Padding = new Thickness(10, 4, 10, 10), ItemContainerStyle = Theme.FileRowStyle() };
    readonly ListBox entries = new() { SelectionMode = SelectionMode.Extended, BorderThickness = new Thickness(0), Background = Brushes.White, Padding = new Thickness(10, 4, 10, 10), ItemContainerStyle = Theme.FileRowStyle() };
    readonly Grid bar = new() { Height = 10, Margin = new Thickness(0, 7, 0, 7) };
    readonly Border wifiBadge = Theme.PillBadge(Theme.BadgeContent(Theme.IconWifi, "Wi-Fi", Theme.PillOffFg), Theme.PillOffBg);
    readonly Border connDot = new() { Width = 7, Height = 7, CornerRadius = new CornerRadius(4), Background = Theme.TextSubtle, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock connText = new() { Text = "Connection", FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = Theme.TextPrimary, Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };

    readonly Border localDropHint = MakePaneDropHint("Drop to download to This PC");
    readonly Border remoteDropHint = MakePaneDropHint("Drop to send to Android");
    readonly Border windowDropOverlay = new()
    {
        Visibility = Visibility.Collapsed,
        IsHitTestVisible = false,
        Background = new SolidColorBrush(Color.FromArgb(0xE8, 0xF4, 0xF8, 0xFF)),
        BorderBrush = Theme.Accent,
        BorderThickness = new Thickness(2),
        CornerRadius = new CornerRadius(12),
        Margin = new Thickness(14),
    };

    readonly Border footerBorder;
    readonly Button pauseBtn;
    readonly Button stopBtn;
    readonly Button dismissBtn;
    readonly Button resumeBtn;
    readonly Button discardBtn;
    readonly CheckBox cable = new() { Content = "Use USB when available", VerticalAlignment = VerticalAlignment.Center };
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(8) };

    DropDock? dropDock;
    Point localDragStart, remoteDragStart;
    bool localDragging, remoteDragging;

    static readonly string Settings = System.IO.Path.Combine(Job.Root, "device.json");
    record Device(string Address, string Pin);
    Device? device;
    Phone? phone;
    Job? job;
    string localDir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    string folder = "";
    string phoneName = "Android";
    string lastPairingCode = "";
    readonly Stack<string> localBack = new(), localFwd = new();
    readonly Stack<string> remoteBack = new(), remoteFwd = new();
    LocalItem[] allLocal = [];
    Entry[] allRemote = [];
    readonly List<string> completed = [];
    bool busy, paused;
    CancellationTokenSource cancel = new();
    CancellationToken Token => cancel.Token;

    static string Join(string parent, string name) => parent == "" ? name : parent + "/" + name;

    static Border MakePaneDropHint(string text) => new()
    {
        Visibility = Visibility.Collapsed,
        IsHitTestVisible = false,
        Background = new SolidColorBrush(Color.FromArgb(0xD8, 0xEE, 0xF5, 0xFF)),
        BorderBrush = Theme.Accent,
        BorderThickness = new Thickness(2),
        CornerRadius = new CornerRadius(10),
        Margin = new Thickness(10),
        Child = new TextBlock
        {
            Text = text,
            FontSize = 14,
            FontWeight = FontWeights.SemiBold,
            Foreground = Theme.Accent,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        },
    };

    public Desktop()
    {
        Title = "Lightspeed";
        Width = 1040; Height = 680; MinWidth = 780; MinHeight = 480;
        Background = Brushes.White;
        FontFamily = Theme.UiFont;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        try { Icon = BitmapFrame.Create(new Uri("pack://application:,,,/Lightspeed.ico")); } catch { }

        pauseBtn = Theme.PillButton(PauseContent(), Theme.Surface, Theme.SurfaceHover, Theme.Hairline, 15, new Thickness(12, 6, 12, 6), "Pause or resume current transfer");
        pauseBtn.Click += (_, _) => { if (busy) { paused = !paused; UpdatePauseButton(); } };
        stopBtn = Theme.PillButton(new Border { Width = 9, Height = 9, CornerRadius = new CornerRadius(2), Background = Theme.StopFg },
            Theme.StopBg, Theme.StopHover, null, 15, new Thickness(0), "Stop transfer").Also(b => { b.Width = 30; b.Height = 30; });
        stopBtn.Click += (_, _) => cancel.Cancel();
        dismissBtn = Theme.IconButton(Theme.IconClose, "Dismiss", 26, 11);
        dismissBtn.Visibility = Visibility.Collapsed;
        dismissBtn.Click += (_, _) => HideTransferBar();
        resumeBtn = Theme.TextAction("Resume", Theme.Accent);
        resumeBtn.Click += async (_, _) => await Run(Resume);
        discardBtn = Theme.TextAction("Discard", Theme.StopFg);
        discardBtn.Click += async (_, _) => await Run(Discard);

        var root = new DockPanel();

        var toolbar = BuildToolbar();
        DockPanel.SetDock(toolbar, Dock.Top);
        root.Children.Add(toolbar);

        footerBorder = BuildFooter();
        footerBorder.Visibility = Visibility.Collapsed;
        DockPanel.SetDock(footerBorder, Dock.Bottom);
        root.Children.Add(footerBorder);

        var split = new Grid { Background = Brushes.White };
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 260 });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 260 });

        var leftPane = BuildLocalPane();
        Grid.SetColumn(leftPane, 0);
        split.Children.Add(leftPane);

        var divider = new Border { Background = Theme.Divider };
        Grid.SetColumn(divider, 1);
        split.Children.Add(divider);

        var rightPane = BuildRemotePane();
        Grid.SetColumn(rightPane, 2);
        split.Children.Add(rightPane);

        root.Children.Add(split);

        var shell = new Grid();
        shell.Children.Add(root);
        windowDropOverlay.Child = new StackPanel
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        }.Also(sp =>
        {
            sp.Children.Add(new Border
            {
                Width = 56, Height = 56, CornerRadius = new CornerRadius(16), Background = Theme.PillUsbBg,
                HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 12),
                Child = Theme.Icon(Theme.IconUpload, Theme.Accent, 26, 1.8),
            });
            sp.Children.Add(new TextBlock
            {
                Text = "Drop files or folders to send",
                FontSize = 16, FontWeight = FontWeights.SemiBold, Foreground = Theme.TextPrimary,
                HorizontalAlignment = HorizontalAlignment.Center,
            });
            sp.Children.Add(new TextBlock
            {
                Text = "Sends to your connected phone, or lets you pick a Nearby device",
                FontSize = 12.5, Foreground = Theme.TextMuted, Margin = new Thickness(0, 4, 0, 0),
                HorizontalAlignment = HorizontalAlignment.Center,
            });
        });
        shell.Children.Add(windowDropOverlay);
        Content = shell;

        AllowDrop = true;
        DragOver += (_, args) =>
        {
            if (args.Data.GetDataPresent(DataFormats.FileDrop))
            {
                args.Effects = DragDropEffects.Copy;
                if (!localDragging) windowDropOverlay.Visibility = Visibility.Visible;
            }
            else args.Effects = DragDropEffects.None;
            args.Handled = true;
        };
        DragLeave += (_, _) => windowDropOverlay.Visibility = Visibility.Collapsed;
        Drop += async (_, args) =>
        {
            windowDropOverlay.Visibility = Visibility.Collapsed;
            localDropHint.Visibility = Visibility.Collapsed;
            remoteDropHint.Visibility = Visibility.Collapsed;
            if (args.Data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0)
            {
                if (phone != null) await Run(() => Send(files));
                else await Pick(files);
            }
        };

        filterBox.TextChanged += (_, _) =>
        {
            filterHint.Visibility = string.IsNullOrEmpty(filterBox.Text) ? Visibility.Visible : Visibility.Collapsed;
            ApplyFilters();
        };

        ScrollViewer.SetHorizontalScrollBarVisibility(localEntries, ScrollBarVisibility.Disabled);
        ScrollViewer.SetHorizontalScrollBarVisibility(entries, ScrollBarVisibility.Disabled);

        Loaded += async (_, _) =>
        {
            SetupShell();
            RefreshLocal();
            UpdateConnectionChrome();
            UpdateJobButtons();
            try { StartNearby(); } catch (System.ComponentModel.Win32Exception ex) { nearbyStatus.Text = ex.Message; }
            EnsureDropDock();
            if (File.Exists(Job.Journal))
            {
                job = JsonSerializer.Deserialize<Job>(File.ReadAllText(Job.Journal));
                UpdateJobButtons();
                if (job != null) ShowTransferBar(active: false, text: $"{job.Files.Count} pending files · Resume or discard");
            }
            if (File.Exists(Settings))
            {
                device = JsonSerializer.Deserialize<Device>(File.ReadAllText(Settings));
                address.Text = device?.Address ?? "";
                if (!string.IsNullOrWhiteSpace(address.Text))
                    await Run(() => Connect(false));
            }
        };

        timer.Tick += async (_, _) =>
        {
            if (job?.Automatic == true && device?.Pin == job.Pin && !busy)
                await Run(async () => { if (phone == null) await Connect(false); await Resume(); });
        };
        timer.Start();
        Closed += (_, _) => { cancel.Cancel(); dropDock?.Close(); phone?.Dispose(); };
    }

    UIElement PauseContent()
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal };
        sp.Children.Add(Theme.Icon(Theme.IconPause, Theme.TextPrimary, 11, 2));
        sp.Children.Add(new TextBlock { Text = paused ? "Resume" : "Pause", Margin = new Thickness(6, 0, 0, 0), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = Theme.TextPrimary });
        return sp;
    }

    void UpdatePauseButton() => pauseBtn.Content = PauseContent();

    void UpdateJobButtons()
    {
        var vis = job != null ? Visibility.Visible : Visibility.Collapsed;
        resumeBtn.Visibility = vis;
        discardBtn.Visibility = vis;
    }

    void ShowTransferBar(bool active, string? text = null, bool showDismiss = false)
    {
        footerBorder.Visibility = Visibility.Visible;
        if (text != null) transferTitle.Text = text;
        pauseBtn.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        stopBtn.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        dismissBtn.Visibility = showDismiss ? Visibility.Visible : Visibility.Collapsed;
    }

    void HideTransferBar()
    {
        if (busy || job != null) return;
        footerBorder.Visibility = Visibility.Collapsed;
        transferTitle.Text = "";
        transferMeta.Text = "";
        transferBytes.Text = "";
        status.Text = "";
        nearbyStatus.Text = "";
        PaintProgress(0, 0);
    }

    UIElement BuildToolbar()
    {
        var border = new Border
        {
            Background = Theme.Surface,
            BorderBrush = Theme.Hairline,
            BorderThickness = new Thickness(0, 0, 0, 1),
            Padding = new Thickness(16, 10, 16, 10),
        };
        var row = new DockPanel();

        var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(right, Dock.Right);

        var searchWrap = new Grid { Width = 175, Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
        filterBox.Background = Theme.SearchBg;
        filterBox.BorderThickness = new Thickness(0);
        filterBox.Padding = new Thickness(26, 0, 8, 0);
        searchWrap.Children.Add(filterBox);
        var mag = Theme.Icon(Theme.IconSearch, Theme.TextSubtle, 12.5, 1.8);
        mag.HorizontalAlignment = HorizontalAlignment.Left;
        mag.Margin = new Thickness(9, 0, 0, 0);
        mag.IsHitTestVisible = false;
        searchWrap.Children.Add(mag);
        searchWrap.Children.Add(filterHint);
        right.Children.Add(searchWrap);

        var sendBtn = Theme.IconButton(Theme.IconUpload, "Send selected or choose files");
        sendBtn.Click += async (_, _) => await SendFromToolbar();
        right.Children.Add(sendBtn);

        var recvBtn = Theme.IconButton(Theme.IconDownload, "Receive selected Android items");
        recvBtn.Click += async (_, _) => await Run(Receive);
        right.Children.Add(recvBtn);

        var refreshBtn = Theme.IconButton(Theme.IconRefresh, "Refresh both panes");
        refreshBtn.Click += async (_, _) => { RefreshLocal(); if (phone != null) await Run(() => Browse(folder)); };
        right.Children.Add(refreshBtn);

        var nearbyBtn = Theme.IconButton(Theme.IconAntenna, "Nearby sharing (discover & send to nearby devices)");
        nearbyBtn.Click += async (_, _) => await Pick();
        right.Children.Add(nearbyBtn);

        var historyBtn = Theme.IconButton(Theme.IconClock, "Transfers");
        historyBtn.Click += (_, _) => ShowTransfers();
        historyBtn.Margin = new Thickness(0, 0, 6, 0);
        right.Children.Add(historyBtn);

        var connContent = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        connContent.Children.Add(connDot);
        connContent.Children.Add(connText);
        var connBtn = Theme.PillButton(connContent, Brushes.White, Theme.SurfaceHover, Theme.Hairline, 15, new Thickness(12, 6, 12, 6), "Connection & settings");
        connBtn.Click += (_, _) => ShowConnectionDialog();
        right.Children.Add(connBtn);
        row.Children.Add(right);

        // Left branding + Wi-Fi transport badge (plus USB only in USB_MTP builds), matching macOS
        var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        left.Children.Add(Theme.BrandMark(26));
        left.Children.Add(new TextBlock
        {
            Text = "Lightspeed",
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            Foreground = Theme.TextPrimary,
            Margin = new Thickness(10, 0, 12, 0),
            VerticalAlignment = VerticalAlignment.Center,
        });
#if USB_MTP
        left.Children.Add(Theme.PillBadge(Theme.BadgeContent(Theme.IconUsb, "USB", Theme.PillUsbFg), Theme.PillUsbBg));
        left.Children.Add(new TextBlock { Text = "+", Foreground = Theme.TextSubtle, FontSize = 12, Margin = new Thickness(6, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
#endif
        left.Children.Add(wifiBadge);

        row.Children.Add(left);
        border.Child = row;
        return border;
    }

    UIElement BuildLocalPane()
    {
        var pane = new DockPanel { AllowDrop = true };
        var header = new Border { Padding = new Thickness(18, 12, 16, 4) };
        var top = new DockPanel();
        var choose = Theme.PillButton(
            new StackPanel { Orientation = Orientation.Horizontal }.Also(sp =>
            {
                sp.Children.Add(Theme.Icon(Theme.IconFolderOutline, Theme.TextPrimary, 13.5, 1.5));
                sp.Children.Add(new TextBlock { Text = "Choose folder", FontSize = 12, Margin = new Thickness(6, 0, 0, 0), Foreground = Theme.TextPrimary });
            }),
            Brushes.Transparent, Theme.RowHover, null, 7, new Thickness(9, 4, 9, 4));
        choose.Click += (_, _) =>
        {
            var d = new OpenFolderDialog { InitialDirectory = localDir };
            if (d.ShowDialog(this) == true) NavigateLocal(d.FolderName);
        };
        DockPanel.SetDock(choose, Dock.Right);
        top.Children.Add(choose);
        var title = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        title.Children.Add(Theme.Icon(Theme.IconPc, Theme.Accent, 16, 1.6));
        title.Children.Add(new TextBlock { Text = "This PC", FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = Theme.TextPrimary, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
        top.Children.Add(title);
        header.Child = top;
        DockPanel.SetDock(header, Dock.Top);
        pane.Children.Add(header);

        var nav = new Border { Padding = new Thickness(12, 4, 18, 8), BorderBrush = Theme.Divider, BorderThickness = new Thickness(0, 0, 0, 1) };
        var navRow = new DockPanel();
        DockPanel.SetDock(localCount, Dock.Right);
        navRow.Children.Add(localCount);
        var btns = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 8, 0) };
        var bBack = Theme.IconButton(Theme.IconBack, "Back", 24, 11.5);
        bBack.Click += (_, _) => { if (localBack.Count > 0) { localFwd.Push(localDir); localDir = localBack.Pop(); RefreshLocal(); } };
        var bFwd = Theme.IconButton(Theme.IconForward, "Forward", 24, 11.5);
        bFwd.Click += (_, _) => { if (localFwd.Count > 0) { localBack.Push(localDir); localDir = localFwd.Pop(); RefreshLocal(); } };
        var bUp = Theme.IconButton(Theme.IconUp, "Parent folder", 24, 11.5);
        bUp.Click += (_, _) => { var p = System.IO.Path.GetDirectoryName(localDir); if (!string.IsNullOrEmpty(p)) NavigateLocal(p); };
        btns.Children.Add(bBack); btns.Children.Add(bFwd); btns.Children.Add(bUp);
        navRow.Children.Add(btns);
        navRow.Children.Add(localPathText);
        nav.Child = navRow;
        DockPanel.SetDock(nav, Dock.Top);
        pane.Children.Add(nav);

        // Initiate drag from This PC -> Android pane (or anywhere!)
        localEntries.PreviewMouseLeftButtonDown += (_, e) => localDragStart = e.GetPosition(localEntries);
        localEntries.MouseMove += (_, e) =>
        {
            if (e.LeftButton != MouseButtonState.Pressed || localDragging) return;
            var pos = e.GetPosition(localEntries);
            if (Math.Abs(pos.X - localDragStart.X) < SystemParameters.MinimumHorizontalDragDistance &&
                Math.Abs(pos.Y - localDragStart.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            var paths = SelectedLocalPaths();
            if (paths.Length == 0) return;
            localDragging = true;
            try
            {
                var data = new DataObject(DataFormats.FileDrop, paths);
                DragDrop.DoDragDrop(localEntries, data, DragDropEffects.Copy);
            }
            finally
            {
                localDragging = false;
                remoteDropHint.Visibility = Visibility.Collapsed;
                windowDropOverlay.Visibility = Visibility.Collapsed;
            }
        };
        localEntries.MouseDoubleClick += (_, _) =>
        {
            if (localEntries.SelectedItem is FrameworkElement { Tag: LocalItem item } && item.Directory)
                NavigateLocal(item.FullPath);
        };

        // Drop target for Android -> This PC downloads
        pane.DragOver += (_, e) =>
        {
            if (e.Data.GetDataPresent(RemoteDragFormat) && phone != null)
            {
                e.Effects = DragDropEffects.Copy;
                localDropHint.Visibility = Visibility.Visible;
                e.Handled = true;
            }
        };
        pane.DragLeave += (_, _) => localDropHint.Visibility = Visibility.Collapsed;
        pane.Drop += async (_, e) =>
        {
            localDropHint.Visibility = Visibility.Collapsed;
            if (e.Data.GetDataPresent(RemoteDragFormat) && e.Data.GetData(RemoteDragFormat) is Entry[] remoteItems && remoteItems.Length > 0)
            {
                e.Handled = true;
                await Run(() => ReceiveTo(remoteItems, localDir));
            }
        };

        var body = new Grid();
        body.Children.Add(localEntries);
        body.Children.Add(localDropHint);
        pane.Children.Add(body);
        return pane;
    }

    UIElement BuildRemotePane()
    {
        var pane = new DockPanel { AllowDrop = true };
        var header = new Border { Padding = new Thickness(18, 12, 16, 4) };
        var top = new DockPanel();
        connectHeaderBtn.Click += (_, _) => ShowConnectionDialog();
        DockPanel.SetDock(connectHeaderBtn, Dock.Right);
        top.Children.Add(connectHeaderBtn);
        var title = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        title.Children.Add(Theme.Icon(Theme.IconPhone, Theme.Accent, 15.5, 1.6));
        title.Children.Add(phoneTitle.Also(t => t.Margin = new Thickness(8, 0, 0, 0)));
        top.Children.Add(title);
        header.Child = top;
        DockPanel.SetDock(header, Dock.Top);
        pane.Children.Add(header);

        var nav = new Border { Padding = new Thickness(12, 4, 18, 8), BorderBrush = Theme.Divider, BorderThickness = new Thickness(0, 0, 0, 1) };
        var navRow = new DockPanel();
        DockPanel.SetDock(remoteCount, Dock.Right);
        navRow.Children.Add(remoteCount);
        var btns = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 8, 0) };
        var bBack = Theme.IconButton(Theme.IconBack, "Back", 24, 11.5);
        bBack.Click += async (_, _) => { if (phone != null && remoteBack.Count > 0) { remoteFwd.Push(folder); await Run(() => Browse(remoteBack.Pop(), false)); } };
        var bFwd = Theme.IconButton(Theme.IconForward, "Forward", 24, 11.5);
        bFwd.Click += async (_, _) => { if (phone != null && remoteFwd.Count > 0) { remoteBack.Push(folder); await Run(() => Browse(remoteFwd.Pop(), false)); } };
        var bUp = Theme.IconButton(Theme.IconUp, "Parent folder", 24, 11.5);
        bUp.Click += async (_, _) => { if (phone != null && folder != "") await Run(() => Browse(folder.Contains('/') ? folder[..folder.LastIndexOf('/')] : "")); };
        btns.Children.Add(bBack); btns.Children.Add(bFwd); btns.Children.Add(bUp);
        navRow.Children.Add(btns);
        navRow.Children.Add(remotePathText);
        nav.Child = navRow;
        DockPanel.SetDock(nav, Dock.Top);
        pane.Children.Add(nav);

        // Centered empty / pairing state
        remoteEmpty.Children.Add(new Border
        {
            Width = 52, Height = 52, CornerRadius = new CornerRadius(14), Background = Theme.PillUsbBg,
            HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 14),
            Child = Theme.Icon(Theme.IconPhone, Theme.Accent, 24, 1.6),
        });
        remoteEmpty.Children.Add(emptyTitle);
        remoteEmpty.Children.Add(emptyBody);
        remoteEmpty.Children.Add(pairingCodeText);
        var ctaRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
        var ctaConnect = Theme.PillButton(new TextBlock { Text = "Connect by IP", Foreground = Brushes.White, FontWeight = FontWeights.SemiBold, FontSize = 12.5 },
            Theme.Accent, new SolidColorBrush(Color.FromRgb(0x11, 0x56, 0xD4)), null, 15, new Thickness(16, 7, 16, 7));
        ctaConnect.Click += (_, _) => ShowConnectionDialog();
        var ctaNearby = Theme.PillButton(new TextBlock { Text = "Nearby devices", Foreground = Theme.TextPrimary, FontWeight = FontWeights.Medium, FontSize = 12.5 },
            Theme.Surface, Theme.SurfaceHover, Theme.Hairline, 15, new Thickness(16, 7, 16, 7));
        ctaNearby.Margin = new Thickness(8, 0, 0, 0);
        ctaNearby.Click += async (_, _) => await Pick();
        ctaRow.Children.Add(ctaConnect);
        ctaRow.Children.Add(ctaNearby);
        remoteEmpty.Children.Add(ctaRow);

        // Drag Android items -> This PC
        entries.PreviewMouseLeftButtonDown += (_, e) => remoteDragStart = e.GetPosition(entries);
        entries.MouseMove += (_, e) =>
        {
            if (e.LeftButton != MouseButtonState.Pressed || remoteDragging || phone == null) return;
            var pos = e.GetPosition(entries);
            if (Math.Abs(pos.X - remoteDragStart.X) < SystemParameters.MinimumHorizontalDragDistance &&
                Math.Abs(pos.Y - remoteDragStart.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            var items = entries.SelectedItems.OfType<FrameworkElement>().Select(fe => fe.Tag as Entry).Where(x => x != null).Cast<Entry>().ToArray();
            if (items.Length == 0) return;
            remoteDragging = true;
            try { DragDrop.DoDragDrop(entries, new DataObject(RemoteDragFormat, items), DragDropEffects.Copy); }
            finally { remoteDragging = false; localDropHint.Visibility = Visibility.Collapsed; }
        };
        entries.MouseDoubleClick += async (_, _) =>
        {
            if (entries.SelectedItem is FrameworkElement { Tag: Entry e } && e.Directory)
                await Run(() => Browse(Join(folder, e.Name)));
        };

        // Drop target for This PC / Explorer -> Android upload!
        pane.DragOver += (_, e) =>
        {
            if (e.Data.GetDataPresent(DataFormats.FileDrop))
            {
                e.Effects = DragDropEffects.Copy;
                remoteDropHint.Visibility = Visibility.Visible;
                windowDropOverlay.Visibility = Visibility.Collapsed;
                e.Handled = true;
            }
        };
        pane.DragLeave += (_, _) => remoteDropHint.Visibility = Visibility.Collapsed;
        pane.Drop += async (_, e) =>
        {
            remoteDropHint.Visibility = Visibility.Collapsed;
            windowDropOverlay.Visibility = Visibility.Collapsed;
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0)
            {
                e.Handled = true;
                if (phone != null) await Run(() => Send(files));
                else await Pick(files);
            }
        };

        var body = new Grid();
        body.Children.Add(entries);
        body.Children.Add(remoteEmpty);
        body.Children.Add(remoteDropHint);
        pane.Children.Add(body);
        return pane;
    }

    Border BuildFooter()
    {
        var border = new Border
        {
            Background = Theme.Surface,
            BorderBrush = Theme.Hairline,
            BorderThickness = new Thickness(0, 1, 0, 0),
            Padding = new Thickness(20, 12, 18, 12),
        };
        var row = new DockPanel();
        var controls = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 0, 0, 0) };
        controls.Children.Add(resumeBtn);
        controls.Children.Add(discardBtn);
        controls.Children.Add(pauseBtn);
        stopBtn.Margin = new Thickness(8, 0, 0, 0);
        controls.Children.Add(stopBtn);
        dismissBtn.Margin = new Thickness(8, 0, 0, 0);
        controls.Children.Add(dismissBtn);
        DockPanel.SetDock(controls, Dock.Right);
        row.Children.Add(controls);

        var center = new StackPanel();
        var topLine = new DockPanel();
        DockPanel.SetDock(transferMeta, Dock.Right);
        topLine.Children.Add(transferMeta);
        topLine.Children.Add(transferTitle);
        center.Children.Add(topLine);

        for (int i = 0; i < 48; i++)
        {
            bar.ColumnDefinitions.Add(new ColumnDefinition());
            var tile = new Border { Background = Theme.SegEmpty, CornerRadius = new CornerRadius(3), Margin = new Thickness(1.2, 0, 1.2, 0) };
            Grid.SetColumn(tile, i);
            bar.Children.Add(tile);
        }
        center.Children.Add(bar);

        var bottomLine = new DockPanel();
        DockPanel.SetDock(transferBytes, Dock.Right);
        bottomLine.Children.Add(transferBytes);
        var legend = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        legend.Children.Add(status);
        legend.Children.Add(nearbyStatus.Also(n =>
        {
            n.Foreground = Theme.TextMuted;
            n.FontSize = 12;
            n.Margin = new Thickness(12, 0, 0, 0);
            n.TextTrimming = TextTrimming.CharacterEllipsis;
        }));
        bottomLine.Children.Add(legend);
        center.Children.Add(bottomLine);

        row.Children.Add(center);
        border.Child = row;
        return border;
    }

    UIElement FileRow(string name, bool isDir, long size, object tag)
    {
        var row = new Grid { Tag = tag };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var icon = isDir
            ? Theme.Icon(Theme.IconFolderFilled, Theme.FolderBlue, 18, 0, fill: true)
            : Theme.Icon(Theme.IconFile, Theme.FileGray, 16, 1.5);
        Grid.SetColumn(icon, 0);
        row.Children.Add(icon);

        var nameText = new TextBlock
        {
            Text = name,
            FontSize = 13,
            Margin = new Thickness(10, 0, 12, 0),
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(nameText, 1);
        row.Children.Add(nameText);

        var sizeText = new TextBlock
        {
            Text = isDir ? "" : Theme.FormatBytes(size),
            FontSize = 12,
            Opacity = 0.72,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        Grid.SetColumn(sizeText, 2);
        row.Children.Add(sizeText);
        return row;
    }

    string[] SelectedLocalPaths() => localEntries.SelectedItems.OfType<FrameworkElement>()
        .Select(fe => fe.Tag as LocalItem).Where(x => x != null).Select(x => x!.FullPath).ToArray();

    void NavigateLocal(string path)
    {
        if (!Directory.Exists(path)) return;
        if (!string.Equals(path, localDir, StringComparison.OrdinalIgnoreCase))
        {
            localBack.Push(localDir);
            localFwd.Clear();
        }
        localDir = path;
        RefreshLocal();
    }

    void RefreshLocal()
    {
        try
        {
            var dirs = Directory.EnumerateDirectories(localDir)
                .Select(d => new LocalItem(d, System.IO.Path.GetFileName(d), true, 0));
            var files = Directory.EnumerateFiles(localDir)
                .Select(f => { var fi = new FileInfo(f); return new LocalItem(f, fi.Name, false, fi.Length); });
            allLocal = dirs.OrderBy(x => x.Name, StringComparer.OrdinalIgnoreCase)
                .Concat(files.OrderBy(x => x.Name, StringComparer.OrdinalIgnoreCase)).ToArray();
        }
        catch (Exception ex)
        {
            allLocal = [];
            ShowTransferBar(active: false, text: ex.Message, showDismiss: true);
        }
        localPathText.Text = localDir;
        ApplyFilters();
    }

    void ApplyFilters()
    {
        string q = filterBox.Text.Trim();
        var lFiltered = string.IsNullOrEmpty(q) ? allLocal : allLocal.Where(x => x.Name.Contains(q, StringComparison.OrdinalIgnoreCase)).ToArray();
        localEntries.ItemsSource = lFiltered.Select(x => FileRow(x.Name, x.Directory, x.Size, x)).ToArray();
        localCount.Text = $"{lFiltered.Length} {(lFiltered.Length == 1 ? "item" : "items")}";

        var rFiltered = string.IsNullOrEmpty(q) ? allRemote : allRemote.Where(x => x.Name.Contains(q, StringComparison.OrdinalIgnoreCase)).ToArray();
        entries.ItemsSource = rFiltered.Select(x => FileRow(x.Name, x.Directory, x.Size, x)).ToArray();
        remoteCount.Text = phone == null ? "" : $"{rFiltered.Length} {(rFiltered.Length == 1 ? "item" : "items")}";
        remoteEmpty.Visibility = phone == null ? Visibility.Visible : Visibility.Collapsed;
    }

    void UpdateConnectionChrome()
    {
        bool connected = phone != null;
        wifiBadge.Background = connected ? Theme.PillWifiBg : Theme.PillOffBg;
        wifiBadge.Child = Theme.BadgeContent(Theme.IconWifi, "Wi-Fi", connected ? Theme.PillWifiFg : Theme.PillOffFg);
        connDot.Background = connected ? Theme.Green : Theme.TextSubtle;
        connText.Text = "Connection"; // Always concise, matching macOS!
        phoneTitle.Text = connected ? phoneName : "Android";
        connectHeaderBtn.Visibility = connected ? Visibility.Collapsed : Visibility.Visible; // Never show redundant Connect once connected!
        remotePathText.Text = connected
            ? (folder == "" ? "Shared storage" : "Shared storage  ›  " + folder.Replace("/", "  ›  "))
            : "Not connected";
        remoteEmpty.Visibility = connected ? Visibility.Collapsed : Visibility.Visible;
        if (connected)
        {
            pairingCodeText.Visibility = Visibility.Collapsed;
            lastPairingCode = "";
        }
        dropDock?.UpdateState();
    }

    void EnsureDropDock()
    {
        if (dropDock != null) return;
        dropDock = new DropDock(
            this,
            () => phone != null ? phoneName : null,
            async files =>
            {
                if (phone != null) await Run(() => Send(files));
                else { ShowApp(); await Pick(files); }
            },
            ShowApp);
        // Hidden by default — watches drag proximity near the top center of the screen.
        dropDock.StartWatching();
    }

    void ToggleDropDock()
    {
        EnsureDropDock();
        dropDock!.SetPinned(!dropDock.IsPinned);
    }

    async Task SendFromToolbar()
    {
        var selected = SelectedLocalPaths();
        if (selected.Length > 0)
        {
            if (phone != null) await Run(() => Send(selected));
            else await Pick(selected);
            return;
        }
        var dialog = new OpenFileDialog { Multiselect = true, InitialDirectory = localDir };
        if (dialog.ShowDialog(this) == true)
        {
            if (phone != null) await Run(() => Send(dialog.FileNames));
            else await Pick(dialog.FileNames);
        }
    }

    void ShowConnectionDialog()
    {
        var panel = new StackPanel { Margin = new Thickness(24) };
        var modal = new Window
        {
            Owner = this,
            Title = "Connection",
            Background = Brushes.White,
            FontFamily = Theme.UiFont,
            Width = 480,
            SizeToContent = SizeToContent.Height,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
        };
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 10) }.Also(sp =>
        {
            sp.Children.Add(Theme.Icon(Theme.IconWifi, Theme.Accent, 20, 1.8));
            sp.Children.Add(new TextBlock
            {
                Text = phone != null ? $"Connected to {phoneName}" : "Connect your Android",
                FontSize = 19, FontWeight = FontWeights.SemiBold, Foreground = Theme.TextPrimary, Margin = new Thickness(10, 0, 0, 0),
            });
        }));
        panel.Children.Add(new TextBlock
        {
            Text = phone != null
                ? "Drag files between This PC and Android, or drop onto the floating drop dock to send directly."
                : "Tap Start sharing in Lightspeed on Android, then enter the phone's Wi-Fi IP address shown on screen. Match the pairing code on both devices the first time.",
            FontSize = 12.5, Foreground = Theme.TextMuted, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 14),
        });
        panel.Children.Add(new TextBlock { Text = "Wi-Fi address", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = Theme.TextPrimary, Margin = new Thickness(0, 0, 0, 5) });
        var ipInput = Theme.RoundedInput("192.168.1.8", 34);
        ipInput.Text = address.Text;
        panel.Children.Add(ipInput);
#if USB_MTP
        panel.Children.Add(cable.Also(c => c.Margin = new Thickness(0, 12, 0, 0)));
#endif

        panel.Children.Add(new Border { Height = 1, Background = Theme.Divider, Margin = new Thickness(0, 18, 0, 14) });
        panel.Children.Add(new TextBlock { Text = "Windows integration", FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = Theme.TextPrimary, Margin = new Thickness(0, 0, 0, 8) });

        var dockToggle = new CheckBox
        {
            Content = "Always show floating drop dock (off = auto-reveal on drag)",
            IsChecked = dropDock?.IsPinned == true,
            FontSize = 12.5, Foreground = Theme.TextPrimary, Margin = new Thickness(0, 0, 0, 6),
        };
        dockToggle.Click += (_, _) => { ToggleDropDock(); dockToggle.IsChecked = dropDock?.IsPinned == true; };
        panel.Children.Add(dockToggle);

        var sendToPath = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.SendTo), "Lightspeed.lnk");
        var sendToToggle = new CheckBox
        {
            Content = "Explorer → Send to → Lightspeed",
            IsChecked = File.Exists(sendToPath),
            FontSize = 12.5, Foreground = Theme.TextPrimary, Margin = new Thickness(0, 0, 0, 6),
        };
        sendToToggle.Click += (_, _) => { ToggleSendToShortcut(sendToPath); sendToToggle.IsChecked = File.Exists(sendToPath); };
        panel.Children.Add(sendToToggle);

        var startupToggle = new CheckBox
        {
            Content = "Start Lightspeed when I sign in",
            IsChecked = IsStartupEnabled(),
            FontSize = 12.5, Foreground = Theme.TextPrimary, Margin = new Thickness(0, 0, 0, 8),
        };
        startupToggle.Click += (_, _) => { ToggleStartup(); startupToggle.IsChecked = IsStartupEnabled(); };
        panel.Children.Add(startupToggle);

        var linksRow = new WrapPanel { Margin = new Thickness(0, 2, 0, 0) };
        var netBtn = Theme.TextAction("Windows Wi-Fi settings", Theme.Accent, 12);
        netBtn.Click += (_, _) => System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-settings:network-wifi") { UseShellExecute = true });
        var dlBtn = Theme.TextAction("Open Downloads", Theme.TextMuted, 12);
        dlBtn.Click += (_, _) => System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe", System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads")) { UseShellExecute = true });
        linksRow.Children.Add(netBtn);
        linksRow.Children.Add(dlBtn);
        panel.Children.Add(linksRow);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 16, 0, 0) };
        if (phone != null)
        {
            var btnDisconnect = Theme.PillButton(new TextBlock { Text = "Disconnect", FontSize = 12.5, Foreground = Theme.StopFg }, Theme.StopBg, Theme.StopHover, null, 15, new Thickness(14, 7, 14, 7));
            btnDisconnect.Click += (_, _) =>
            {
                phone?.Dispose();
                phone = null;
                allRemote = [];
                folder = "";
                UpdateConnectionChrome();
                ApplyFilters();
                modal.Close();
            };
            actions.Children.Add(btnDisconnect);
        }
        else
        {
            var btnPair = Theme.PillButton(new TextBlock { Text = "Pair new phone", FontSize = 12.5, Foreground = Theme.TextPrimary }, Theme.Surface, Theme.SurfaceHover, Theme.Hairline, 15, new Thickness(14, 7, 14, 7));
            btnPair.Click += async (_, _) => { address.Text = ipInput.Text.Trim(); modal.Close(); await Run(() => Connect(true)); };
            actions.Children.Add(btnPair);
        }
        var btnCancel = Theme.PillButton(new TextBlock { Text = "Close", FontSize = 12.5, Foreground = Theme.TextPrimary }, Brushes.White, Theme.SurfaceHover, Theme.Hairline, 15, new Thickness(14, 7, 14, 7));
        btnCancel.Margin = new Thickness(8, 0, 0, 0);
        btnCancel.Click += (_, _) => modal.Close();
        actions.Children.Add(btnCancel);

        var btnConnect = Theme.PillButton(new TextBlock { Text = phone != null ? "Reconnect" : "Connect", FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = Brushes.White }, Theme.Accent, new SolidColorBrush(Color.FromRgb(0x11, 0x56, 0xD4)), null, 15, new Thickness(16, 7, 16, 7));
        btnConnect.Margin = new Thickness(8, 0, 0, 0);
        btnConnect.IsDefault = true;
        btnConnect.Click += async (_, _) => { address.Text = ipInput.Text.Trim(); modal.Close(); await Run(() => Connect(false)); };
        actions.Children.Add(btnConnect);
        panel.Children.Add(actions);

        modal.Content = panel;
        modal.ShowDialog();
    }

    void ShowTransfers()
    {
        var panel = new StackPanel { Margin = new Thickness(22) };
        panel.Children.Add(new TextBlock
        {
            Text = job == null ? "No pending transfers" : $"{(busy ? "Active" : "Waiting")} · {job.Files.Count} files",
            FontSize = 17, FontWeight = FontWeights.SemiBold, Foreground = Theme.TextPrimary,
        });
        if (!string.IsNullOrEmpty(status.Text))
            panel.Children.Add(new TextBlock { Text = status.Text, TextWrapping = TextWrapping.Wrap, FontSize = 12.5, Foreground = Theme.TextMuted, Margin = new Thickness(0, 6, 0, 8) });
        if (job != null)
            foreach (var item in job.Files.Take(10))
                panel.Children.Add(new TextBlock { Text = item.Remote, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 2, 0, 2) });
        if (completed.Count > 0)
            panel.Children.Add(new TextBlock { Text = "Recently completed", FontSize = 15, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 16, 0, 8) });
        foreach (string path in completed)
        {
            var button = Theme.PillButton(new TextBlock { Text = System.IO.Path.GetFileName(path), FontSize = 12.5 },
                Theme.Surface, Theme.SurfaceHover, null, 8, new Thickness(10, 6, 10, 6));
            button.HorizontalContentAlignment = HorizontalAlignment.Left;
            button.Margin = new Thickness(0, 2, 0, 2);
            button.Click += (_, _) =>
            {
                if (File.Exists(path))
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe")
                    { Arguments = $"/select,\"{path}\"", UseShellExecute = true });
            };
            panel.Children.Add(button);
        }
        new Window
        {
            Owner = this, Title = "Transfers", Background = Brushes.White, FontFamily = Theme.UiFont,
            Content = new ScrollViewer { Content = panel }, Width = 440, Height = 380,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
        }.ShowDialog();
    }

    async Task Run(Func<Task> action)
    {
        if (busy) return;
        busy = true;
        cancel.Dispose();
        cancel = new();
        try { await action(); }
        catch (Exception ex)
        {
            bool transient = ex is SocketException or LinkLost ||
                ex is IOException && ex.InnerException is SocketException ||
                ex is OperationCanceledException && !Token.IsCancellationRequested;
            if (transient || ex is OperationCanceledException || ex is InvalidOperationException && phone != null)
            { phone?.Dispose(); phone = null; UpdateConnectionChrome(); }
            bool retry = transient && job != null && device?.Pin == job.Pin && job.Automatic;
            if (!retry && job != null)
            {
                job = job with { Automatic = false };
                try { job.Save(); } catch (IOException) { ShowTransferBar(false, "Could not save progress.", true); return; }
            }
            UpdateJobButtons();
            string message = retry ? "Progress saved. Waiting for your phone…" :
                Token.IsCancellationRequested ? "Stopped. Reconnect and resume when ready." : ex.Message;

            if (phone == null && message.Contains("Approve", StringComparison.OrdinalIgnoreCase))
            {
                emptyTitle.Text = "Approve on your phone";
                emptyBody.Text = string.IsNullOrEmpty(lastPairingCode)
                    ? message
                    : "Approve Lightspeed on your phone only if it shows this code, then click Connect by IP again.";
                if (!string.IsNullOrEmpty(lastPairingCode))
                {
                    pairingCodeText.Text = lastPairingCode;
                    pairingCodeText.Visibility = Visibility.Visible;
                }
            }
            else
            {
                status.Text = message;
                ShowTransferBar(false, message, showDismiss: true);
            }
        }
        finally { busy = paused = false; UpdatePauseButton(); }
    }

    Phone Link => phone ?? throw new InvalidOperationException("Connect your phone first.");

    async Task Connect(bool pair)
    {
        string ip = address.Text.Trim();
        if (string.IsNullOrEmpty(ip)) return;
        if (!pair && device == null) pair = true;
        emptyTitle.Text = "Connecting…";
        emptyBody.Text = $"Contacting {ip}…";
        pairingCodeText.Visibility = Visibility.Collapsed;
        phone?.Dispose();
        phone = new Phone(Credentials.Get, Credentials.Set);
        try
        {
            await Link.Connect(ip, pair ? null : device!.Pin, text =>
            {
                if (!string.IsNullOrEmpty(phone.PairingCode))
                {
                    lastPairingCode = phone.PairingCode;
                    pairingCodeText.Text = lastPairingCode;
                    pairingCodeText.Visibility = Visibility.Visible;
                    emptyTitle.Text = "Approve on your phone";
                    emptyBody.Text = "Match this code on your phone screen to pair.";
                }
                if (text.StartsWith("Connected to ")) phoneName = text["Connected to ".Length..];
            }, Token);
        }
        catch { phone.Dispose(); phone = null; UpdateConnectionChrome(); throw; }
        if (job != null && job.Pin != Link.Pin)
            throw new InvalidOperationException("Reconnect the original phone to finish the pending transfer.");
        if (Link.Trusted)
        {
            device = new Device(ip, Link.Pin);
            Directory.CreateDirectory(Job.Root);
            File.WriteAllText(Settings, JsonSerializer.Serialize(device));
        }
        remoteBack.Clear();
        remoteFwd.Clear();
        UpdateConnectionChrome();
        await Browse("", false);
        // Do NOT show the bottom transfer bar on connect — keep it clean like macOS!
        if (job != null) ShowTransferBar(false, $"{job.Files.Count} pending files · Resume or discard");
        else HideTransferBar();
        UpdateJobButtons();
    }

    async Task Browse(string path, bool pushHistory = true)
    {
        if (pushHistory && path != folder) { remoteBack.Push(folder); remoteFwd.Clear(); }
        allRemote = await Link.List(path, Token);
        folder = path;
        UpdateConnectionChrome();
        ApplyFilters();
    }

    void Ready()
    {
        if (job != null) throw new IOException("Resume or discard the current transfer first.");
        ShowTransferBar(active: true, text: "Preparing files…");
    }

    async Task Send(string[] paths)
    {
        Ready();
        var files = new List<Item>();
        async Task Collect(string local, string parent)
        {
            Token.ThrowIfCancellationRequested();
            var attr = File.GetAttributes(local);
            if (attr.HasFlag(FileAttributes.ReparsePoint)) throw new InvalidOperationException("Links cannot be transferred.");
            var remote = Join(parent, System.IO.Path.GetFileName(local));
            if (Directory.Exists(local))
            {
                await Link.Call("mkdir", Token, remote);
                foreach (var child in Directory.EnumerateFileSystemEntries(local)) await Collect(child, remote);
            }
            else files.Add(new Item(local, remote, new FileInfo(local).Length, await Item.LocalHash(local, Token), Guid.NewGuid()));
        }
        foreach (var path in paths) await Collect(path, folder);
        job = new Job(Link.Pin, true, files, Link.Trusted);
        UpdateJobButtons();
        await Resume();
    }

    async Task Receive()
    {
        if (phone == null) return;
        var selected = entries.SelectedItems.OfType<FrameworkElement>()
            .Select(fe => fe.Tag as Entry).Where(x => x != null).Cast<Entry>().ToArray();
        if (selected.Length == 0) return;
        var dialog = new OpenFolderDialog { InitialDirectory = localDir };
        if (dialog.ShowDialog(this) != true) return;
        await ReceiveTo(selected, dialog.FolderName);
    }

    async Task ReceiveTo(Entry[] selected, string destination)
    {
        Ready();
        var files = new List<Item>();
        async Task Collect(Entry item, string parent, string dest)
        {
            string local = System.IO.Path.Combine(dest, item.Name), remote = Join(parent, item.Name);
            if (System.IO.Path.Exists(local)) throw new IOException($"Already exists: {local}");
            if (item.Directory)
            {
                Directory.CreateDirectory(local);
                foreach (var child in await Link.List(remote, Token)) await Collect(child, remote, local);
            }
            else files.Add(new Item(local, remote, item.Size, await Item.RemoteHash(Link, remote, Token), Guid.NewGuid()));
        }
        foreach (var item in selected) await Collect(item, folder, destination);
        job = new Job(Link.Pin, false, files, Link.Trusted);
        UpdateJobButtons();
        await Resume();
    }

    async Task Resume()
    {
        if (job == null) return;
        if (Link.Pin != job.Pin) throw new InvalidOperationException("Reconnect the original phone.");
        job = job with { Automatic = Link.Trusted };
        job.Save();
        ShowTransferBar(active: true);
        long total = job.Files.Sum(f => f.Size), done = 0, usb = 0;
        int index = 0;
        var elapsed = System.Diagnostics.Stopwatch.StartNew();
        Cable? volume = null;
        if (cable.IsChecked == true) { try { volume = await Cable.Find(Link.Marker); } catch { volume = null; } }
        foreach (var item in job.Files)
        {
            long wired = 0;
            transferTitle.Text = System.IO.Path.GetFileName(item.Remote);
            await item.Copy(Link, job.Upload, volume, (bytes, viaUsb) =>
            {
                wired = viaUsb;
                long current = done + bytes;
                double fraction = total == 0 ? (index + 1.0) / job.Files.Count : (double)current / total;
                if (index + 1 == job.Files.Count) fraction = Math.Min(0.99, fraction);
                double rate = current / Math.Max(0.001, elapsed.Elapsed.TotalSeconds);
                string eta = elapsed.Elapsed.TotalSeconds < 1 || rate == 0 ? "" :
                    $"{rate / 1e6:F1} MB/s   {Math.Max(0, (total - current) / rate):N0}s left   ";
                transferMeta.Text = $"{eta}{fraction:P0}";
                transferBytes.Text = $"{Theme.FormatBytes(current)} / {Theme.FormatBytes(total)}";
                status.Text = usb + viaUsb > 0
                    ? $"USB {Theme.FormatBytes(usb + viaUsb)}  ·  Wi-Fi {Theme.FormatBytes(Math.Max(0, current - usb - viaUsb))}"
                    : $"Wi-Fi {Theme.FormatBytes(current)}  ·  {index + 1} of {job.Files.Count}";
                PaintProgress(fraction, (double)(usb + viaUsb) / Math.Max(1, current));
            }, async () => { while (paused) await Task.Delay(100, Token); }, Token);
            completed.Remove(item.Local);
            completed.Insert(0, item.Local);
            if (completed.Count > 10) completed.RemoveAt(10);
            done += item.Size; usb += wired; index++;
        }
        if (index > 0) PaintProgress(1, done > 0 ? (double)usb / done : 0);
        File.Delete(Job.Journal);
        job = null;
        UpdateJobButtons();
        ShowTransferBar(active: false, text: $"Completed · {index} {(index == 1 ? "file" : "files")}", showDismiss: true);
        transferMeta.Text = "100%";
        transferBytes.Text = Theme.FormatBytes(done);
        status.Text = usb > 0 ? $"USB {Theme.FormatBytes(usb)}  ·  Wi-Fi {Theme.FormatBytes(done - usb)}" : $"Wi-Fi {Theme.FormatBytes(done)}";
        RefreshLocal();
        await Browse(folder, false);
    }

    async Task Discard()
    {
        if (job == null || MessageBox.Show("Discard saved progress and partial files?", "Lightspeed",
            MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
        foreach (var item in job.Files)
        {
            if (!job.Upload) File.Delete(item.Temp);
            else
            {
                if (Link.Pin != job.Pin) throw new InvalidOperationException("Reconnect the original phone.");
                if ((await Link.List(item.Folder, Token)).Any(e => !e.Directory && e.Name == item.Part.Split('/').Last()))
                    await Link.Call("remove", Token, item.Part);
            }
        }
        File.Delete(Job.Journal); job = null;
        UpdateJobButtons();
        HideTransferBar();
    }
}
