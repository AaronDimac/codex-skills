using System.Windows;
using System.IO;

namespace AgentSkills.Installer;
public partial class App : Application
{
    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var window = new MainWindow(); MainWindow = window;
        var smoke = e.Args.FirstOrDefault(a => a.StartsWith("--smoke-test=", StringComparison.Ordinal));
        if (smoke is null) { window.Show(); return; }
        var output = Path.GetFullPath(smoke["--smoke-test=".Length..]);
        Directory.CreateDirectory(output);
        window.Left = -20000; window.Top = -20000; window.ShowInTaskbar = false;
        window.Show();
        try { await window.RenderSmokeTestAsync(output); File.WriteAllText(Path.Combine(output, "result.txt"), "Desktop smoke passed: embedded catalog search and selection, review and navigation, portable installation in a disposable workspace, and setup and review renders at default and minimum sizes."); Shutdown(0); }
        catch (Exception ex) { File.WriteAllText(Path.Combine(output, "result.txt"), ex.ToString()); Shutdown(1); }
    }
}
