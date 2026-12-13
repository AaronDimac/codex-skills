using System.Net.Http;
using System.IO;
using System.Reflection;
using System.Text.Json.Nodes;

namespace AgentSkills.Installer;

public sealed record ReleaseInfo(string Tag, string Page, JsonArray Assets);
public sealed class ReleaseService : IDisposable
{
    private readonly HttpClient http;
    private readonly Func<string, IEnumerable<string>, Task<ProcessResult>> runVerifier;
    public ReleaseService(HttpClient? client = null, Func<string, IEnumerable<string>, Task<ProcessResult>>? verifier = null)
    {
        http = client ?? new HttpClient { Timeout = TimeSpan.FromMinutes(5) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("AgentSkillsInstaller/0.1.0");
        runVerifier = verifier ?? ((_, args) => ProcessRunner.RunAsync(FindGitHubCli(Environment.GetEnvironmentVariable("PATH"), Environment.CurrentDirectory), args, timeoutSeconds: 120));
    }

    internal static string FindGitHubCli(string? path, string workingDirectory)
    {
        var executable = OperatingSystem.IsWindows() ? "gh.exe" : "gh";
        var comparison = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        var working = Path.TrimEndingDirectorySeparator(Path.GetFullPath(workingDirectory));
        foreach (var entry in (path ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            var folder = entry.Trim().Trim('"');
            if (!Path.IsPathFullyQualified(folder)) continue;
            try
            {
                var full = Path.TrimEndingDirectorySeparator(Path.GetFullPath(folder));
                if (string.Equals(full, working, comparison)) continue;
                var candidate = Path.Combine(full, executable);
                if (File.Exists(candidate)) return candidate;
            }
            catch (ArgumentException) { }
        }
        throw new IOException("GitHub CLI was not found on an absolute PATH entry outside the current directory. Install GitHub CLI, then retry.");
    }

    private async Task VerifyAttestationAsync(byte[] bytes, string commit)
    {
        var path = Path.GetTempFileName();
        try
        {
            await File.WriteAllBytesAsync(path, bytes);
            ProcessResult result;
            try
            {
                result = await runVerifier("gh", ["attestation", "verify", path, "--repo", "AaronDimac/codex-skills",
                    "--signer-workflow", "AaronDimac/codex-skills/.github/workflows/installer-release.yml",
                    "--source-ref", "refs/heads/main", "--source-digest", commit, "--deny-self-hosted-runners"]);
            }
            catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or TimeoutException or OperationCanceledException)
            {
                throw new IOException("GitHub CLI attestation verification could not run. Install GitHub CLI and authenticate if needed, then retry.", ex);
            }
            if (result.ExitCode != 0) throw new InvalidDataException("GitHub build attestation verification failed. No downloaded source was loaded. " + result.Error);
        }
        finally { File.Delete(path); }
    }

    public async Task<ReleaseInfo> LatestAsync()
    {
        // The repo can publish plugin releases independently of the application.
        for (var page = 1; page <= 10; page++)
        {
            var data = JsonNode.Parse(await http.GetStringAsync($"https://api.github.com/repos/AaronDimac/codex-skills/releases?per_page=100&page={page}"))!.AsArray();
            var releases = data.Where(n => n is not null && n["draft"]?.GetValue<bool>() != true && n["prerelease"]?.GetValue<bool>() != true)
                .Where(n => n!["tag_name"]!.GetValue<string>().StartsWith("installer-v", StringComparison.Ordinal))
                .Select(n => new ReleaseInfo(n!["tag_name"]!.GetValue<string>(), n["html_url"]!.GetValue<string>(), n["assets"]!.DeepClone().AsArray())).ToArray();
            if (releases.Length > 0) return releases[0];
            if (data.Count < 100) break;
        }
        throw new IOException("No stable installer release is published yet. Select a local checkout, or use the bundle included in a published installer.");
    }

    private static string Asset(ReleaseInfo release, string name)
    {
        var matches = release.Assets.Where(n => n?["name"]?.GetValue<string>() == name).ToArray();
        if (matches.Length != 1) throw new InvalidDataException($"Release is missing {name}.");
        var url = matches[0]!["browser_download_url"]!.GetValue<string>();
        if (!url.StartsWith("https://github.com/AaronDimac/codex-skills/releases/download/", StringComparison.Ordinal)) throw new InvalidDataException("Unexpected release asset host or repository.");
        return url;
    }

    public async Task<string> DownloadAsync(ReleaseInfo release)
    {
        if (!System.Text.RegularExpressions.Regex.IsMatch(release.Tag, @"\Ainstaller-v[0-9]+\.[0-9]+\.[0-9]+\z")) throw new InvalidDataException("Invalid installer release tag.");
        var commitJson = JsonNode.Parse(await http.GetStringAsync($"https://api.github.com/repos/AaronDimac/codex-skills/commits/{Uri.EscapeDataString(release.Tag)}"));
        var commit = commitJson?["sha"]?.GetValue<string>();
        if (commit is null || !System.Text.RegularExpressions.Regex.IsMatch(commit, @"\A[0-9a-f]{40}\z")) throw new InvalidDataException("The release tag did not resolve to a valid commit.");
        var hashes = await http.GetStringAsync(Asset(release, "checksums.sha256"));
        var catalogBytes = await http.GetByteArrayAsync(Asset(release, "catalog.json"));
        BundleFiles.VerifyChecksum(hashes, "catalog.json", catalogBytes);
        await VerifyAttestationAsync(catalogBytes, commit);
        var catalog = JsonNode.Parse(catalogBytes)!.AsObject();
        if (catalog["schemaVersion"]?.GetValue<int>() != 1) throw new InvalidDataException("This catalog requires a different installer version.");
        if (catalog["installerVersion"]?.GetValue<string>() != release.Tag["installer-v".Length..]) throw new InvalidDataException("Catalog version does not match the release tag.");
        var minimum = Version.Parse(catalog["minimumInstallerVersion"]!.GetValue<string>());
        var current = Assembly.GetExecutingAssembly().GetName().Version!;
        if (current < minimum) throw new InvalidDataException("Update the installer app before using this release.");
        var bytes = await http.GetByteArrayAsync(Asset(release, "skill-bundle.zip"));
        var hash = BundleFiles.VerifyChecksum(hashes, "skill-bundle.zip", bytes);
        if (catalog["bundleSha256"]?.GetValue<string>() != hash) throw new InvalidDataException("Catalog and skill bundle do not match.");
        await VerifyAttestationAsync(bytes, commit);
        return CacheBundle(bytes);
    }

    public static string CacheBundle(byte[] bytes)
    {
        var hash = BundleFiles.Hash(bytes);
        var bundles = InstallerPaths.DirectoryFor("bundles");
        var destination = Path.Combine(bundles, hash);
        // Cache reuse requires checking its inventory, not just the presence of a marker file.
        if (Directory.Exists(destination))
        {
            VerifyCache(bytes, destination);
            return destination;
        }
        var stage = Path.Combine(bundles, ".staging-" + Guid.NewGuid().ToString("N"));
        try
        {
            BundleFiles.Extract(bytes, stage);
            ValidateSource(stage);
            File.WriteAllBytes(Path.Combine(stage, ".installer-bundle.zip"), bytes);
            Directory.Move(stage, destination);
            return destination;
        }
        finally { if (Directory.Exists(stage)) Directory.Delete(stage, true); }
    }

    private static void VerifyCache(byte[] bytes, string destination)
    {
        BundleFiles.VerifyExtracted(bytes, destination, ".installer-bundle.zip");
        ValidateSource(destination);
    }

    public static void ValidateSource(string source)
    {
        foreach (var path in new[] { ".agents/plugins/marketplace.json", "scripts/invoke-skill-installer.ps1", "tests/toolchain.json" })
            if (!File.Exists(BundleFiles.ContainedPath(source, path))) throw new InvalidDataException("Select the root of a compatible skills checkout or release bundle.");
    }

    public static void ValidateCachedBundle(string source)
    {
        var bytes = File.ReadAllBytes(BundleFiles.ContainedPath(source, ".installer-bundle.zip"));
        if (!string.Equals(Path.GetFileName(source), BundleFiles.Hash(bytes), StringComparison.OrdinalIgnoreCase)) throw new IOException("The cached bundle archive was modified. Select a trusted local checkout or download another release.");
        VerifyCache(bytes, source);
    }

    public static string? EmbeddedBundle()
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("skill-bundle.zip");
        if (stream is null) return null;
        using var memory = new MemoryStream(); stream.CopyTo(memory);
        return CacheBundle(memory.ToArray());
    }

    public void Dispose() => http.Dispose();
}
