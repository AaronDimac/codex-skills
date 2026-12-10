using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace AgentSkills.Installer;

public static class InstallerPaths
{
    public static string Root { get; } = Environment.GetEnvironmentVariable("AGENT_SKILLS_INSTALLER_DATA_ROOT") ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AgentSkillsInstaller");
    public static string DirectoryFor(string name) { var path = Path.Combine(Root, name); Directory.CreateDirectory(path); return path; }
}

public static class BundleFiles
{
    public static string Hash(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();

    public static string ContainedPath(string root, string relative)
    {
        var prefix = Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
        if (string.IsNullOrWhiteSpace(relative) || Path.IsPathRooted(relative) || relative.Contains(':'))
            throw new InvalidDataException("Archive contains an invalid path.");
        var target = Path.GetFullPath(Path.Combine(prefix, relative.Replace('/', Path.DirectorySeparatorChar).Replace('\\', Path.DirectorySeparatorChar)));
        if (!target.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Archive path escapes the destination.");
        for (var cursor = target; !string.IsNullOrEmpty(cursor); cursor = Path.GetDirectoryName(cursor))
            if ((File.Exists(cursor) || Directory.Exists(cursor)) && File.GetAttributes(cursor).HasFlag(FileAttributes.ReparsePoint))
                throw new InvalidDataException("Linked archive destinations are not supported.");
        return target;
    }

    public static void Extract(byte[] bytes, string destination)
    {
        using var archive = new ZipArchive(new MemoryStream(bytes), ZipArchiveMode.Read);
        if (archive.Entries.Count > 20000 || archive.Entries.Sum(e => e.Length) > 1024L * 1024 * 1024)
            throw new InvalidDataException("Archive exceeds installer limits.");
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        // Validate the entire archive before writing any entries.
        foreach (var entry in archive.Entries)
        {
            var target = ContainedPath(destination, entry.FullName);
            if (!names.Add(target)) throw new InvalidDataException("Archive contains duplicate paths.");
            if (((entry.ExternalAttributes >> 16) & 0xF000) == 0xA000) throw new InvalidDataException("Archive links are not supported.");
        }
        foreach (var entry in archive.Entries)
        {
            var target = ContainedPath(destination, entry.FullName);
            if (entry.FullName.EndsWith('/') || entry.FullName.EndsWith('\\')) { Directory.CreateDirectory(target); continue; }
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            using var output = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            using var input = entry.Open(); input.CopyTo(output);
        }
    }

    public static string VerifyChecksum(string hashes, string name, byte[] bytes)
    {
        var matches = hashes.Split('\n').Select(l => l.Trim().Split((char[]?)null, 2, StringSplitOptions.RemoveEmptyEntries))
            .Where(p => p.Length == 2 && p[1].TrimStart('*') == name).ToArray();
        if (matches.Length != 1 || !string.Equals(matches[0][0], Hash(bytes), StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"Checksum verification failed for {name}.");
        return matches[0][0].ToLowerInvariant();
    }

    public static void VerifyExtracted(byte[] bytes, string destination, params string[] permittedExtras)
    {
        destination = Path.GetFullPath(destination);
        using var archive = new ZipArchive(new MemoryStream(bytes));
        var expected = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in archive.Entries.Where(e => !e.FullName.EndsWith('/') && !e.FullName.EndsWith('\\')))
        {
            var target = ContainedPath(destination, entry.FullName); expected.Add(target);
            if (!File.Exists(target)) throw new IOException("Cached files are incomplete. Download a fresh release.");
            using var input = entry.Open(); using var memory = new MemoryStream(); input.CopyTo(memory);
            if (Hash(memory.ToArray()) != Hash(File.ReadAllBytes(target))) throw new IOException("Cached files were modified. Select a local source for customizations, or download a fresh release.");
        }
        foreach (var extra in permittedExtras) expected.Add(ContainedPath(destination, extra));
        var pending = new Stack<string>(); pending.Push(destination);
        while (pending.TryPop(out var folder))
        {
            foreach (var path in Directory.EnumerateFileSystemEntries(folder))
            {
                _ = ContainedPath(destination, Path.GetRelativePath(destination, path));
                var attributes = File.GetAttributes(path);
                if (attributes.HasFlag(FileAttributes.ReparsePoint)) throw new IOException("Cached files contain a link.");
                if (attributes.HasFlag(FileAttributes.Directory)) pending.Push(path);
                else if (!expected.Contains(path)) throw new IOException("Cached files contain unexpected additions. Select a local source for customizations.");
            }
        }
    }
}

public sealed record ProcessResult(int ExitCode, string Output, string Error);
public static class ProcessRunner
{
    public static async Task<ProcessResult> RunAsync(string executable, IEnumerable<string> arguments, Action<string>? line = null, int timeoutSeconds = 600)
    {
        var start = new ProcessStartInfo(executable) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8 };
        foreach (var arg in arguments) start.ArgumentList.Add(arg);
        using var process = Process.Start(start) ?? throw new IOException($"Could not start {executable}.");
        var output = new StringBuilder(); var error = new StringBuilder();
        async Task ReadAsync(StreamReader reader, StringBuilder buffer)
        {
            while (await reader.ReadLineAsync() is { } text)
            {
                if (buffer.Length + text.Length > 4 * 1024 * 1024) throw new InvalidDataException("Process output exceeded 4 MiB.");
                buffer.AppendLine(text); line?.Invoke(text);
            }
        }
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSeconds));
        try
        {
            var readOut = ReadAsync(process.StandardOutput, output); var readError = ReadAsync(process.StandardError, error);
            var exit = process.WaitForExitAsync(deadline.Token);
            // A failed reader must terminate the process rather than wait on a blocked pipe.
            while (!exit.IsCompleted)
            {
                var ready = await Task.WhenAny(exit, readOut, readError, Task.Delay(100, deadline.Token));
                if (readOut.IsFaulted) await readOut;
                if (readError.IsFaulted) await readError;
                if (deadline.IsCancellationRequested) throw new TimeoutException("Installer operation timed out.");
                if (ready == readOut || ready == readError) await Task.Delay(30, deadline.Token);
            }
            await exit; await Task.WhenAll(readOut, readError);
            return new(process.ExitCode, output.ToString(), error.ToString());
        }
        finally { if (!process.HasExited) { process.Kill(entireProcessTree: true); await process.WaitForExitAsync(); } }
    }
}

public sealed class InstallerBackend(string powerShell, string sourceRoot, bool verifyBundle = false)
{
    public async Task<JsonObject> InvokeAsync(string action, JsonObject request, Action<JsonObject>? progress = null)
    {
        if (verifyBundle) await Task.Run(() => ReleaseService.ValidateCachedBundle(sourceRoot));
        request["schemaVersion"] ??= 2;
        var path = Path.Combine(InstallerPaths.DirectoryFor("requests"), Guid.NewGuid().ToString("N") + ".json");
        var logPath = Path.Combine(InstallerPaths.DirectoryFor("logs"), DateTime.UtcNow.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N") + ".ndjson");
        JsonObject? result = null;
        await File.WriteAllTextAsync(path, request.ToJsonString());
        using var log = new StreamWriter(logPath, false, Encoding.UTF8) { AutoFlush = true };
        var gate = new object();
        try
        {
            var run = await ProcessRunner.RunAsync(powerShell,
                ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", Path.Combine(sourceRoot, "scripts", "invoke-skill-installer.ps1"), "-Action", action, "-RequestPath", path],
                text =>
                {
                    lock (gate)
                    {
                        log.WriteLine(text);
                        try
                        {
                            if (JsonNode.Parse(text) is JsonObject record)
                            {
                                if (record["type"]?.GetValue<string>() == "result") result = record["data"]?.DeepClone().AsObject();
                                else progress?.Invoke(record);
                            }
                        }
                        catch (JsonException) { progress?.Invoke(new JsonObject { ["type"] = "log", ["data"] = new JsonObject { ["message"] = text } }); }
                    }
                }, 1800);
            if (result is null) throw new IOException($"Installer returned no structured result. {run.Error} Log: {logPath}");
            result["logPath"] = logPath;
            if (run.ExitCode != 0 && result["status"]?.GetValue<string>() != "failed") throw new IOException($"Installer exited with code {run.ExitCode}. Log: {logPath}");
            return result;
        }
        finally { File.Delete(path); }
    }
}
