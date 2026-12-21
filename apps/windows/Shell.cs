using System.IO;
using System.IO.Pipes;
using System.Text.Json;
using System.Windows;
using Forms = System.Windows.Forms;

namespace Lightspeed;

sealed partial class Desktop
{
    const string Channel = "Lightspeed.Nearby.SendTo.v1";
    readonly CancellationTokenSource shellStop = new();

    [STAThread]
    public static void Main(string[] args)
    {
        using var mutex = new Mutex(true, @"Local\" + Channel, out bool first);
        if (!first)
        {
            try
            {
                using var client = new NamedPipeClientStream(".", Channel, PipeDirection.Out, PipeOptions.CurrentUserOnly);
                client.Connect(4000);
                using var writer = new StreamWriter(client);
                writer.WriteLine(JsonSerializer.Serialize(args));
            }
            catch (Exception ex) { MessageBox.Show(ex.Message, "Could not open Lightspeed"); }
            return;
        }
        new Application().Run(new Desktop());
    }

    void ShowApp()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    async Task OpenSelection(string[] paths)
    {
        ShowApp();
        var files = paths.Where(p => Path.IsPathFullyQualified(p) && Path.Exists(p)).ToArray();
        if (files.Length > 0) await Pick(files);
    }

    async Task Listen(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                using var pipe = new NamedPipeServerStream(Channel, PipeDirection.In, 1, PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await pipe.WaitForConnectionAsync(ct);
                using var reader = new StreamReader(pipe);
                var line = await reader.ReadLineAsync(ct);
                if (line != null) await OpenSelection(JsonSerializer.Deserialize<string[]>(line) ?? []);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception ex) { nearbyStatus.Text = ex.Message; await Task.Delay(500); }
        }
    }

    void SetupShell()
    {
        var menu = new Forms.ContextMenuStrip();
        var tray = new Forms.NotifyIcon { Icon = System.Drawing.SystemIcons.Application,
            Text = "Lightspeed", ContextMenuStrip = menu, Visible = true };
        tray.DoubleClick += (_, _) => ShowApp();
        menu.Items.Add("Open Lightspeed", null, (_, _) => ShowApp());
        menu.Items.Add("Send files…", null, async (_, _) =>
        {
            ShowApp();
            var dialog = new Microsoft.Win32.OpenFileDialog { Multiselect = true };
            if (dialog.ShowDialog(this) == true) await Pick(dialog.FileNames);
        });
        var shortcut = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.SendTo), "Lightspeed.lnk");
        var explorer = new Forms.ToolStripMenuItem("Explorer → Send to → Lightspeed") { Checked = File.Exists(shortcut) };
        explorer.Click += (_, _) =>
        {
            try
            {
                dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell")!)!;
                dynamic link = shell.CreateShortcut(shortcut);
                if (File.Exists(shortcut))
                {
                    if (!string.Equals(link.TargetPath, Environment.ProcessPath, StringComparison.OrdinalIgnoreCase))
                        throw new IOException("Another Lightspeed shortcut already exists in SendTo.");
                    File.Delete(shortcut);
                }
                else
                {
                    link.TargetPath = Environment.ProcessPath;
                    link.Save();
                }
                explorer.Checked = File.Exists(shortcut);
            }
            catch (Exception ex) { MessageBox.Show(ex.Message, "Explorer integration"); }
        };
        menu.Items.Add(explorer);
        menu.Items.Add("Quit", null, (_, _) => Close());
        Closed += (_, _) => { shellStop.Cancel(); tray.Dispose(); menu.Dispose(); };
        _ = Listen(shellStop.Token);
        Dispatcher.InvokeAsync(() => OpenSelection(Environment.GetCommandLineArgs().Skip(1).ToArray()));
    }
}
