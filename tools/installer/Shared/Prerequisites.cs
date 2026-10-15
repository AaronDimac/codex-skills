using System.Net.Http;
using System.IO;
using System.Reflection;
using System.Text.Json.Nodes;

namespace AgentSkills.Installer;

public static class Prerequisites
{
    public static string PinnedPowerShell
    {
        get
        {
            using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("toolchain.json")!;
            return JsonNode.Parse(stream)!["powershellVersion"]!.GetValue<string>();
        }
    }

    public static async Task<string?> FindPowerShellAsync()
    {
        foreach (var folder in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            if (string.IsNullOrWhiteSpace(folder)) continue;
            var path = Path.Combine(folder.Trim('"'), "pwsh.exe");
            if (!File.Exists(path)) continue;
            try
            {
                var run = await ProcessRunner.RunAsync(path, ["-NoProfile", "-Command", "$PSVersionTable.PSVersion.ToString()"], timeoutSeconds: 15);
                // Only the first resolved pwsh is valid for helpers launched by an AI client.
                return run.ExitCode == 0 && Version.TryParse(run.Output.Trim(), out var version) && version >= new Version(7, 6) ? path : null;
            }
            catch { return null; }
        }
        return null;
    }

    public static async Task<string> InstallPowerShellAsync()
    {
        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(5) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("AgentSkillsInstaller/0.1.0");
        var version = PinnedPowerShell;
        var asset = $"PowerShell-{version}-win-x64.zip";
        var baseUrl = $"https://github.com/PowerShell/PowerShell/releases/download/v{version}";
        var hashes = await http.GetStringAsync(baseUrl + "/hashes.sha256");
        var bytes = await http.GetByteArrayAsync(baseUrl + "/" + asset);
        BundleFiles.VerifyChecksum(hashes, asset, bytes);
        var directory = Path.Combine(InstallerPaths.DirectoryFor("runtimes"), "powershell-" + version);
        if (!Directory.Exists(directory))
        {
            var stage = directory + ".staging-" + Guid.NewGuid().ToString("N");
            try { BundleFiles.Extract(bytes, stage); Directory.Move(stage, directory); }
            finally { if (Directory.Exists(stage)) Directory.Delete(stage, true); }
        }
        else BundleFiles.VerifyExtracted(bytes, directory);
        var executable = Path.Combine(directory, "pwsh.exe");
        var run = await ProcessRunner.RunAsync(executable, ["-NoProfile", "-Command", "$PSVersionTable.PSVersion.ToString()"], timeoutSeconds: 30);
        if (run.ExitCode != 0 || run.Output.Trim() != version) throw new IOException("PowerShell installation could not be verified.");
        var userPath = Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.User) ?? "";
        var entries = userPath.Split(';', StringSplitOptions.RemoveEmptyEntries).Where(p => !string.Equals(p.TrimEnd('\\'), directory.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase));
        Environment.SetEnvironmentVariable("Path", directory + ";" + string.Join(';', entries), EnvironmentVariableTarget.User);
        // Refresh this process; already-running agent applications must be restarted.
        var machine = Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.Machine) ?? "";
        Environment.SetEnvironmentVariable("PATH", machine + ";" + Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.User));
        if (await FindPowerShellAsync() is null) throw new IOException("PowerShell was installed, but an older system PATH entry takes precedence. Adjust PATH to resolve PowerShell 7.6+ first, then recheck. No skills were installed.");
        return executable;
    }
}
