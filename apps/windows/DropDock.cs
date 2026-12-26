using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Lightspeed;

// Floating top-center drop target modeled after macOS NotchDrop.
sealed class DropDock : Window
{
    readonly Func<string?> destination;
    readonly Action<string[]> onDropFiles;
    readonly Action onOpenApp;
    readonly Border outer;
    readonly Border inner;
    readonly TextBlock title;
    readonly TextBlock subtitle;
    bool highlighted;

    public DropDock(Func<string?> destination, Action<string[]> onDropFiles, Action onOpenApp)
    {
        this.destination = destination;
        this.onDropFiles = onDropFiles;
        this.onOpenApp = onOpenApp;

        Title = "Lightspeed Drop Dock";
        Width = 316;
        Height = 68;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ResizeMode = ResizeMode.NoResize;
        AllowDrop = true;
        FontFamily = Theme.UiFont;

        outer = new Border
        {
            CornerRadius = new CornerRadius(22),
            Background = new SolidColorBrush(Color.FromArgb(0xF2, 0x0E, 0x0E, 0x10)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF)),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(7),
            Cursor = Cursors.Hand,
        };
        inner = new Border
        {
            CornerRadius = new CornerRadius(15),
            BorderBrush = new SolidColorBrush(Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF)),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14, 6, 14, 6),
            Background = Brushes.Transparent,
        };

        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        var mark = new Viewbox { Width = 22, Height = 22, VerticalAlignment = VerticalAlignment.Center };
        var shapes = new Canvas { Width = 48, Height = 48 };
        var fg = new SolidColorBrush(Color.FromArgb(0xEE, 0xFF, 0xFF, 0xFF));
        shapes.Children.Add(new Path { Data = Geometry.Parse("M15,15 A9,9 0 0,0 15,33 Z"), Fill = fg });
        shapes.Children.Add(new Path { Data = Geometry.Parse("M24,15 A9,9 0 0,0 24,33 Z"), Fill = fg });
        shapes.Children.Add(new Ellipse { Width = 18, Height = 18, Fill = fg, Margin = new Thickness(24, 15, 0, 0) });
        mark.Child = shapes;
        row.Children.Add(mark);

        var textCol = new StackPanel { Margin = new Thickness(11, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        title = new TextBlock { FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = Brushes.White, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 225 };
        subtitle = new TextBlock { FontSize = 11, Foreground = new SolidColorBrush(Color.FromArgb(0x99, 0xFF, 0xFF, 0xFF)), TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 225 };
        textCol.Children.Add(title);
        textCol.Children.Add(subtitle);
        row.Children.Add(textCol);

        inner.Child = row;
        outer.Child = inner;
        Content = outer;

        UpdateState();
        PositionTopCenter();

        MouseLeftButtonUp += (_, e) => { if (e.ClickCount >= 1) onOpenApp(); };
        DragOver += (_, e) =>
        {
            if (e.Data.GetDataPresent(DataFormats.FileDrop))
            {
                e.Effects = DragDropEffects.Copy;
                SetHighlight(true);
            }
            else e.Effects = DragDropEffects.None;
            e.Handled = true;
        };
        DragLeave += (_, _) => SetHighlight(false);
        Drop += (_, e) =>
        {
            SetHighlight(false);
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0)
            {
                Flash("Sending…");
                onDropFiles(files);
            }
            e.Handled = true;
        };
    }

    void PositionTopCenter()
    {
        var work = SystemParameters.WorkArea;
        Left = work.Left + (work.Width - Width) / 2;
        Top = work.Top + 6;
    }

    void SetHighlight(bool on)
    {
        if (highlighted == on) return;
        highlighted = on;
        outer.BorderBrush = on ? Theme.Accent : new SolidColorBrush(Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF));
        outer.BorderThickness = new Thickness(on ? 1.5 : 1);
        inner.Background = on ? new SolidColorBrush(Color.FromArgb(0x2A, 0x19, 0x67, 0xF3)) : Brushes.Transparent;
        inner.BorderBrush = on ? new SolidColorBrush(Color.FromArgb(0xAA, 0x66, 0xA8, 0xFF)) : new SolidColorBrush(Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF));
    }

    public void UpdateState()
    {
        string? name = destination();
        title.Text = name == null ? "Drop to send" : $"Send to {name}";
        subtitle.Text = name == null ? "Drop files or click to open" : "Drop files or folders here";
    }

    public async void Flash(string message)
    {
        title.Text = message;
        await Task.Delay(2000);
        UpdateState();
    }
}
