using System.Globalization;
using System.Windows;
using System.Windows.Data;
using System.Windows.Media;

namespace AgentSkills.Installer;

public sealed class AccentTextBrushConverter : IValueConverter
{
    public object Convert(object value, Type targetType, object parameter, CultureInfo culture)
    {
        if (value is not SolidColorBrush background) return DependencyProperty.UnsetValue;
        if (SystemParameters.HighContrast) return SystemColors.HighlightTextBrush;

        var color = background.Color;
        double luminance = 0.2126 * Linear(color.R) + 0.7152 * Linear(color.G) + 0.0722 * Linear(color.B);
        // At this luminance, black and white have equal WCAG contrast.
        return luminance > 0.1791288 ? Brushes.Black : Brushes.White;
    }

    public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture)
        => throw new NotSupportedException();

    private static double Linear(byte channel)
    {
        double value = channel / 255.0;
        return value <= 0.04045 ? value / 12.92 : Math.Pow((value + 0.055) / 1.055, 2.4);
    }
}
