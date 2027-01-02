using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Lightspeed;

static class Theme
{
    public static readonly Brush Surface = Freeze(0xF3, 0xF3, 0xF5);
    public static readonly Brush SurfaceHover = Freeze(0xE7, 0xE7, 0xEC);
    public static readonly Brush SurfacePressed = Freeze(0xDB, 0xDB, 0xE2);
    public static readonly Brush White = Brushes.White;
    public static readonly Brush Hairline = Freeze(0xE2, 0xE2, 0xE6);
    public static readonly Brush Divider = Freeze(0xE8, 0xE8, 0xEC);
    public static readonly Brush TextPrimary = Freeze(0x1D, 0x1D, 0x1F);
    public static readonly Brush TextMuted = Freeze(0x6E, 0x6E, 0x73);
    public static readonly Brush TextSubtle = Freeze(0x8E, 0x8E, 0x93);
    public static readonly Brush Accent = Freeze(0x0B, 0x5B, 0xF0);
    public static readonly Brush RowHover = Freeze(0xF2, 0xF2, 0xF7);
    public static readonly Brush PillUsbBg = Freeze(0xE1, 0xEC, 0xFF);
    public static readonly Brush PillUsbFg = Freeze(0x0B, 0x5F, 0xD7);
    public static readonly Brush PillWifiBg = Freeze(0xE0, 0xF2, 0xFE);
    public static readonly Brush PillWifiFg = Freeze(0x02, 0x84, 0xC7);
    public static readonly Brush PillOffBg = Freeze(0xE8, 0xE8, 0xED);
    public static readonly Brush PillOffFg = Freeze(0x6E, 0x6E, 0x73);
    public static readonly Brush SearchBg = Freeze(0xE6, 0xE6, 0xEA);
    public static readonly Brush StopBg = Freeze(0xFA, 0xE9, 0xEA);
    public static readonly Brush StopHover = Freeze(0xF6, 0xD8, 0xDA);
    public static readonly Brush StopFg = Freeze(0xD9, 0x38, 0x29);
    public static readonly Brush SegEmpty = Freeze(0xE1, 0xE1, 0xE6);
    public static readonly Brush SegLead = Freeze(0x99, 0xD4, 0xFA);
    public static readonly Brush SegUsb = Freeze(0x0B, 0x5B, 0xF0);
    public static readonly Brush SegWifi = Freeze(0x14, 0xB7, 0xE8);
    public static readonly Brush FolderBlue = Freeze(0x52, 0xA8, 0xEE);
    public static readonly Brush FileGray = Freeze(0x8E, 0x8E, 0x93);
    public static readonly Brush Green = Freeze(0x16, 0xA3, 0x4A);
    public static readonly FontFamily UiFont = LoadFont();

    // Names in scripts that Schibsted Grotesk does not cover fall back to Segoe UI.
    static FontFamily LoadFont()
    {
        // Reading the scheme registers pack: URIs even before the application starts.
        var root = new Uri(System.IO.Packaging.PackUriHelper.UriSchemePack + "://application:,,,/");
        return new(root, "./Fonts/#Schibsted Grotesk, Segoe UI Variable Text, Segoe UI");
    }

    static SolidColorBrush Freeze(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }

    public static string FormatBytes(long bytes)
    {
        string[] units = ["B", "KB", "MB", "GB", "TB"];
        double value = Math.Max(0, bytes);
        int unit = 0;
        while (value >= 1000 && unit < units.Length - 1) { value /= 1000; unit++; }
        return unit == 0 ? $"{value:0} B" : value >= 100 ? $"{value:0.#} {units[unit]}" : $"{value:0.##} {units[unit]}";
    }

    public static UIElement BrandMark(double size = 24)
    {
        var grid = new Grid { Width = size, Height = size };
        grid.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(size * 0.25),
            Background = new LinearGradientBrush(Color.FromRgb(0x2A, 0x2A, 0x2C), Color.FromRgb(0x0A, 0x0A, 0x0A), 90),
        });
        var canvas = new Viewbox { Width = size * 0.78, Height = size * 0.78, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var shapes = new Canvas { Width = 48, Height = 48 };
        var fg = new LinearGradientBrush(Color.FromArgb(0xEE, 0xFF, 0xFF, 0xFF), Color.FromArgb(0x98, 0xFF, 0xFF, 0xFF), 90);
        void Add(string data) => shapes.Children.Add(new Path { Data = Geometry.Parse(data), Fill = fg });
        Add("M15,15 A9,9 0 0,0 15,33 Z");
        Add("M24,15 A9,9 0 0,0 24,33 Z");
        shapes.Children.Add(new Ellipse { Width = 18, Height = 18, Fill = fg, Margin = new Thickness(24, 15, 0, 0) });
        canvas.Child = shapes;
        grid.Children.Add(canvas);
        return grid;
    }

    public static Path Icon(string data, Brush stroke, double size = 15, double thickness = 1.6, bool fill = false) => new()
    {
        Data = Geometry.Parse(data),
        Width = size,
        Height = size,
        Stretch = Stretch.Uniform,
        Stroke = fill ? null : stroke,
        StrokeThickness = fill ? 0 : thickness,
        StrokeStartLineCap = PenLineCap.Round,
        StrokeEndLineCap = PenLineCap.Round,
        StrokeLineJoin = PenLineJoin.Round,
        Fill = fill ? stroke : null,
        VerticalAlignment = VerticalAlignment.Center,
        HorizontalAlignment = HorizontalAlignment.Center,
    };

    public const string IconPc = "M3,5 H21 V16 H3 Z M8,20 H16 M12,16 V20";
    public const string IconPhone = "M7,2 H17 A2,2 0 0,1 19,4 V20 A2,2 0 0,1 17,22 H7 A2,2 0 0,1 5,20 V4 A2,2 0 0,1 7,2 Z M10.5,18.5 H13.5";
    public const string IconFolderFilled = "M2,6 C2,4.9 2.9,4 4,4 H9 L11,6.5 H20 C21.1,6.5 22,7.4 22,8.5 V18 C22,19.1 21.1,20 20,20 H4 C2.9,20 2,19.1 2,18 Z";
    public const string IconFolderOutline = "M3,6.5 A2,2 0 0,1 5,4.5 H9.5 L11.5,7 H19 A2,2 0 0,1 21,9 V17.5 A2,2 0 0,1 19,19.5 H5 A2,2 0 0,1 3,17.5 Z";
    public const string IconFile = "M6,2 H14 L19,7 V20 A2,2 0 0,1 17,22 H6 A2,2 0 0,1 4,20 V4 A2,2 0 0,1 6,2 Z M14,2 V7 H19";
    public const string IconSearch = "M11,4 A7,7 0 1,0 11,18 A7,7 0 1,0 11,4 M16.5,16.5 L20.5,20.5";
    public const string IconBack = "M14.5,6 L8.5,12 L14.5,18";
    public const string IconForward = "M9.5,6 L15.5,12 L9.5,18";
    public const string IconUp = "M12,18.5 V5.5 M7,10.5 L12,5.5 L17,10.5";
    public const string IconDownload = "M12,3 V14 M7.5,9.5 L12,14 L16.5,9.5 M4,17 V19.5 A1.5,1.5 0 0,0 5.5,21 H18.5 A1.5,1.5 0 0,0 20,19.5 V17";
    public const string IconUpload = "M12,16 V5 M7.5,9.5 L12,5 L16.5,9.5 M4,17 V19.5 A1.5,1.5 0 0,0 5.5,21 H18.5 A1.5,1.5 0 0,0 20,19.5 V17";
    public const string IconRefresh = "M20,11 A8,8 0 1,0 18.4,16.8 M20,5 V11 H14";
    public const string IconWifi = "M2,8.5 Q12,1 22,8.5 M5.5,12.5 Q12,7.5 18.5,12.5 M9,16 Q12,13.5 15,16 M12,19.2 L12,19.3";
    public const string IconClock = "M12,3 A9,9 0 1,0 12,21 A9,9 0 1,0 12,3 M12,7 V12 L15.5,14";
    public const string IconPause = "M8,6 V18 M16,6 V18";
    public const string IconUsb = "M12,3 V19 M12,15 L7,12 V9 M12,12 L17,9 V6 M12,3 L10.5,5.5 H13.5 Z";
    public const string IconAntenna = "M12,11 A1.5,1.5 0 1,0 12,14 A1.5,1.5 0 1,0 12,11 M12,14 V21 M8,16 A5.5,5.5 0 0,1 8,9 M16,9 A5.5,5.5 0 0,1 16,16 M5,19 A9.5,9.5 0 0,1 5,6 M19,6 A9.5,9.5 0 0,1 19,19";
    public const string IconClose = "M7,7 L17,17 M17,7 L7,17";

    public static Button PillButton(UIElement content, Brush? background = null, Brush? hover = null,
        Brush? border = null, double radius = 15, Thickness? padding = null, string? tooltip = null)
    {
        var bg = background ?? White;
        var hv = hover ?? SurfaceHover;
        var button = new Button
        {
            Content = content,
            Background = bg,
            BorderBrush = border ?? Brushes.Transparent,
            BorderThickness = new Thickness(border == null ? 0 : 1),
            Padding = padding ?? new Thickness(12, 6, 12, 6),
            Cursor = Cursors.Hand,
            Foreground = TextPrimary,
            FontFamily = UiFont,
            FontSize = 12.5,
            VerticalAlignment = VerticalAlignment.Center,
            ToolTip = tooltip,
        };
        var tpl = new ControlTemplate(typeof(Button));
        var bd = new FrameworkElementFactory(typeof(Border), "bd");
        bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
        bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
        bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
        bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(radius));
        bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
        var cp = new FrameworkElementFactory(typeof(ContentPresenter));
        cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        cp.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
        bd.AppendChild(cp);
        tpl.VisualTree = bd;

        var hoverTrigger = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
        hoverTrigger.Setters.Add(new Setter(Border.BackgroundProperty, hv, "bd"));
        var pressTrigger = new Trigger { Property = ButtonBase.IsPressedProperty, Value = true };
        pressTrigger.Setters.Add(new Setter(Border.BackgroundProperty, SurfacePressed, "bd"));
        var disabledTrigger = new Trigger { Property = UIElement.IsEnabledProperty, Value = false };
        disabledTrigger.Setters.Add(new Setter(UIElement.OpacityProperty, 0.42));
        tpl.Triggers.Add(hoverTrigger);
        tpl.Triggers.Add(pressTrigger);
        tpl.Triggers.Add(disabledTrigger);

        button.Template = tpl;
        return button;
    }

    public static Button TextAction(string label, Brush? fg = null, double fontSize = 12.5)
    {
        var btn = PillButton(new TextBlock
        {
            Text = label,
            Foreground = fg ?? TextPrimary,
            FontSize = fontSize,
            FontWeight = FontWeights.Medium,
        }, Brushes.Transparent, SurfaceHover, null, 7, new Thickness(9, 4, 9, 4));
        return btn;
    }

    public static Button IconButton(string pathData, string tooltip, double size = 30, double iconSize = 15, Brush? fg = null) =>
        PillButton(Icon(pathData, fg ?? TextMuted, iconSize), Brushes.Transparent, SurfaceHover, null, size / 2,
            new Thickness(0), tooltip).Also(b => { b.Width = size; b.Height = size; });

    public static T Also<T>(this T value, Action<T> init) { init(value); return value; }

    public static Style FileRowStyle()
    {
        var style = new Style(typeof(ListBoxItem));
        style.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(10, 6, 12, 6)));
        style.Setters.Add(new Setter(Control.MarginProperty, new Thickness(0, 1, 0, 1)));
        style.Setters.Add(new Setter(Control.ForegroundProperty, TextPrimary));
        style.Setters.Add(new Setter(Control.BackgroundProperty, Brushes.Transparent));
        style.Setters.Add(new Setter(Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Stretch));
        style.Setters.Add(new Setter(Control.FontFamilyProperty, UiFont));

        var tpl = new ControlTemplate(typeof(ListBoxItem));
        var bd = new FrameworkElementFactory(typeof(Border), "bd");
        bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
        bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(7));
        bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));
        var cp = new FrameworkElementFactory(typeof(ContentPresenter));
        cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty));
        bd.AppendChild(cp);
        tpl.VisualTree = bd;

        var hover = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
        hover.Setters.Add(new Setter(Border.BackgroundProperty, RowHover, "bd"));
        var sel = new Trigger { Property = ListBoxItem.IsSelectedProperty, Value = true };
        sel.Setters.Add(new Setter(Border.BackgroundProperty, Accent, "bd"));
        sel.Setters.Add(new Setter(Control.ForegroundProperty, White));
        tpl.Triggers.Add(hover);
        tpl.Triggers.Add(sel);

        style.Setters.Add(new Setter(Control.TemplateProperty, tpl));
        return style;
    }

    public static TextBox RoundedInput(string? placeholder = null, double height = 30)
    {
        var box = new TextBox
        {
            Height = height,
            Padding = new Thickness(10, 0, 10, 0),
            VerticalContentAlignment = VerticalAlignment.Center,
            FontFamily = UiFont,
            FontSize = 12.5,
            Foreground = TextPrimary,
            Background = White,
            BorderBrush = Hairline,
            BorderThickness = new Thickness(1),
            ToolTip = placeholder,
        };
        var tpl = new ControlTemplate(typeof(TextBox));
        var bd = new FrameworkElementFactory(typeof(Border), "bd");
        bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
        bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
        bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
        bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(8));
        var sv = new FrameworkElementFactory(typeof(ScrollViewer), "PART_ContentHost");
        sv.SetValue(FrameworkElement.MarginProperty, new Thickness(2, 0, 2, 0));
        sv.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        bd.AppendChild(sv);
        tpl.VisualTree = bd;
        box.Template = tpl;
        return box;
    }

    public static Border PillBadge(UIElement content, Brush background, Thickness? padding = null) => new()
    {
        Background = background,
        CornerRadius = new CornerRadius(11),
        Padding = padding ?? new Thickness(9, 3, 9, 3),
        VerticalAlignment = VerticalAlignment.Center,
        Child = content,
    };

    public static StackPanel BadgeContent(string iconData, string text, Brush color)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        sp.Children.Add(Icon(iconData, color, 11.5, 1.7));
        sp.Children.Add(new TextBlock
        {
            Text = text,
            Foreground = color,
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(5, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center,
        });
        return sp;
    }
}
