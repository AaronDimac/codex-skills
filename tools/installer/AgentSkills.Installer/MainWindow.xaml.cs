using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using Microsoft.Win32;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using System.Windows.Input;
using System.Windows.Automation.Peers;

namespace AgentSkills.Installer;

public sealed class SkillChoice
{
    public bool Selected { get; set; }
    public required string Name { get; init; }
    public required string Title { get; init; }
    public required string Version { get; init; }
    public required string Description { get; init; }
    public required string? Installed { get; init; }
    public string Identity => $" · {Name} · v{Version}";
    public string AccessibleDetails => $"{Name}, version {Version}. {Description} {Installed}".TrimEnd();
}

public sealed record ProjectCandidate(string Path, string Label, string EditorVersion);

public partial class MainWindow : Window
{
    private readonly ObservableCollection<SkillChoice> choices = [];
    private readonly ReleaseService releases = new();
    private readonly string statePath = Path.Combine(InstallerPaths.Root, "settings.json");
    private string? powerShell;
    private string sourceMode = "release";
    private JsonObject? plan;
    private string? reviewedRequest;
    private string? logPath;
    private string? cancelPath;
    private bool busy;
    private bool loadingSettings;
    private bool applyBlocked;
    private string lastDiscovery = "";
    private readonly DispatcherTimer discoveryTimer = new() { Interval = TimeSpan.FromMilliseconds(600) };
    private readonly List<string> knownWorkspaces = [];
    private readonly List<string> knownProjects = [];
    private readonly TaskCompletionSource initialized = new();
    private static readonly string[] Providers = ["Codex", "Claude", "Gemini", "Copilot", "Cursor", "OpenCode", "Agents"];

    public MainWindow()
    {
        InitializeComponent();
        Skills.ItemsSource = choices;
        var skillView = CollectionViewSource.GetDefaultView(choices);
        skillView.SortDescriptions.Add(new SortDescription(nameof(SkillChoice.Title), ListSortDirection.Ascending));
        skillView.SortDescriptions.Add(new SortDescription(nameof(SkillChoice.Name), ListSortDirection.Ascending));
        skillView.Filter = item =>
        {
            var skill = (SkillChoice)item;
            var query = SkillSearch.Text.Trim();
            return (SelectedOnly.IsChecked != true || skill.Selected) &&
                (skill.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                skill.Title.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                skill.Description.Contains(query, StringComparison.OrdinalIgnoreCase));
        };
        UpdateSkillResults();
        discoveryTimer.Tick += async (_, _) =>
        {
            if (busy) return;
            discoveryTimer.Stop();
            if (!string.IsNullOrWhiteSpace(WorkspacePath.Text) && powerShell is not null && choices.Count > 0) await Work(DiscoverProjects);
        };
        foreach (var name in Providers) ClientChoices.Children.Add(new CheckBox { Content = name, Tag = name });
        Loaded += async (_, _) =>
        {
            try
            {
                await Work(async () =>
                {
                    loadingSettings = true;
                    try { LoadSettings(); } finally { loadingSettings = false; }
                    await CheckPowerShell();
                    if (sourceMode == "release" || string.IsNullOrEmpty(SourcePath.Text)) SourcePath.Text = await Task.Run(ReleaseService.EmbeddedBundle) ?? SourcePath.Text;
                    if (powerShell is not null && Directory.Exists(SourcePath.Text)) await LoadCatalog();
                    else Status.Text = "Select a source and check prerequisites to begin.";
                    UpdateButtons();
                    UpdateSetupControls();
                    if (Directory.Exists(WorkspacePath.Text) && powerShell is not null && choices.Count > 0) await DiscoverProjects();
                });
            }
            finally { initialized.TrySetResult(); }
        };
    }

    private InstallerBackend Backend() => new(powerShell ?? throw new InvalidOperationException("Install PowerShell 7.6+ and recheck prerequisites first."), SourcePath.Text, sourceMode == "release");

    private async Task Work(Func<Task> action)
    {
        if (busy) return;
        busy = true; UpdateButtons(); Progress.Visibility = Visibility.Visible;
        // Disable navigation and settings during any operation; cancellation remains available during apply.
        foreach (TabItem tab in Steps.Items) tab.IsEnabled = Steps.SelectedItem == tab;
        foreach (TabItem tab in Steps.Items) if (tab.Content is UIElement content) content.IsEnabled = Steps.Items.IndexOf(tab) == 2;
        RetryButton.IsEnabled = VerifyButton.IsEnabled = false;
        try { await action(); }
        catch (Exception ex) { Announce(ex.Message); ResultText.AppendText(ex.Message + Environment.NewLine); if (Steps.SelectedIndex == 2) OutcomeSummary.Text = "Setup needs attention. " + ex.Message; }
        finally
        {
            busy = false; Progress.Visibility = Visibility.Collapsed; CancelButton.IsEnabled = false; CancelButton.Visibility = Visibility.Collapsed;
            RetryButton.IsEnabled = VerifyButton.IsEnabled = true;
            foreach (TabItem tab in Steps.Items) tab.IsEnabled = true;
            foreach (TabItem tab in Steps.Items) if (tab.Content is UIElement content) content.IsEnabled = true;
            UpdateButtons();
        }
    }

    private async Task CheckPowerShell()
    {
        powerShell = await Prerequisites.FindPowerShellAsync();
        PowerShellButton.Visibility = powerShell is null ? Visibility.Visible : Visibility.Collapsed;
        PrerequisiteStatus.Text = powerShell is null ? "PowerShell 7.6+ is missing or an older version takes precedence on PATH." : $"PowerShell ready: {powerShell}";
    }

    private async Task LoadCatalog()
    {
        ReleaseService.ValidateSource(SourcePath.Text);
        var inspect = await Backend().InvokeAsync("inspect", new JsonObject());
        CheckResult(inspect);
        if (!(inspect["supportedRequestVersions"]?.AsArray().Any(v => v?.GetValue<int>() == 2) ?? false)) throw new InvalidDataException("This source uses an older setup interface. Choose a source compatible with installer 0.2.0 or newer.");
        logPath = inspect["logPath"]?.GetValue<string>();
        choices.Clear();
        foreach (var skill in inspect["catalog"]!.AsArray())
        {
            var name = skill!["name"]!.GetValue<string>();
            var installed = inspect["installations"]!.AsArray().Where(n => n?["name"]?.GetValue<string>() == name && n["exists"]?.GetValue<bool>() == true)
                .Select(n => $"{n!["provider"]}: {n["installedVersion"]?.GetValue<string>() ?? "unmanaged copy"}").ToList();
            foreach (var plugin in inspect["codex"]?["installed"]?.AsArray() ?? [])
                if (plugin?["name"]?.GetValue<string>() == skill["plugin"]?.GetValue<string>()) installed.Add($"Codex marketplace: {plugin!["version"]}");
            choices.Add(new SkillChoice { Name = name, Title = skill["displayName"]!.GetValue<string>(), Version = skill["version"]!.GetValue<string>(), Description = skill["description"]!.GetValue<string>(), Installed = installed.Count == 0 ? null : "Installed for this user: " + string.Join("; ", installed), Selected = name == "unity-scene-context" });
        }
        if (!choices.Any(c => c.Selected) && choices.Count > 0)
        {
            choices[0].Selected = true;
            CollectionViewSource.GetDefaultView(choices).Refresh();
        }
        var codex = inspect["codex"]!;
        CodexStatus.Text = codex["available"]!.GetValue<bool>() ? "Codex marketplace commands are available." : codex["message"]?.ToString();
        UpdateSetupControls();
        UpdateSkillResults();
        plan = null; SaveSettings(); Status.Text = "Choose which skills to install or update.";
    }

    private JsonObject Request()
    {
        var skills = choices.Where(c => c.Selected).Select(c => c.Name).ToArray();
        var clients = ClientChoices.Children.OfType<CheckBox>().Where(c => c.IsChecked == true).Select(c => (string)c.Tag).ToArray();
        if (skills.Length == 0) throw new InvalidOperationException("Choose at least one skill.");
        if (clients.Length == 0) throw new InvalidOperationException("Choose at least one client.");
        if (Scope.SelectedIndex == 1 && !Directory.Exists(WorkspacePath.Text)) throw new InvalidOperationException("Select an existing workspace folder.");
        bool unity = skills.Contains("unity-scene-context");
        bool recommended = SetupMode.SelectedIndex == 0;
        return new JsonObject
        {
            ["schemaVersion"] = 2,
            ["skills"] = new JsonArray(skills.Select(s => JsonValue.Create(s)).ToArray()),
            ["providers"] = new JsonArray(clients.Select(s => JsonValue.Create(s)).ToArray()),
            ["scope"] = Scope.SelectedIndex == 0 ? "User" : "Workspace", ["repoRoot"] = WorkspacePath.Text.Trim(),
            ["codexRoute"] = Scope.SelectedIndex == 0 && CodexRoute.SelectedIndex == 0 ? "marketplace" : "portable",
            ["setupMode"] = recommended ? "recommended" : "advanced",
            ["setupProject"] = unity && (recommended || LiveInspection.IsChecked == true), ["unityProjectRoot"] = ProjectPath.Text.Trim(),
            ["manageUnityCli"] = unity && (recommended || (LiveInspection.IsChecked == true && InstallCli.IsChecked == true)),
            ["manageUnityPipeline"] = unity && (recommended || (LiveInspection.IsChecked == true && InstallCli.IsChecked == true && InstallPipeline.IsChecked == true)),
            ["repairUnityCli"] = !recommended && RepairCli.IsChecked == true,
            ["unityCliPath"] = CliPath.Text.Trim()
        };
    }

    private async Task CreatePlan()
    {
        if (WorkspacePath.Text.Trim() != lastDiscovery && Directory.Exists(WorkspacePath.Text)) await DiscoverProjects();
        var request = Request();
        if (request["setupProject"]!.GetValue<bool>() && string.IsNullOrEmpty(ProjectPath.Text)) throw new InvalidOperationException("Under Unity project, choose the project folder inside the selected repository.");
        var requestText = request.ToJsonString();
        plan = await Backend().InvokeAsync("plan", request);
        CheckResult(plan); reviewedRequest = requestText; logPath = plan["logPath"]?.GetValue<string>();
        ApproveConflicts.IsChecked = ApproveMarketplace.IsChecked = ApproveDependencies.IsChecked = false;
        var operations = plan["operations"]!.AsArray();
        RepairCli.Visibility = operations.Any(op => op!["repairAvailable"]?.GetValue<bool>() == true) ? Visibility.Visible : Visibility.Collapsed;
        int conflictCount = operations.Sum(op => op!["files"]!.AsArray().Count(file => file!["state"]?.ToString() == "conflict"));
        ConflictNotice.Visibility = conflictCount > 0 ? Visibility.Visible : Visibility.Collapsed;
        ConflictSummary.Text = $"Existing files differ from the installer copy ({conflictCount}). Check File changes and technical details, then approve their replacement or go Back and choose a different destination.";
        ApproveMarketplace.Visibility = operations.Any(op => op!["collision"]?.GetValue<bool>() == true) ? Visibility.Visible : Visibility.Collapsed;
        ApproveDependencies.Visibility = operations.Any(op => op!["requiresApproval"]?.GetValue<bool>() == true) ? Visibility.Visible : Visibility.Collapsed;
        applyBlocked = operations.Any(op => op!["action"]?.ToString() == "resolve" || op["blocker"] is not null || op["files"]!.AsArray().Any(f => f!["state"]?.ToString() == "blocked"));
        ReviewSkills.Text = "Selected skills: " + string.Join(", ", choices.Where(skill => skill.Selected).Select(skill => skill.Name));
        ReviewLocations.Text = $"Repository: {WorkspacePath.Text}\nUnity project: {(string.IsNullOrEmpty(ProjectPath.Text) ? "Not selected" : ProjectPath.Text)}";
        var summary = new StringBuilder();
        foreach (var op in operations)
        {
            summary.AppendLine($"{ComponentName(op!["kind"]?.ToString())}: {op["action"]} · {op["destination"]}");
            if (op["installedVersion"] is not null || op["version"] is not null) summary.AppendLine($"  {op["installedVersion"]?.ToString() ?? "Missing"} → {op["version"]}");
            if (op["message"] is not null) summary.AppendLine("  " + op["message"]);
            if (op["pipeline"] is JsonObject pipeline)
            {
                summary.AppendLine($"Pipeline: {pipeline["action"]} · {pipeline["version"]?.ToString() ?? "Missing"} → {pipeline["target"]}\n  {pipeline["message"]}");
                CoreSetupButton.Visibility = pipeline["state"]?.ToString() == "incompatible" ? Visibility.Visible : Visibility.Collapsed;
            }
            if (op["blocker"] is not null) summary.AppendLine("  " + op["blocker"]);
        }
        ReviewSummary.Text = summary.ToString();
        var effects = new List<string>();
        if (operations.Any(op => op!["kind"]?.ToString() == "unityCli" && op["action"]?.ToString() != "keep")) effects.Add("CLI changes affect this user across projects and may change PATH.");
        if (operations.Any(op => op!["kind"]?.ToString() == "project" && op["action"]?.ToString() != "keep")) effects.Add("Project changes may trigger imports and compilation. Finish other operations on this project first.");
        if (operations.Any(op => op!["installPipeline"]?.GetValue<bool>() == true)) effects.Add("Pipeline changes the package manifest and may update its lockfile. Unity CLI may update the unity-pipeline skill in agent clients if it lacks the option to skip that step.");
        if (effects.Count > 0) effects.Add("External dependency changes are not automatically undone.");
        var blockedFile = operations.SelectMany(op => op!["files"]!.AsArray()).FirstOrDefault(file => file!["state"]?.ToString() == "blocked");
        if (blockedFile is not null) effects.Insert(0, $"A folder occupies an installer file destination: {blockedFile["path"]}. Move the folder if safe, or choose another destination, then refresh the plan.");
        else if (applyBlocked) effects.Insert(0, "Go Back to correct the setup issues shown above.");
        ReviewWarning.Text = string.Join("\n", effects);
        ReviewWarning.Visibility = ReviewWarning.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        var text = new StringBuilder();
        foreach (var warning in plan["warnings"]!.AsArray()) text.AppendLine("NOTICE: " + warning!.GetValue<string>()).AppendLine();
        foreach (var op in plan["operations"]!.AsArray())
        {
            text.AppendLine($"{op!["kind"]}: {op["name"]}").AppendLine($"  Destination: {op["destination"]}");
            if (op["version"] is not null) text.AppendLine($"  Version: {op["installedVersion"]?.ToString() ?? "not recorded"} → {op["version"]}");
            if (op["excludePath"] is not null) text.AppendLine($"  Local Git exclude entries: {op["excludePath"]}");
            if (op["collision"]?.GetValue<bool>() == true) text.AppendLine($"  MARKETPLACE REPLACEMENT: {op["previousRoot"]} → {op["destination"]}");
            if (op["kind"]?.GetValue<string>() == "project") text.AppendLine($"  Writes exporter code and local Git excludes. Pipeline requested: {op["installPipeline"]}; replacement: {op["replacePipeline"]}; target: {op["pipelineVersion"]}");
            foreach (var file in op["files"]!.AsArray().Where(f => f!["state"]!.GetValue<string>() != "same")) text.AppendLine($"  {file!["state"]}: {file["path"]}");
            text.AppendLine();
        }
        text.AppendLine("Existing files that change will be backed up under the installer's user data folder. Unknown files are preserved. No AI client or Unity Editor is installed by this operation.");
        ReviewText.Text = text.ToString(); GoTo(1);
        Status.Text = "Review the destinations and planned actions.";
    }

    private async Task Apply()
    {
        if (plan is null || reviewedRequest != Request().ToJsonString()) { await CreatePlan(); Status.Text = "Selections changed. Review this fresh plan before installing."; return; }
        if (applyBlocked) throw new InvalidOperationException("Resolve the setup issues shown in Review before installing.");
        var request = Request(); request["planId"] = plan["planId"]!.DeepClone();
        if (ApproveDependencies.Visibility == Visibility.Visible && ApproveDependencies.IsChecked != true) throw new InvalidOperationException("Select Approve the dependency replacements listed above to continue with the versions shown in Review.");
        request["approveDependencies"] = new JsonArray((ApproveDependencies.IsChecked == true ? plan["operations"]!.AsArray().Where(op => op!["requiresApproval"]?.GetValue<bool>() == true).Select(op => JsonValue.Create(op!["kind"]!.ToString())) : []).ToArray());
        var conflicts = plan["operations"]!.AsArray().SelectMany(op => op!["files"]!.AsArray()).Where(f => f!["state"]!.GetValue<string>() == "conflict").Select(f => f!["path"]!.GetValue<string>()).ToArray();
        if (conflicts.Length > 0 && ApproveConflicts.IsChecked != true) throw new InvalidOperationException($"An existing file differs from the installer copy: {conflicts[0]}. No changes were made. In Review, select Back up and replace existing files to approve replacement, or choose another destination.");
        request["replaceFiles"] = new JsonArray((ApproveConflicts.IsChecked == true ? conflicts : []).Select(s => JsonValue.Create(s)).ToArray());
        request["replaceMarketplace"] = ApproveMarketplace.IsChecked == true;
        cancelPath = Path.Combine(InstallerPaths.DirectoryFor("requests"), Guid.NewGuid().ToString("N") + ".cancel");
        request["cancelPath"] = cancelPath;
        bool verificationOnly = IsVerificationOnly;
        GoTo(2); ResultText.Clear(); OutcomeSummary.Text = verificationOnly ? "Verifying setup…" : "Installing…"; CancelButton.IsEnabled = true; CancelButton.Visibility = Visibility.Visible;
        Status.Text = verificationOnly ? "Checking the existing setup." : "Installing. Stop requests take effect after the current operation settles.";
        try
        {
            var result = await Backend().InvokeAsync("apply", request, record => Dispatcher.Invoke(() =>
            {
                var data = record["data"]!;
                if (record["type"]?.ToString() == "progress") Announce($"{ComponentName(data["kind"]?.ToString())}: {data["verification"]?["message"]?.ToString() ?? data["status"]?.ToString()}");
                ResultText.AppendText(record["type"]?.GetValue<string>() == "log" ? data["message"]?.ToString() + Environment.NewLine : $"{data["name"]} · {data["kind"]}: {data["verification"]?["message"]?.ToString() ?? data["status"]?.ToString()}\n");
                ResultText.ScrollToEnd();
            }));
            logPath = result["logPath"]?.GetValue<string>();
            ResultText.AppendText($"\nResult: {result["status"]}\n{result["message"]}\nBackups and recovery plan: {result["backupRoot"]}\nDiagnostic log: {logPath}\n");
            var outcome = result["status"]?.GetValue<string>() switch
            {
                "failed" => $"Installation needs attention: {result["message"]}",
                "cancelled" => "Installation stopped between operations. Completed steps remain installed; retry begins with a fresh review.",
                "partial" => "Partially complete. Review the component results and correct or retry remaining setup.",
                "activationPending" => "Activation pending. Open and focus Unity, then verify setup.",
                "completed" when verificationOnly => "Verification finished. Review the component results.",
                _ => "Installation finished. Review individual results; restart your AI client or start a new session to load skills."
            };
            OutcomeSummary.Text = string.Join("\n", result["completed"]?.AsArray().Select(op => $"{ComponentName(op!["kind"]?.ToString())}: {op["verification"]?["message"]}") ?? []);
            Announce(outcome);
            TrackLocations(); SaveSettings(); plan = null;
        }
        finally { if (File.Exists(cancelPath)) File.Delete(cancelPath); cancelPath = null; }
    }

    private static void CheckResult(JsonObject result)
    {
        if (result["status"]?.GetValue<string>() == "failed") throw new IOException(result["message"]?.GetValue<string>() ?? "Installer failed.");
    }

    private void TrackLocations()
    {
        if (Directory.Exists(WorkspacePath.Text) && !knownWorkspaces.Contains(WorkspacePath.Text)) knownWorkspaces.Add(WorkspacePath.Text);
        if (Directory.Exists(ProjectPath.Text) && !knownProjects.Contains(ProjectPath.Text)) knownProjects.Add(ProjectPath.Text);
    }

    private void LoadSettings()
    {
        if (!File.Exists(statePath)) return;
        try
        {
            var settings = JsonNode.Parse(File.ReadAllText(statePath))!;
            SourcePath.Text = settings["sourceRoot"]?.GetValue<string>() ?? "";
            sourceMode = settings["sourceMode"]?.GetValue<string>() ?? "local";
            WorkspacePath.Text = settings["workspace"]?.GetValue<string>() ?? "";
            ProjectPath.Text = settings["project"]?.GetValue<string>() ?? "";
            foreach (var item in settings["workspaces"]?.AsArray() ?? []) knownWorkspaces.Add(item!.GetValue<string>());
            foreach (var item in settings["projects"]?.AsArray() ?? []) knownProjects.Add(item!.GetValue<string>());
            HistoryStatus.Text = $"Remembered locations: {knownWorkspaces.Count} workspaces, {knownProjects.Count} Unity projects.";
        }
        catch (JsonException) { Status.Text = "Saved settings could not be read. Select your source again."; }
    }

    private void SaveSettings()
    {
        Directory.CreateDirectory(InstallerPaths.Root);
        var settings = new { sourceRoot = SourcePath.Text, sourceMode, workspace = WorkspacePath.Text, project = ProjectPath.Text, workspaces = knownWorkspaces, projects = knownProjects };
        var temp = statePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(settings)); File.Move(temp, statePath, overwrite: true);
    }

    private static string? Folder(string title, string initial = "")
    {
        var dialog = new OpenFolderDialog { Title = title, Multiselect = false };
        if (Directory.Exists(initial)) dialog.InitialDirectory = initial;
        return dialog.ShowDialog() == true ? dialog.FolderName : null;
    }
    private static void Open(string path) => Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
    private async void SelectSource(object sender, RoutedEventArgs e) { if (busy) return; var folder = Folder("Select the skills repository root", SourcePath.Text); if (folder is null) return; await Work(async () => { SourcePath.Text = folder; sourceMode = "local"; plan = null; await LoadCatalog(); }); }
    private async void ReloadSource(object sender, RoutedEventArgs e) => await Work(LoadCatalog);
    private async void DownloadRelease(object sender, RoutedEventArgs e) => await Work(async () => { Status.Text = "Downloading and verifying the latest stable GitHub release…"; SourcePath.Text = await releases.DownloadAsync(await releases.LatestAsync()); sourceMode = "release"; plan = null; SaveSettings(); if (powerShell is not null) await LoadCatalog(); else Status.Text = "Release downloaded. Install PowerShell and recheck to load the catalog."; });
    private async void Recheck(object sender, RoutedEventArgs e) => await Work(async () => { await CheckPowerShell(); if (powerShell is not null && Directory.Exists(SourcePath.Text)) await LoadCatalog(); });
    private async void InstallPowerShell(object sender, RoutedEventArgs e)
    {
        if (busy) return;
        if (MessageBox.Show($"Download and install official PowerShell {Prerequisites.PinnedPowerShell} in your user data folder and add it to your user PATH? Existing agent applications must be restarted.", "Install PowerShell", MessageBoxButton.OKCancel, MessageBoxImage.Information) != MessageBoxResult.OK) return;
        await Work(async () => { powerShell = await Prerequisites.InstallPowerShellAsync(); await CheckPowerShell(); if (Directory.Exists(SourcePath.Text)) await LoadCatalog(); });
    }
    private void SelectWorkspace(object sender, RoutedEventArgs e) { if (busy) return; WorkspacePath.Text = Folder("Select your project repository root", WorkspacePath.Text) ?? WorkspacePath.Text; }
    private void SelectProject(object sender, RoutedEventArgs e)
    {
        if (busy) return;
        if (!Directory.Exists(WorkspacePath.Text)) { DiscoveryStatus.Text = "Select a repository folder first."; return; }
        var folder = Folder("Choose a Unity project inside the selected repository", WorkspacePath.Text);
        if (folder is null) return;
        var root = Path.GetFullPath(WorkspacePath.Text).TrimEnd(Path.DirectorySeparatorChar);
        var path = Path.GetFullPath(folder).TrimEnd(Path.DirectorySeparatorChar);
        if (!path.Equals(root, StringComparison.OrdinalIgnoreCase) && !path.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) { DiscoveryStatus.Text = "Choose a project inside the selected repository."; return; }
        discoveryTimer.Stop(); lastDiscovery = WorkspacePath.Text.Trim();
        ProjectPath.Text = path; plan = null;
        DiscoveryStatus.Text = "Explicit project selected. Unity markers and package manifest will be checked before review.";
    }
    private void SelectCli(object sender, RoutedEventArgs e) { if (busy) return; var dialog = new OpenFileDialog { Title = "Select Unity CLI executable", Filter = "Executable|*.exe" }; if (dialog.ShowDialog() == true) CliPath.Text = dialog.FileName; }
    private async void Review(object sender, RoutedEventArgs e) => await Work(CreatePlan);
    private async void Next(object sender, RoutedEventArgs e)
    {
        if (Steps.SelectedIndex == 2) { Close(); return; }
        await Work(async () => { if (Steps.SelectedIndex == 0) await CreatePlan(); else await Apply(); });
    }
    private void Back(object sender, RoutedEventArgs e) { if (!busy && Steps.SelectedIndex > 0) { plan = null; GoTo(0); } }
    private async void Retry(object sender, RoutedEventArgs e) => await Work(CreatePlan);
    private void Cancel(object sender, RoutedEventArgs e) { if (cancelPath is not null) { File.WriteAllText(cancelPath, "cancel"); CancelButton.IsEnabled = false; Status.Text = "Stop requested. Waiting for the current operation to settle."; } }
    private async void Verify(object sender, RoutedEventArgs e) => await Work(async () => { var result = await Backend().InvokeAsync("verify", Request()); logPath = result["logPath"]?.GetValue<string>(); ResultText.Text = result.ToJsonString(new JsonSerializerOptions { WriteIndented = true }); GoTo(2); OutcomeSummary.Text = string.Join("\n", result["operations"]?.AsArray().Select(op => $"{op!["destination"]}: {op["verification"]?["status"]} — {op["verification"]?["message"]}") ?? []); Announce("Verification finished. Review the per-component status."); });
    private void OpenData(object sender, RoutedEventArgs e) => Open(InstallerPaths.DirectoryFor("."));
    private void OpenSource(object sender, RoutedEventArgs e) { if (Directory.Exists(SourcePath.Text)) Open(SourcePath.Text); }
    private void OpenLog(object sender, RoutedEventArgs e) { if (logPath is not null && File.Exists(logPath)) Open(logPath); else Status.Text = "No diagnostic log is available yet."; }
    private async void AppUpdates(object sender, RoutedEventArgs e) => await Work(async () => { var release = await releases.LatestAsync(); Status.Text = $"Latest stable installer: {release.Tag}. Download the EXE to update the app; installed skills are updated separately."; Open(release.Page); });
    private void SetupLinks(object sender, RoutedEventArgs e) => Open("https://github.com/AaronDimac/codex-skills/blob/main/tools/installer/README.md#client-prerequisites");
    private void ScopeChanged(object sender, SelectionChangedEventArgs e)
    {
        if (CodexRoute is null) return;
        bool workspace = Scope.SelectedIndex == 1;
        if (workspace) CodexRoute.SelectedIndex = 1;
        CodexRoute.IsEnabled = !workspace;
    }
    private void StepChanged(object sender, SelectionChangedEventArgs e) { if (ReferenceEquals(e.Source, Steps)) UpdateButtons(); }
    private bool IsVerificationOnly => plan?["operations"]?.AsArray().All(op => op!["action"]?.ToString() == "keep") == true;

    private void GoTo(int step) { ((TabItem)Steps.Items[step]).IsEnabled = true; Steps.SelectedIndex = step; if (busy) foreach (TabItem tab in Steps.Items) tab.IsEnabled = Steps.SelectedItem == tab; }
    private void UpdateButtons()
    {
        if (NextButton is null) return;
        NextButton.IsEnabled = !busy && !(Steps.SelectedIndex == 1 && applyBlocked);
        BackButton.IsEnabled = !busy && Steps.SelectedIndex > 0;
        NextButton.Content = Steps.SelectedIndex switch { 0 => "Review changes", 1 => IsVerificationOnly ? "Finish" : "Install / update", _ => "Close" };
    }
    private static string ComponentName(string? kind) => kind switch { "project" => "Live inspection", "unityCli" => "Unity CLI", "portable" => "Skill", "marketplace" => "Codex plugin", _ => kind ?? "Setup" };
    private void Announce(string message)
    {
        SetLiveText(Status, message);
    }

    private static void SetLiveText(TextBlock label, string message)
    {
        if (label.Text == message) return;
        label.Text = message;
        var peer = UIElementAutomationPeer.FromElement(label) ?? UIElementAutomationPeer.CreatePeerForElement(label);
        peer?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }
    private void SkillSearchChanged(object sender, RoutedEventArgs e) => RefreshSkillResults();

    private void RefreshSkillResults()
    {
        if (Skills?.ItemsSource is null) return;
        CollectionViewSource.GetDefaultView(choices).Refresh();
        UpdateSkillResults();
    }

    private void ClearSkillSearch(object sender, RoutedEventArgs e)
    {
        SkillSearch.Clear();
        SkillSearch.Focus();
    }

    private void UpdateSkillResults()
    {
        var visible = Skills.Items.Count;
        var selected = choices.Count(c => c.Selected);
        var hidden = selected - Skills.Items.Cast<SkillChoice>().Count(skill => skill.Selected);
        if (choices.Count == 0 || (SelectedOnly.IsChecked == true && selected == 0))
        {
            SetLiveText(SkillResults, choices.Count == 0 ? "No skills loaded" : "No skills selected");
            return;
        }
        var matches = visible == 0 ? "No matching skills" : $"{visible} shown";
        var selection = hidden == 0 ? $"{selected} selected" : $"{selected} selected ({hidden} hidden by search)";
        SetLiveText(SkillResults, $"{matches} · {selection}");
    }

    private void SkillSelectionChanged(object sender, DataTransferEventArgs e)
    {
        UpdateSetupControls();
        if (SelectedOnly.IsChecked != true)
        {
            UpdateSkillResults();
            return;
        }

        var row = (CheckBox)sender;
        // Refresh after binding finishes because it can remove the checkbox being updated.
        Dispatcher.BeginInvoke(() =>
        {
            if (SelectedOnly.IsChecked == true && row.IsChecked == false && row.IsKeyboardFocusWithin)
                SelectedOnly.Focus();
            RefreshSkillResults();
        });
    }
    private void SetupChanged(object sender, RoutedEventArgs e) => UpdateSetupControls();
    private void UpdateSetupControls()
    {
        if (AdvancedSettings is null || InstallCli is null || InstallPipeline is null) return;
        UnitySettings.Visibility = choices.Any(c => c.Selected && c.Name == "unity-scene-context") ? Visibility.Visible : Visibility.Collapsed;
        AdvancedSettings.Visibility = SetupMode.SelectedIndex == 1 ? Visibility.Visible : Visibility.Collapsed;
        InstallCli.IsEnabled = LiveInspection.IsChecked == true;
        if (LiveInspection.IsChecked != true && InstallCli.IsChecked == true) InstallCli.IsChecked = false;
        if (InstallCli.IsChecked != true && InstallPipeline.IsChecked == true) InstallPipeline.IsChecked = false;
        InstallPipeline.IsEnabled = LiveInspection.IsChecked == true && InstallCli.IsChecked == true;
        plan = null;
    }
    private void UseCoreSetup(object sender, RoutedEventArgs e) { SetupMode.SelectedIndex = 1; LiveInspection.IsChecked = true; InstallPipeline.IsChecked = false; UpdateSetupControls(); }
    private void RepositoryChanged(object sender, TextChangedEventArgs e)
    {
        if (!IsLoaded || loadingSettings) return;
        CoreSetupButton.Visibility = Visibility.Collapsed;
        ProjectPath.Clear(); ProjectCandidates.ItemsSource = null; ProjectCandidates.Visibility = Visibility.Collapsed;
        DiscoveryDetails.Visibility = Visibility.Collapsed;
        RepairCli.IsChecked = false; RepairCli.Visibility = Visibility.Collapsed;
        plan = null; DiscoveryStatus.Text = "Repository changed. Checking for Unity projects…";
        discoveryTimer.Stop(); discoveryTimer.Start();
    }
    private async void ScanRepository(object sender, RoutedEventArgs e) => await Work(DiscoverProjects);
    private async Task DiscoverProjects()
    {
        discoveryTimer.Stop();
        var repository = WorkspacePath.Text.Trim(); lastDiscovery = repository;
        CoreSetupButton.Visibility = Visibility.Collapsed;
        ProjectPath.Clear(); ProjectCandidates.ItemsSource = null; ProjectCandidates.Visibility = Visibility.Collapsed;
        DiscoveryDetails.Visibility = Visibility.Collapsed;
        DiscoveryDetails.IsExpanded = false;
        cancelPath = Path.Combine(InstallerPaths.DirectoryFor("requests"), Guid.NewGuid().ToString("N") + ".cancel");
        CancelButton.Visibility = Visibility.Visible; CancelButton.IsEnabled = true;
        Announce("Looking for Unity projects inside the repository…");
        try
        {
            var result = await Backend().InvokeAsync("discover", new JsonObject { ["schemaVersion"] = 2, ["repoRoot"] = repository, ["cancelPath"] = cancelPath });
            CheckResult(result);
            if (repository != WorkspacePath.Text.Trim()) return;
            var candidates = result["candidates"]!.AsArray().Select(c => new ProjectCandidate(c!["path"]!.ToString(), $"{Path.GetRelativePath(repository, c["path"]!.ToString())} · Unity {c["editorVersion"]}", c["editorVersion"]!.ToString())).ToArray();
            bool complete = result["complete"]!.GetValue<bool>();
            ProjectRecovery.IsExpanded = !(complete && candidates.Length == 1);
            if (complete && candidates.Length == 1) { ProjectPath.Text = candidates[0].Path; ShowCoreSetup(candidates[0].EditorVersion); }
            else if (candidates.Length > 0) { ProjectCandidates.ItemsSource = candidates; ProjectCandidates.Visibility = Visibility.Visible; }
            DiscoveryStatus.Text = complete && candidates.Length == 1 ? "Unity project found."
                : candidates.Length > 0 ? "Choose a Unity project from the list."
                : complete ? "No Unity project found. Choose a project folder inside the repository."
                : "The scan could not finish. Choose a project folder inside the repository.";
            DiscoveryIssues.Text = string.Join("\n", result["issues"]!.AsArray().Take(5).Select(i => i!.ToString()));
            DiscoveryDetails.Visibility = DiscoveryIssues.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            Announce(DiscoveryStatus.Text);
        }
        catch { ProjectRecovery.IsExpanded = true; DiscoveryStatus.Text = "Discovery failed. Check the repository path and access permissions, then scan again."; throw; }
        finally { if (File.Exists(cancelPath)) File.Delete(cancelPath); cancelPath = null; CancelButton.Visibility = Visibility.Collapsed; }
    }
    private void ProjectSelected(object sender, SelectionChangedEventArgs e) { if (ProjectCandidates.SelectedItem is ProjectCandidate candidate) { ProjectPath.Text = candidate.Path; ShowCoreSetup(candidate.EditorVersion); plan = null; } }
    private void ShowCoreSetup(string version) => CoreSetupButton.Visibility = int.TryParse(version.Split('.')[0], out int major) && major < 6000 ? Visibility.Visible : Visibility.Collapsed;
    private void WindowKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Escape) return;
        e.Handled = true;
        if (busy) Cancel(sender, new RoutedEventArgs()); else Close();
    }
    private void SelectHistory(object sender, RoutedEventArgs e)
    {
        if (busy) return;
        var dialog = new Window { Title = "Remembered locations", Width = 660, Height = 400, Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var panel = new DockPanel { Margin = new Thickness(16) }; var list = new ListBox();
        foreach (var path in knownWorkspaces) list.Items.Add("Workspace: " + path);

        var use = new Button { Content = "Use selected location" }; DockPanel.SetDock(use, Dock.Bottom); panel.Children.Add(use); panel.Children.Add(list); dialog.Content = panel;
        use.Click += (_, _) => { if (list.SelectedItem is not string selected) return; WorkspacePath.Text = selected[11..]; dialog.Close(); };
        dialog.ShowDialog();
    }
    private void WindowClosing(object? sender, CancelEventArgs e) { if (busy) { e.Cancel = true; Cancel(this, new RoutedEventArgs()); Status.Text = "Waiting for the current operation to settle. Completed steps remain installed; close again when it finishes."; } else { discoveryTimer.Stop(); SaveSettings(); releases.Dispose(); } }

    public async Task RenderSmokeTestAsync(string output)
    {
        await initialized.Task.WaitAsync(TimeSpan.FromMinutes(2));
        if (powerShell is null || choices.Count == 0) throw new InvalidOperationException("Packaged startup did not load the embedded catalog: " + Status.Text);
        if (Steps.SelectedIndex != 0) throw new InvalidOperationException("The setup page must be selected at startup.");
        var defaultWidth = Width;
        var defaultHeight = Height;
        var fixture = Path.Combine(Path.GetTempPath(), "agent-skills-ui-" + Guid.NewGuid().ToString("N"));
        var workspace = Path.Combine(fixture, "disposable workspace café"); Directory.CreateDirectory(workspace);
        WorkspacePath.Text = workspace; Scope.SelectedIndex = 1; CodexRoute.SelectedIndex = 1;
        SetupMode.SelectedIndex = 1; LiveInspection.IsChecked = false;
        ClientChoices.Children.OfType<CheckBox>().Single(c => (string)c.Tag == "Agents").IsChecked = true;
        async Task Capture(string name)
        {
            InvalidateVisual(); UpdateLayout();
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            UpdateLayout();
            var bitmap = new RenderTargetBitmap((int)ActualWidth, (int)ActualHeight, 96, 96, PixelFormats.Pbgra32);
            bitmap.Render(this);
            var encoder = new PngBitmapEncoder(); encoder.Frames.Add(BitmapFrame.Create(bitmap));
            using var file = File.Create(Path.Combine(output, name + ".png")); encoder.Save(file);
        }
        CheckBox CatalogCheckBox(SkillChoice skill)
        {
            UpdateLayout();
            var container = Skills.ItemContainerGenerator.ContainerFromItem(skill);
            return container is not null && VisualTreeHelper.GetChildrenCount(container) > 0 &&
                VisualTreeHelper.GetChild(container, 0) is Border { Child: CheckBox checkBox }
                ? checkBox
                : throw new InvalidOperationException("Catalog checkbox was not rendered.");
        }
        try
        {
            var project = Path.Combine(workspace, "game");
            foreach (var folder in new[] { "Assets", "Packages", "ProjectSettings" }) Directory.CreateDirectory(Path.Combine(project, folder));
            File.WriteAllText(Path.Combine(project, "Packages", "manifest.json"), "{\"dependencies\":{}}");
            File.WriteAllText(Path.Combine(project, "ProjectSettings", "ProjectVersion.txt"), "m_EditorVersion: 6000.0.67f1");
            await Work(DiscoverProjects);
            if (ProjectPath.Text != project) throw new InvalidOperationException("Nested project discovery failed.");
            var selectedSkill = choices.Single(c => c.Selected);
            var instructionSkill = choices.Single(c => c.Name == "documentation");
            SkillSearch.Text = "zz-no-matching-skill";
            if (Skills.Items.Count != 0 || !SkillResults.Text.Contains("1 hidden by search", StringComparison.Ordinal) ||
                Request()["skills"]!.AsArray().Single()!.GetValue<string>() != selectedSkill.Name)
                throw new InvalidOperationException("Filtering out the selected skill changed the installation request.");
            foreach (var query in new[] { instructionSkill.Name.ToUpperInvariant(), instructionSkill.Title, instructionSkill.Description })
            {
                SkillSearch.Text = query;
                if (!Skills.Items.Contains(instructionSkill)) throw new InvalidOperationException("Skill search missed an instruction-only skill.");
            }
            CatalogCheckBox(instructionSkill).SetCurrentValue(CheckBox.IsCheckedProperty, true);
            if (!instructionSkill.Selected || !SkillResults.Text.Contains("2 selected (1 hidden by search)", StringComparison.Ordinal))
                throw new InvalidOperationException("Checking a skill did not update the selection count.");
            SelectedOnly.IsChecked = true;
            CatalogCheckBox(instructionSkill).SetCurrentValue(CheckBox.IsCheckedProperty, false);
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            if (instructionSkill.Selected || Skills.Items.Count != 0 || !SkillResults.Text.Contains("1 hidden by search", StringComparison.Ordinal))
                throw new InvalidOperationException("Unchecking a skill did not remove it from the selected-only results.");
            ClearSkillSearch(this, new RoutedEventArgs());
            if (Skills.Items.Count != 1 || !Skills.Items.Contains(selectedSkill))
                throw new InvalidOperationException("Clearing search in selected-only mode did not reveal the selected skill.");
            SelectedOnly.IsChecked = false;
            if (Skills.Items.Count != choices.Count) throw new InvalidOperationException("Clearing search did not restore the catalog.");
            SetupMode.SelectedIndex = 0;
            await Capture("setup-recommended");
            SetupMode.SelectedIndex = 1; LiveInspection.IsChecked = false;
            await Capture("step-1");
            SkillSearch.Text = instructionSkill.Name;
            await Work(CreatePlan);
            if (Steps.SelectedIndex != 1 || plan is null || !ReviewSkills.Text.Contains(selectedSkill.Name, StringComparison.Ordinal))
                throw new InvalidOperationException("Review did not include the hidden selection: " + Status.Text);
            await Capture("step-2");
            Width = MinWidth; Height = MinHeight;
            await Capture("review-small");
            await Work(Apply);
            if (!File.Exists(Path.Combine(workspace, ".agents", "skills", selectedSkill.Name, "SKILL.md"))) throw new InvalidOperationException("Desktop installation did not create the selected portable skill.");
            Width = defaultWidth; Height = defaultHeight;
            await Capture("step-3");
            GoTo(0);
            await Work(CreatePlan);
            if (!Equals(NextButton.Content, "Finish"))
                throw new InvalidOperationException("A current installation did not offer verification.");
            await Work(Apply);
            if (Status.Text != "Verification finished. Review the component results.")
                throw new InvalidOperationException("Verification did not report completion: " + Status.Text);
            GoTo(0); Width = MinWidth; Height = MinHeight;
            SkillSearch.Clear();
            await Capture("setup-small");
            SkillSearch.Text = instructionSkill.Name;
            await Capture("setup-filtered-small");
        }
        finally { if (Path.GetFullPath(fixture).StartsWith(Path.GetFullPath(Path.GetTempPath()), StringComparison.OrdinalIgnoreCase)) Directory.Delete(fixture, true); }
        GoTo(0);
    }
}
