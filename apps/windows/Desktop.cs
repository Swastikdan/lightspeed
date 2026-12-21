using Windows.Security.Credentials;
using System.IO;
using System.Net.Sockets;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace Lightspeed;

sealed class Desktop : Window
{
    [STAThread]
    public static void Main() => new Application().Run(new Desktop());

    readonly TextBox address = new() { Width = 155, Padding = new Thickness(6) };
    readonly TextBlock status = new() { Text = "Enter the IP shown on Android.", TextWrapping = TextWrapping.Wrap };
    readonly TextBlock location = new() { Text = "Android", FontSize = 17 };
    readonly ListBox entries = new() { SelectionMode = SelectionMode.Extended, FontSize = 15 };
    readonly Grid bar = new() { Height = 10, Margin = new Thickness(0, 10, 0, 10) };
    readonly List<string> completed = [];
    readonly Button pause = new() { Content = "Pause" };
    readonly CheckBox cable = new() { Content = "Use USB when available", VerticalAlignment = VerticalAlignment.Center };
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(8) };
    static readonly string Settings = Path.Combine(Job.Root, "device.json");
    record Device(string Address, string Pin);
    Device? device;
    Phone? phone;
    Job? job;
    string folder = "";
    bool busy, paused;
    CancellationTokenSource cancel = new();
    CancellationToken Token => cancel.Token;

    static string Join(string folder, string name) => folder == "" ? name : folder + "/" + name;
    public Desktop()
    {
        Title = "Lightspeed";
        Width = 810; Height = 570; MinWidth = 660; MinHeight = 400;
        var pane = new DockPanel { Margin = new Thickness(22) };
        Content = pane;
        var top = new WrapPanel();
        var actions = new WrapPanel();
        void Add(UIElement control, Dock dock)
        {
            DockPanel.SetDock(control, dock);
            pane.Children.Add(control);
        }
        void ButtonFor(Panel panel, string label, Func<Task> action)
        {
            var button = new Button { Content = label, Padding = new Thickness(10, 6, 10, 6), Margin = new Thickness(4) };
            button.Click += async (_, _) => await Run(action);
            panel.Children.Add(button);
        }
        top.Children.Add(address);
        ButtonFor(top, "Connect", () => Connect(false));
        ButtonFor(top, "Pair new phone", () => Connect(true));
        ButtonFor(top, "Up", () => Browse(folder.Contains('/') ? folder[..folder.LastIndexOf('/')] : ""));
        ButtonFor(top, "Refresh", () => Browse(folder));
        top.Children.Add(cable);
        var transfers = new Button { Content = "Transfers", Margin = new Thickness(4), Padding = new Thickness(10, 6, 10, 6) };
        transfers.Click += (_, _) => ShowTransfers();
        top.Children.Add(transfers);
        Add(top, Dock.Top);
        location.Margin = new Thickness(0, 12, 0, 12);
        Add(location, Dock.Top);
        Add(status, Dock.Bottom);
        Add(bar, Dock.Bottom);
        Add(actions, Dock.Bottom);
        for (int i = 0; i < 48; i++)
        {
            bar.ColumnDefinitions.Add(new ColumnDefinition());
            var tile = new Border { Background = Brushes.Gainsboro, CornerRadius = new CornerRadius(2), Margin = new Thickness(1, 0, 1, 0) };
            Grid.SetColumn(tile, i);
            bar.Children.Add(tile);
        }
        ButtonFor(actions, "Send files", async () =>
        {
            var dialog = new OpenFileDialog { Multiselect = true };
            if (dialog.ShowDialog() == true) await Send(dialog.FileNames);
        });
        ButtonFor(actions, "Send folder", async () =>
        {
            var dialog = new OpenFolderDialog();
            if (dialog.ShowDialog() == true) await Send([dialog.FolderName]);
        });
        ButtonFor(actions, "Receive", Receive);
        ButtonFor(actions, "Resume", Resume);
        pause.Click += (_, _) => { if (busy) { paused = !paused; pause.Content = paused ? "Continue" : "Pause"; } };
        actions.Children.Add(pause);
        var stop = new Button { Content = "Stop", Margin = new Thickness(6) };
        stop.Click += (_, _) => cancel.Cancel();
        actions.Children.Add(stop);
        ButtonFor(actions, "Discard…", Discard);
        pane.Children.Add(entries);
        entries.MouseDoubleClick += async (_, _) =>
        {
            if (entries.SelectedItem is Entry e && e.Directory) await Run(() => Browse(Join(folder, e.Name)));
        };
        AllowDrop = true;
        Drop += async (_, args) =>
        {
            if (args.Data.GetData(DataFormats.FileDrop) is string[] files) await Run(() => Send(files));
        };
        Loaded += async (_, _) => await Run(async () =>
        {
            if (File.Exists(Job.Journal)) job = JsonSerializer.Deserialize<Job>(File.ReadAllText(Job.Journal));
            if (File.Exists(Settings))
            {
                device = JsonSerializer.Deserialize<Device>(File.ReadAllText(Settings));
                address.Text = device?.Address ?? "";
                await Connect(false);
            }
        });
        timer.Tick += async (_, _) => {
            if (job?.Automatic == true && device?.Pin == job.Pin && !busy)
                await Run(async () => { if (phone == null) await Connect(false); await Resume(); });
        };
        timer.Start();
        Closed += (_, _) => { cancel.Cancel(); phone?.Dispose(); };
    }

    void ShowTransfers()
    {
        var panel = new StackPanel { Margin = new Thickness(18) };
        panel.Children.Add(new TextBlock { Text = job == null ? "No pending transfers" :
            $"{(busy ? "Active" : "Waiting")} · {job.Files.Count} files", FontSize = 18 });
        panel.Children.Add(new TextBlock { Text = status.Text, TextWrapping = TextWrapping.Wrap });
        if (job != null) foreach (var item in job.Files.Take(10))
            panel.Children.Add(new TextBlock { Text = item.Remote, TextTrimming = TextTrimming.CharacterEllipsis });
        if (completed.Count > 0) panel.Children.Add(new TextBlock { Text = "Recently completed", FontSize = 18, Margin = new Thickness(0, 16, 0, 8) });
        foreach (string path in completed)
        {
            var button = new Button { Content = Path.GetFileName(path), HorizontalContentAlignment = HorizontalAlignment.Left };
            button.Click += (_, _) =>
            {
                if (File.Exists(path)) System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe")
                    { Arguments = $"/select,\"{path}\"", UseShellExecute = true });
            };
            panel.Children.Add(button);
        }
        new Window { Owner = this, Title = "Transfers", Content = new ScrollViewer { Content = panel },
            Width = 420, Height = 360, WindowStartupLocation = WindowStartupLocation.CenterOwner }.ShowDialog();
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
            bool transient = (ex is SocketException or LinkLost ||
                ex is IOException && ex.InnerException is SocketException ||
                ex is OperationCanceledException && !Token.IsCancellationRequested);
            if (transient || ex is OperationCanceledException || ex is InvalidOperationException && phone != null)
            { phone?.Dispose(); phone = null; }
            bool retry = transient && job != null && device?.Pin == job.Pin && job.Automatic;
            if (!retry && job != null)
            {
                job = job with { Automatic = false };
                try { job.Save(); } catch (IOException) { status.Text = "Could not save progress."; return; }
            }
            status.Text = retry ? "Progress saved. Waiting for your phone…" :
                Token.IsCancellationRequested ? "Stopped. Reconnect and resume when ready." : ex.Message;
        }
        finally { busy = paused = false; pause.Content = "Pause"; }
    }

    Phone Link => phone ?? throw new InvalidOperationException("Connect your phone first.");
    async Task Connect(bool pair)
    {
        string ip = address.Text.Trim();
        if (!pair && device == null) pair = true;
        if (pair && job != null)
            status.Text = "Approve the original phone to recover this transfer.";
        phone?.Dispose();
        phone = new Phone(pin =>
        {
            var credential = new PasswordVault().Retrieve("Lightspeed", pin);
            credential.RetrievePassword();
            return credential.Password;
        }, (pin, token) => new PasswordVault().Add(new PasswordCredential("Lightspeed", pin, token)));
        try { await Link.Connect(ip, pair ? null : device!.Pin, text => status.Text = text, Token); }
        catch { phone.Dispose(); phone = null; throw; }
        if (job != null && job.Pin != Link.Pin)
            throw new InvalidOperationException("Reconnect the original phone to finish the pending transfer.");
        if (Link.Trusted)
        {
            device = new Device(ip, Link.Pin);
            Directory.CreateDirectory(Job.Root);
            File.WriteAllText(Settings, JsonSerializer.Serialize(device));
        }
        await Browse("");
        if (job != null) status.Text = $"{job.Files.Count} pending files · Resume or discard";
    }

    async Task Browse(string path)
    {
        entries.ItemsSource = await Link.List(path, Token);
        folder = path;
        location.Text = "Android / " + folder;
    }

    void Ready()
    {
        if (job != null) throw new IOException("Resume or discard the current transfer first.");
        status.Text = "Preparing files…";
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
            var remote = Join(parent, Path.GetFileName(local));
            if (Directory.Exists(local))
            {
                await Link.Call("mkdir", Token, remote);
                foreach (var child in Directory.EnumerateFileSystemEntries(local)) await Collect(child, remote);
            }
            else files.Add(new Item(local, remote, new FileInfo(local).Length, await Item.LocalHash(local, Token), Guid.NewGuid()));
        }
        foreach (var path in paths) await Collect(path, folder);
        job = new Job(Link.Pin, true, files, Link.Trusted);
        await Resume();
    }

    async Task Receive()
    {
        var selected = entries.SelectedItems.Cast<Entry>().ToArray();
        if (selected.Length == 0) return;
        var dialog = new OpenFolderDialog();
        if (dialog.ShowDialog() != true) return;
        Ready();
        var files = new List<Item>();
        async Task Collect(Entry item, string parent, string destination)
        {
            string local = Path.Combine(destination, item.Name), remote = Join(parent, item.Name);
            if (Path.Exists(local)) throw new IOException($"Already exists: {local}");
            if (item.Directory)
            {
                Directory.CreateDirectory(local);
                foreach (var child in await Link.List(remote, Token)) await Collect(child, remote, local);
            }
            else files.Add(new Item(local, remote, item.Size, await Item.RemoteHash(Link, remote, Token), Guid.NewGuid()));
        }
        foreach (var item in selected) await Collect(item, folder, dialog.FolderName);
        job = new Job(Link.Pin, false, files, Link.Trusted);
        await Resume();
    }

    async Task Resume()
    {
        if (job == null) return;
        if (Link.Pin != job.Pin) throw new InvalidOperationException("Reconnect the original phone.");
        job = job with { Automatic = Link.Trusted };
        job.Save();
        long total = job.Files.Sum(f => f.Size), done = 0, usb = 0;
        int index = 0;
        var elapsed = System.Diagnostics.Stopwatch.StartNew();
        Cable? volume = null;
        if (cable.IsChecked == true) { try { volume = await Cable.Find(Link.Marker); } catch { volume = null; } }
        foreach (var item in job.Files)
        {
            long wired = 0;
            await item.Copy(Link, job.Upload, volume, (bytes, viaUsb) =>
            {
                wired = viaUsb;
                double fraction = total == 0 ? (index + 1.0) / job.Files.Count : (double)(done + bytes) / total;
                if (index + 1 == job.Files.Count) fraction = Math.Min(0.99, fraction);
                double rate = (done + bytes) / Math.Max(0.001, elapsed.Elapsed.TotalSeconds);
                string speed = elapsed.Elapsed.TotalSeconds < 1 || rate == 0 ? "" :
                    $" · {rate / 1e6:F1} MB/s · {Math.Max(0, (total - done - bytes) / rate):N0}s left";
                status.Text = $"{index + 1} of {job.Files.Count} · {item.Remote} · {fraction:P0}{speed}";
                for (uint i = 0; i < 48; i++)
                    ((Border)bar.Children[(int)i]).Background = Core.Segment(i, 48, fraction,
                        (double)(usb + viaUsb) / Math.Max(1, done + bytes)) switch
                    { 1 => Brushes.LightBlue, 2 => Brushes.RoyalBlue, 3 => Brushes.DeepSkyBlue, _ => Brushes.Gainsboro };
            }, async () => { while (paused) await Task.Delay(100, Token); }, Token);
            completed.Remove(item.Local);
            completed.Insert(0, item.Local);
            if (completed.Count > 10) completed.RemoveAt(10);
            done += item.Size; usb += wired; index++;
        }
        if (index > 0) foreach (Border tile in bar.Children)
            if (tile.Background == Brushes.LightBlue || tile.Background == Brushes.Gainsboro)
                tile.Background = usb == done ? Brushes.RoyalBlue : Brushes.DeepSkyBlue;
        File.Delete(Job.Journal);
        job = null;
        status.Text = $"Completed · {index} files · {done:N0} bytes";
        await Browse(folder);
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
        status.Text = "Transfer discarded";
    }
}
