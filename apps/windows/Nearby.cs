using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Lightspeed;

sealed partial class Desktop
{
    record Peer(string ID, string Name, string IP, bool Known, bool Online);
    record Notice(string Type, string? Text, string? ID, Peer[]? Peers, long Done, long Total, bool Hidden, string Local);
    readonly Process nearby = new();
    readonly Dictionary<string, string> pending = [];
    readonly TextBlock nearbyStatus = new() { TextWrapping = TextWrapping.Wrap };
    readonly Dictionary<string,string> syncs = [];
    Peer[] peers = [];
    bool hidden;
    string local = "";
    Action? updatePicker;

    static string ResolveNearbyBinary()
    {
        string sidecar = Path.Combine(AppContext.BaseDirectory, "nearby.exe");
        if (File.Exists(sidecar)) return sidecar;

        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("Lightspeed.nearby.exe")
            ?? throw new FileNotFoundException("Embedded Nearby service is missing.");
        string runtimeDir = Path.Combine(Job.Root, "runtime");
        Directory.CreateDirectory(runtimeDir);
        string target = Path.Combine(runtimeDir, "nearby.exe");

        byte[] expectedHash;
        using (var hasher = SHA256.Create())
            expectedHash = hasher.ComputeHash(stream);
        stream.Position = 0;

        bool upToDate = false;
        if (File.Exists(target))
        {
            using var existing = File.OpenRead(target);
            upToDate = existing.Length == stream.Length && SHA256.HashData(existing).AsSpan().SequenceEqual(expectedHash);
        }
        if (!upToDate)
        {
            string temp = target + ".new";
            using (var output = File.Create(temp)) stream.CopyTo(output);
            File.Move(temp, target, overwrite: true);
        }

        string dllSource = Path.Combine(AppContext.BaseDirectory, "transfer.dll");
        if (!File.Exists(dllSource))
            throw new FileNotFoundException("Native transfer library (transfer.dll) is missing.", dllSource);
        string dllTarget = Path.Combine(runtimeDir, "transfer.dll");
        bool dllUpToDate = false;
        if (File.Exists(dllTarget))
        {
            using var src = File.OpenRead(dllSource);
            using var dst = File.OpenRead(dllTarget);
            dllUpToDate = src.Length == dst.Length &&
                SHA256.HashData(src).AsSpan().SequenceEqual(SHA256.HashData(dst));
        }
        if (!dllUpToDate)
        {
            string dllTemp = dllTarget + ".new";
            File.Copy(dllSource, dllTemp, overwrite: true);
            File.Move(dllTemp, dllTarget, overwrite: true);
        }

        return target;
    }

    void StartNearby()
    {
        var info = new ProcessStartInfo(ResolveNearbyBinary())
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true,
            RedirectStandardOutput = true, StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = Encoding.UTF8
        };
        info.ArgumentList.Add(Path.Combine(Job.Root, "Nearby"));
        info.ArgumentList.Add(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads"));
        info.ArgumentList.Add(Environment.MachineName);
        nearby.StartInfo = info;
        nearby.OutputDataReceived += (_, args) =>
        {
            if (args.Data == null) { Dispatcher.InvokeAsync(() => nearbyStatus.Text = "Nearby stopped. Restart Lightspeed."); return; }
            var ev = JsonSerializer.Deserialize<Notice>(args.Data);
            if (ev != null) Dispatcher.InvokeAsync(() => HandleNearby(ev));
        };
        nearby.Start();
        nearby.BeginOutputReadLine();
        Closed += (_, _) => { if (!nearby.HasExited) nearby.StandardInput.Close(); nearby.Dispose(); };
    }

    void Command(string op, string id = "", string[]? paths = null, string ip = "")
    {
        try { nearby.StandardInput.WriteLine(JsonSerializer.Serialize(new { Op = op, ID = id, Paths = paths, IP = ip })); }
        catch (Exception ex) when (ex is IOException or InvalidOperationException)
        { nearbyStatus.Text = "Nearby unavailable. Restart Lightspeed."; }
    }

    void HandleNearby(Notice ev)
    {
        if (ev.Type == "ask")
        {
            bool yes = MessageBox.Show(this, ev.Text, "Lightspeed Nearby", MessageBoxButton.YesNo,
                MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes;
            Command(yes ? "accept" : "deny", ev.ID!);
            return;
        }
        if (ev.Type == "sync") syncs[ev.ID!] = ev.Text!;
        else if (ev.Type == "unsync") syncs.Remove(ev.ID!);
        else if (ev.Type == "peers") { peers = ev.Peers ?? []; hidden = ev.Hidden; local = ev.Local; }
        else
        {
            if (ev.Type == "job") pending[ev.ID!] = ev.Text!;
            if (ev.Type == "complete" && ev.ID != null) pending.Remove(ev.ID);
            nearbyStatus.Text = ev.Text;
            if (ev.Type == "progress")
            {
                double fraction = (double)ev.Done / Math.Max(ev.Total, 1);
                if (!busy)
                {
                    ShowTransferBar(active: false, text: ev.Text, showDismiss: false);
                    transferMeta.Text = $"{fraction:P0}";
                    transferBytes.Text = $"{Theme.FormatBytes(ev.Done)} / {Theme.FormatBytes(ev.Total)}";
                    PaintProgress(fraction, 0);
                }
                nearbyStatus.Text += $" · {fraction:P0}";
                return;
            }
            if (!busy && ev.Type == "complete")
            {
                ShowTransferBar(active: false, text: ev.Text ?? "Nearby transfer complete", showDismiss: true);
                PaintProgress(1, 0);
            }
            else if (!busy && ev.Type == "job" && !string.IsNullOrEmpty(ev.Text))
            {
                ShowTransferBar(active: false, text: ev.Text, showDismiss: true);
            }
        }
        updatePicker?.Invoke();
    }

    void PaintProgress(double fraction, double usb)
    {
        for (uint i = 0; i < 48; i++)
            ((Border)bar.Children[(int)i]).Background = Core.Segment(i, 48, fraction, usb) switch
            { 1 => Theme.SegLead, 2 => Theme.SegUsb, 3 => Theme.SegWifi, _ => Theme.SegEmpty };
    }

    async Task Pick(string[]? paths = null)
    {
        var panel = new StackPanel { Margin = new Thickness(22) };
        var dialog = new Window
        {
            Owner = this,
            Title = paths == null ? "Nearby devices" : "Send to device",
            Background = Brushes.White,
            FontFamily = Theme.UiFont,
            Content = new ScrollViewer { Content = panel },
            Width = 480,
            Height = 460,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
        };
        bool storage = false;
        Button ActionBtn(Panel parent, string label, Action action, bool primary = false)
        {
            var button = Theme.PillButton(
                new TextBlock
                {
                    Text = label,
                    FontSize = 12.5,
                    FontWeight = primary ? FontWeights.SemiBold : FontWeights.Medium,
                    Foreground = primary ? Brushes.White : Theme.TextPrimary,
                },
                primary ? Theme.Accent : Theme.Surface,
                primary ? new SolidColorBrush(Color.FromRgb(0x11, 0x56, 0xD4)) : Theme.SurfaceHover,
                primary ? null : Theme.Hairline,
                10, new Thickness(12, 7, 12, 7));
            button.HorizontalContentAlignment = HorizontalAlignment.Left;
            button.Margin = new Thickness(0, 3, 0, 3);
            button.Click += (_, _) => action();
            parent.Children.Add(button);
            return button;
        }
        panel.Children.Add(new TextBlock
        {
            Text = paths == null ? "Nearby devices and transfers" : "Send selection",
            FontSize = 18,
            FontWeight = FontWeights.SemiBold,
            Foreground = Theme.TextPrimary,
            Margin = new Thickness(0, 0, 0, 10),
        });
        if (paths != null && phone != null)
            ActionBtn(panel, $"Android storage  ›  {(folder == "" ? "Shared storage" : folder)}", () => { storage = true; dialog.Close(); }, primary: true);
        var rows = new StackPanel();
        panel.Children.Add(rows);
        panel.Children.Add(new TextBlock { Text = "Find by IP", FontSize = 12, FontWeight = FontWeights.Medium, Foreground = Theme.TextMuted, Margin = new Thickness(0, 14, 0, 5) });
        var ipRow = new DockPanel();
        var ip = Theme.RoundedInput("Device IP address", 34);
        var find = Theme.PillButton(new TextBlock { Text = "Find", FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = Theme.TextPrimary },
            Theme.Surface, Theme.SurfaceHover, Theme.Hairline, 8, new Thickness(14, 6, 14, 6));
        find.Margin = new Thickness(8, 0, 0, 0);
        find.Click += (_, _) => Command("probe", ip: ip.Text.Trim());
        DockPanel.SetDock(find, Dock.Right);
        ipRow.Children.Add(find);
        ipRow.Children.Add(ip);
        panel.Children.Add(ipRow);
        updatePicker = () =>
        {
            rows.Children.Clear();
            void Label(string text, bool muted = true) => rows.Children.Add(new TextBlock
            {
                Text = text, Margin = new Thickness(2, 4, 2, 4), FontSize = 12.5,
                Foreground = muted ? Theme.TextMuted : Theme.TextPrimary, TextWrapping = TextWrapping.Wrap,
            });
            if (paths == null)
            {
                ActionBtn(rows, hidden ? "Enable discovery and receiving" : "Hide and stop incoming requests",
                    () => Command(hidden ? "show" : "hide"));
                if (local.Length > 0) Label(local);
            }
            if (peers.Length == 0) Label("Looking for nearby devices on this network…");
            foreach (var p in peers)
            {
                var card = new Border
                {
                    Background = Theme.Surface, CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(12), Margin = new Thickness(0, 5, 0, 5),
                };
                var cardBody = new StackPanel();
                var titleLine = new DockPanel();
                titleLine.Children.Add(new TextBlock { Text = $"{p.Name}  ·  {p.ID[..6]}", FontWeight = FontWeights.SemiBold, FontSize = 13, Foreground = Theme.TextPrimary });
                var badge = Theme.PillBadge(new TextBlock
                {
                    Text = p.Online ? p.IP : "Offline", FontSize = 11,
                    Foreground = p.Online ? Theme.Green : Theme.TextMuted,
                }, p.Online ? new SolidColorBrush(Color.FromRgb(0xE6, 0xF6, 0xEC)) : Theme.PillOffBg, new Thickness(8, 2, 8, 2));
                DockPanel.SetDock(badge, Dock.Right);
                titleLine.Children.Add(badge);
                cardBody.Children.Add(titleLine);
                cardBody.Children.Add(new TextBlock { Text = p.Known ? "Paired" : "Nearby", FontSize = 11.5, Foreground = Theme.TextMuted, Margin = new Thickness(0, 2, 0, 6) });
                if (paths != null)
                    ActionBtn(cardBody, $"Send to {p.Name}", () => { Command("send", p.ID, paths); dialog.Close(); }, primary: true);
                else if (p.Known)
                {
                    var actRow = new WrapPanel();
                    ActionBtn(actRow, "Sync folder…", () =>
                    {
                        var picker = new Microsoft.Win32.OpenFolderDialog { Title = $"Send folder and future changes to {p.Name}" };
                        if (picker.ShowDialog(dialog) == true && MessageBox.Show(dialog,
                            $"Sync {picker.FolderName} to {p.Name} while Lightspeed is running? Deletions stay local.",
                            "Start one-way sync", MessageBoxButton.YesNo) == MessageBoxResult.Yes)
                            Command("sync", p.ID, [picker.FolderName]);
                    });
                    ActionBtn(actRow, "Forget", () => Command("forget", p.ID)).Margin = new Thickness(6, 3, 0, 3);
                    cardBody.Children.Add(actRow);
                }
                card.Child = cardBody;
                rows.Children.Add(card);
            }
            if (paths == null) foreach (var (id, text) in syncs)
            {
                Label(text, false);
                ActionBtn(rows, "Stop sync", () => Command("unsync", id));
            }
            if (paths == null) foreach (var (id, text) in pending)
            {
                Label(text, false);
                var qRow = new WrapPanel();
                ActionBtn(qRow, "Retry", () => Command("retry", id));
                ActionBtn(qRow, "Remove", () => Command("discard", id)).Margin = new Thickness(6, 3, 0, 3);
                rows.Children.Add(qRow);
            }
        };
        updatePicker();
        try { dialog.ShowDialog(); } finally { updatePicker = null; }
        if (storage && paths != null) await Send(paths);
    }
}
