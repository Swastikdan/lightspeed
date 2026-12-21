using System.Diagnostics;
using System.IO;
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

    void StartNearby()
    {
        var info = new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, "nearby.exe"))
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
                nearbyStatus.Text += $" · {fraction:P0}";
                if (!busy) PaintProgress(fraction, 0);
                return;
            }
            if (!busy && ev.Type == "complete") PaintProgress(1, 0);
        }
        updatePicker?.Invoke();
    }

    void PaintProgress(double fraction, double usb)
    {
        for (uint i = 0; i < 48; i++)
            ((Border)bar.Children[(int)i]).Background = Core.Segment(i, 48, fraction, usb) switch
            { 1 => Brushes.LightBlue, 2 => Brushes.RoyalBlue, 3 => Brushes.DeepSkyBlue, _ => Brushes.Gainsboro };
    }

    async Task Pick(string[]? paths = null)
    {
        var panel = new StackPanel { Margin = new Thickness(18) };
        var dialog = new Window { Owner = this, Title = paths == null ? "Nearby devices and transfers" : "Send to device",
            Content = new ScrollViewer { Content = panel }, Width = 455, Height = 435,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        bool storage = false;
        void ButtonFor(Panel parent, string label, Action action)
        {
            var button = new Button { Content = label, Padding = new Thickness(8), Margin = new Thickness(3),
                HorizontalContentAlignment = HorizontalAlignment.Left };
            button.Click += (_, _) => action();
            parent.Children.Add(button);
        }
        if (paths != null && phone != null)
            ButtonFor(panel, $"Android storage · {folder}", () => { storage = true; dialog.Close(); });
        var rows = new StackPanel();
        panel.Children.Add(rows);
        var ip = new TextBox { Padding = new Thickness(7), Margin = new Thickness(3), ToolTip = "Device IP address" };
        panel.Children.Add(ip);
        ButtonFor(panel, "Find by IP", () => Command("probe", ip: ip.Text.Trim()));
        updatePicker = () =>
        {
            rows.Children.Clear();
            void Label(string text) => rows.Children.Add(new TextBlock { Text = text, Margin = new Thickness(5),
                TextWrapping = TextWrapping.Wrap });
            if (paths == null)
            {
                ButtonFor(rows, hidden ? "Enable discovery and receiving" : "Hide and stop new incoming requests",
                    () => Command(hidden ? "show" : "hide"));
                if (local.Length > 0) Label(local);
            }
            if (peers.Length == 0) Label("Looking for nearby devices on this network…");
            foreach (var p in peers)
            {
                var name = $"{p.Name} · {p.ID[..6]} · {(p.Known ? "Paired" : "Nearby")} · {(p.Online ? p.IP : "Offline")}";
                if (paths != null) ButtonFor(rows, name, () => { Command("send", p.ID, paths); dialog.Close(); });
                else
                {
                    Label(name);
                    if (p.Known)
                    {
                        ButtonFor(rows, "Sync folder to this device…", () =>
                        {
                            var folder = new Microsoft.Win32.OpenFolderDialog { Title = $"Send folder and future changes to {p.Name}" };
                            if (folder.ShowDialog(dialog) == true && MessageBox.Show(dialog,
                                $"Sync {folder.FolderName} to {p.Name} while Lightspeed is running? Deletions stay local.",
                                "Start one-way sync", MessageBoxButton.YesNo) == MessageBoxResult.Yes)
                                Command("sync", p.ID, [folder.FolderName]);
                        });
                        ButtonFor(rows, "Forget device", () => Command("forget", p.ID));
                    }
                }
            }
            if (paths == null) foreach (var (id, text) in syncs)
            {
                Label(text);
                ButtonFor(rows, "Stop sync", () => Command("unsync", id));
            }
            if (paths == null) foreach (var (id, text) in pending)
            {
                Label(text);
                ButtonFor(rows, "Retry", () => Command("retry", id));
                ButtonFor(rows, "Remove from queue", () => Command("discard", id));
            }
        };
        updatePicker();
        try { dialog.ShowDialog(); } finally { updatePicker = null; }
        if (storage && paths != null) await Send(paths);
    }
}
