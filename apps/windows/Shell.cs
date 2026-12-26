using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Interop;

namespace Lightspeed;

sealed partial class Desktop
{
    const string Channel = "Lightspeed.Nearby.SendTo.v1";
    readonly CancellationTokenSource shellStop = new();

    const string AppUserModelId = "Lightspeed.Desktop";

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr ExtractIconW(IntPtr hInst, string lpszExeFileName, int nIconIndex);

    [STAThread]
    public static void Main(string[] args)
    {
        try { SetCurrentProcessExplicitAppUserModelID(AppUserModelId); } catch { }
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

    const int WmTray = 0x8001;
    const int WmLButtonDblClk = 0x0203;
    const int WmRButtonUp = 0x0205;
    const uint NimAdd = 0x00, NimDelete = 0x02;
    const uint NifMessage = 0x01, NifIcon = 0x02, NifTip = 0x04;
    const uint MfString = 0x0000, MfChecked = 0x0008;
    const uint TpmReturnCmd = 0x0100, TpmRightButton = 0x0002;
    const int IdiApplication = 32512;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct NotifyIconData
    {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string szTip;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct WinPoint { public int X, Y; }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern bool Shell_NotifyIconW(uint dwMessage, ref NotifyIconData lpData);
    [DllImport("user32.dll")]
    static extern IntPtr LoadIconW(IntPtr hInstance, IntPtr lpIconName);
    [DllImport("user32.dll")]
    static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool AppendMenuW(IntPtr hMenu, uint uFlags, nuint uIDNewItem, string lpNewItem);
    [DllImport("user32.dll")]
    static extern uint TrackPopupMenu(IntPtr hMenu, uint uFlags, int x, int y, int nReserved, IntPtr hWnd, IntPtr prcRect);
    [DllImport("user32.dll")]
    static extern bool DestroyMenu(IntPtr hMenu);
    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")]
    static extern bool GetCursorPos(out WinPoint lpPoint);

    static IntPtr LoadAppIcon()
    {
        string? exe = Environment.ProcessPath;
        if (!string.IsNullOrEmpty(exe))
        {
            IntPtr h = ExtractIconW(IntPtr.Zero, exe, 0);
            if (h != IntPtr.Zero && h != (IntPtr)1) return h;
        }
        return LoadIconW(IntPtr.Zero, (IntPtr)IdiApplication);
    }

    void SetupShell()
    {
        var source = HwndSource.FromHwnd(new WindowInteropHelper(this).EnsureHandle());
        var shortcut = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.SendTo), "Lightspeed.lnk");
        var icon = new NotifyIconData
        {
            cbSize = (uint)Marshal.SizeOf<NotifyIconData>(),
            hWnd = source!.Handle,
            uID = 1,
            uFlags = NifMessage | NifIcon | NifTip,
            uCallbackMessage = WmTray,
            hIcon = LoadAppIcon(),
            szTip = "Lightspeed"
        };
        Shell_NotifyIconW(NimAdd, ref icon);
        source.AddHook((IntPtr _, int msg, IntPtr _, IntPtr lParam, ref bool handled) =>
        {
            if (msg != WmTray) return IntPtr.Zero;
            int action = lParam.ToInt32() & 0xFFFF;
            if (action == WmLButtonDblClk)
            {
                handled = true;
                ShowApp();
            }
            else if (action == WmRButtonUp)
            {
                handled = true;
                ShowTrayMenu(source.Handle, shortcut);
            }
            return IntPtr.Zero;
        });
        Closed += (_, _) => { shellStop.Cancel(); Shell_NotifyIconW(NimDelete, ref icon); };
        _ = Listen(shellStop.Token);
        Dispatcher.InvokeAsync(() => OpenSelection(Environment.GetCommandLineArgs().Skip(1).ToArray()));
    }

    const string RunRegPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const uint MfSeparator = 0x0800;

    static bool IsStartupEnabled()
    {
        using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(RunRegPath, false);
        return key?.GetValue("Lightspeed") is string;
    }

    static void ToggleStartup()
    {
        using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(RunRegPath);
        if (key.GetValue("Lightspeed") != null)
            key.DeleteValue("Lightspeed", false);
        else if (!string.IsNullOrEmpty(Environment.ProcessPath))
            key.SetValue("Lightspeed", $"\"{Environment.ProcessPath}\"");
    }

    async void ShowTrayMenu(IntPtr hwnd, string shortcut)
    {
        var menu = CreatePopupMenu();
        if (menu == IntPtr.Zero) return;
        try
        {
            AppendMenuW(menu, MfString, 1, "Open Lightspeed");
            AppendMenuW(menu, MfString, 2, "Send files…");
            AppendMenuW(menu, MfString, 5, "Nearby devices…");
            AppendMenuW(menu, MfString | (dropDock?.IsPinned == true ? MfChecked : 0), 9, "Always show drop dock");
            AppendMenuW(menu, MfString, 6, "Connection & Settings…");
            AppendMenuW(menu, MfString, 7, "Open Downloads folder");
            AppendMenuW(menu, MfSeparator, 0, "");
            AppendMenuW(menu, MfString | (File.Exists(shortcut) ? MfChecked : 0), 3, "Explorer → Send to → Lightspeed");
            AppendMenuW(menu, MfString | (IsStartupEnabled() ? MfChecked : 0), 8, "Start when I sign in");
            AppendMenuW(menu, MfSeparator, 0, "");
            AppendMenuW(menu, MfString, 4, "Quit");
            GetCursorPos(out var pt);
            SetForegroundWindow(hwnd);
            uint cmd = TrackPopupMenu(menu, TpmReturnCmd | TpmRightButton, pt.X, pt.Y, 0, hwnd, IntPtr.Zero);
            switch (cmd)
            {
                case 1:
                    ShowApp();
                    break;
                case 2:
                    ShowApp();
                    var dialog = new Microsoft.Win32.OpenFileDialog { Multiselect = true };
                    if (dialog.ShowDialog(this) == true) await Pick(dialog.FileNames);
                    break;
                case 3:
                    ToggleSendToShortcut(shortcut);
                    break;
                case 4:
                    Close();
                    break;
                case 5:
                    ShowApp();
                    await Run(() => Pick());
                    break;
                case 6:
                    ShowApp();
                    ShowConnectionDialog();
                    break;
                case 7:
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe",
                        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads"))
                        { UseShellExecute = true });
                    break;
                case 8:
                    ToggleStartup();
                    break;
                case 9:
                    ToggleDropDock();
                    break;
            }
        }
        finally { DestroyMenu(menu); }
    }

    void ToggleSendToShortcut(string shortcut)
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
        }
        catch (Exception ex) { MessageBox.Show(ex.Message, "Explorer integration"); }
    }
}
