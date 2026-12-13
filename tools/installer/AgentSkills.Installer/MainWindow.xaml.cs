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
    public string Identity => $" · v{Version}";
    public string AccessibleDetails => $"{Name}, version {Version}. {Description} {Installed}".TrimEnd();
}

public sealed record ProjectCandidate(string Path, string Label, string EditorVersion);

public sealed record ReviewComponent
{
    public required string Name { get; init; }
    public string? Destination { get; init; }
    // A planned destination can be a label when CLI discovery has no path yet.
    public bool HasDestinationPath => Destination is not null && Path.IsPathFullyQualified(Destination);
    public required string Action { get; init; }
    public required string Details { get; init; }
}

public sealed record ReviewDependencyApproval(string Kind, string Label, string Details)
{
    public bool Approved { get; set; }
}

public partial class MainWindow : Window
{
    private enum ResultsAction { Close, Verify, Retry }

    private readonly ObservableCollection<SkillChoice> choices = [];
    private readonly ReleaseService releases = new();
    private readonly string statePath = Path.Combine(InstallerPaths.Root, "settings.json");
    private string? powerShell;
    private bool catalogReady;
    private TextBlock? setupError;
    private FrameworkElement? setupErrorFocus;
    private string sourceMode = "release";
    private JsonObject? plan;
    private string? reviewedRequest;
    private string? logPath;
    private string? cancelPath;
    private bool busy;
    private bool loadingSettings;
    private bool applyBlocked;
    private ResultsAction resultsAction;
    private ReviewDependencyApproval[] dependencyApprovals = [];
    private string lastDiscovery = "";
    private readonly DispatcherTimer discoveryTimer = new() { Interval = TimeSpan.FromMilliseconds(600) };
    private readonly List<string> knownWorkspaces = [];
    private readonly List<string> knownProjects = [];
    private readonly TaskCompletionSource initialized = new();
    private static readonly string[] Providers = ["Codex", "Claude", "Gemini", "Copilot", "Cursor", "OpenCode", "Agents"];

    public MainWindow()
    {
        InitializeComponent();
        if (DesignerProperties.GetIsInDesignMode(this)) return;

        var area = SystemParameters.WorkArea;
        MinWidth = Math.Min(MinWidth, area.Width);
        MinHeight = Math.Min(MinHeight, area.Height);
        Width = Math.Min(Width, area.Width);
        Height = Math.Min(Height, area.Height);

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
            if (NeedsUnityProject && powerShell is not null && WorkspacePath.Text.Trim() != lastDiscovery)
                await Work(DiscoverProjects);
        };
        foreach (var name in Providers)
        {
            var client = new CheckBox { Content = name, Tag = name, MinWidth = 0, Margin = new Thickness(0, 4, 12, 4) };
            client.Checked += (_, _) => ClearSetupError(ClientError);
            if (name == "Codex")
            {
                client.Checked += (_, _) => UpdateCodexRoute();
                client.Unchecked += (_, _) => UpdateCodexRoute();
            }
            ClientChoices.Children.Add(client);
        }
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
                    else
                    {
                        SetupSupport.IsExpanded = true;
                        Status.Text = powerShell is null ? "Set up PowerShell to continue." : "Choose a skill source to continue.";
                    }
                    UpdateButtons();
                    UpdateSetupControls();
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
        try { await action(); }
        catch (Exception ex) { Announce(ex.Message); ResultText.AppendText(ex.Message + Environment.NewLine); }
        finally
        {
            busy = false; Progress.Visibility = Visibility.Collapsed; CancelButton.IsEnabled = false; CancelButton.Visibility = Visibility.Collapsed;
            foreach (TabItem tab in Steps.Items) tab.IsEnabled = true;
            foreach (TabItem tab in Steps.Items) if (tab.Content is UIElement content) content.IsEnabled = true;
            UpdateButtons();
            if (setupErrorFocus is FrameworkElement target)
            {
                setupErrorFocus = null;
                var error = setupError;
                await Dispatcher.InvokeAsync(() =>
                {
                    target.BringIntoView();
                    error?.BringIntoView();
                    Keyboard.Focus(target);
                }, DispatcherPriority.Background);
                // Announce after the enabled control and visible error have re-entered the automation tree.
                if (error is not null)
                    await Dispatcher.InvokeAsync(() => RaiseLiveRegionChanged(error), DispatcherPriority.ContextIdle);
            }
        }
    }

    private async Task CheckPowerShell()
    {
        powerShell = await Prerequisites.FindPowerShellAsync();
        PowerShellButton.Visibility = powerShell is null ? Visibility.Visible : Visibility.Collapsed;
        if (powerShell is null) SetupSupport.IsExpanded = true;
        else ClearSetupError(PrerequisiteError);
        PrerequisiteStatus.Text = powerShell is null ? "PowerShell 7.6+ is missing or an older version takes precedence on PATH." : $"PowerShell ready: {powerShell}";
    }

    private async Task LoadCatalog()
    {
        catalogReady = false;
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
        catalogReady = true;
        ClearSetupError(SourceError);
        plan = null; SaveSettings(); Status.Text = "Choose which skills to install or update.";
    }

    private bool ShowSetupError(TextBlock label, FrameworkElement target, string message)
    {
        if (Steps.SelectedIndex != 0) GoTo(0);
        setupError = label;
        setupErrorFocus = target;
        label.Text = message;
        return false;
    }

    private void ClearSetupError(TextBlock? label = null)
    {
        if (setupError is null || (label is not null && setupError != label)) return;
        setupError.Text = "";
        setupError = null;
    }

    private bool ValidateSetup()
    {
        ClearSetupError();
        if (powerShell is null)
        {
            SetupSupport.IsExpanded = true;
            return ShowSetupError(PrerequisiteError, PowerShellButton, "Install PowerShell 7.6 or later to continue.");
        }
        if (!Directory.Exists(SourcePath.Text) || !catalogReady)
        {
            SetupSupport.IsExpanded = true;
            return Directory.Exists(SourcePath.Text)
                ? ShowSetupError(SourceError, ReloadSourceButton, "Reload this source or choose a compatible checkout.")
                : ShowSetupError(SourceError, SelectSourceButton, "Select a trusted checkout or download the latest release.");
        }
        if (!choices.Any(c => c.Selected))
            return ShowSetupError(SkillError, SkillSearch, "Choose at least one skill.");
        var clients = ClientChoices.Children.OfType<CheckBox>().ToArray();
        if (!clients.Any(c => c.IsChecked == true))
            return ShowSetupError(ClientError, clients[0], "Choose at least one client application.");
        if (NeedsRepository && !Directory.Exists(WorkspacePath.Text.Trim()))
            return ShowSetupError(RepositoryError, WorkspacePath, "Choose an existing repository folder.");
        return true;
    }

    private bool ValidateProject(JsonObject request)
    {
        if (!NeedsUnityProject) return true;
        var project = ProjectPath.Text.Trim();
        if (project.Length == 0)
        {
            FrameworkElement target = ProjectCandidates.Visibility == Visibility.Visible ? ProjectCandidates : ChooseProjectButton;
            return ShowSetupError(ProjectError, target, "Choose a Unity project to use live inspection.");
        }
        if (!Directory.Exists(project) || !Directory.Exists(Path.Combine(project, "Assets")) ||
            !File.Exists(Path.Combine(project, "ProjectSettings", "ProjectVersion.txt")) ||
            !File.Exists(Path.Combine(project, "Packages", "manifest.json")))
            return ShowSetupError(ProjectError, ChooseProjectButton, "Choose the Unity project folder containing Assets, Packages, and ProjectSettings.");
        if (request["unityCliPath"]?.GetValue<string>() is string cliPath && !File.Exists(cliPath))
        {
            CliRecovery.IsExpanded = true;
            return ShowSetupError(CliError, CliPath, "Select an existing Unity CLI executable or clear the path to use automatic detection.");
        }
        return true;
    }

    private JsonObject Request()
    {
        var skills = choices.Where(c => c.Selected).Select(c => c.Name).ToArray();
        var clients = ClientChoices.Children.OfType<CheckBox>().Where(c => c.IsChecked == true).Select(c => (string)c.Tag).ToArray();
        var repository = NeedsRepository ? WorkspacePath.Text.Trim() : "";
        bool recommended = SetupMode.SelectedIndex == 0;
        bool setupProject = NeedsUnityProject;
        bool manageUnityCli = setupProject && (recommended || InstallCli.IsChecked == true);
        var request = new JsonObject
        {
            ["schemaVersion"] = 2,
            ["skills"] = new JsonArray(skills.Select(s => JsonValue.Create(s)).ToArray()),
            ["providers"] = new JsonArray(clients.Select(s => JsonValue.Create(s)).ToArray()),
            ["scope"] = Scope.SelectedIndex == 0 ? "User" : "Workspace", ["repoRoot"] = repository,
            ["codexRoute"] = clients.Contains("Codex") && Scope.SelectedIndex == 0 && CodexRoute.SelectedIndex == 0 ? "marketplace" : "portable",
            ["setupMode"] = recommended ? "recommended" : "advanced",
            ["setupProject"] = setupProject, ["unityProjectRoot"] = setupProject ? ProjectPath.Text.Trim() : "",
            ["manageUnityCli"] = manageUnityCli,
            ["manageUnityPipeline"] = manageUnityCli && (recommended || InstallPipeline.IsChecked == true)
        };
        if (manageUnityCli && !recommended)
        {
            if (!string.IsNullOrWhiteSpace(CliPath.Text)) request["unityCliPath"] = CliPath.Text.Trim();
            // Review hides the Setup page, so use the repair option's availability rather than effective visibility.
            if (RepairCli.Visibility == Visibility.Visible && RepairCli.IsChecked == true) request["repairUnityCli"] = true;
        }
        return request;
    }

    private async Task CreatePlan()
    {
        if (!ValidateSetup()) return;
        if (NeedsUnityProject && powerShell is not null && WorkspacePath.Text.Trim() != lastDiscovery &&
            Directory.Exists(WorkspacePath.Text.Trim()))
            await DiscoverProjects();
        var request = Request();
        if (!ValidateProject(request)) return;
        var planned = await Backend().InvokeAsync("plan", request);
        CheckResult(planned);
        logPath = planned["logPath"]?.GetValue<string>();
        RenderReview(planned, request);
    }

    private void RenderReview(JsonObject planned, JsonObject request)
    {
        plan = planned;
        reviewedRequest = request.ToJsonString();
        ApproveConflicts.IsChecked = ApproveMarketplace.IsChecked = false;
        var operations = planned["operations"]!.AsArray();
        var cliOperation = operations.FirstOrDefault(op => op?["kind"]?.ToString() == "unityCli");
        bool repairAvailable = cliOperation?["repairAvailable"]?.GetValue<bool>() == true;
        bool cliNeedsResolution = cliOperation?["action"]?.ToString() == "resolve";
        RepairCli.Visibility = repairAvailable ? Visibility.Visible : Visibility.Collapsed;
        if (!repairAvailable) RepairCli.IsChecked = false;
        if (repairAvailable || cliNeedsResolution) CliRecovery.IsExpanded = true;
        var conflicts = ChangedPaths(operations, "conflict");
        ConflictNotice.Visibility = conflicts.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        ConflictSummary.Text = conflicts.Length == 1 ? "One existing file differs from the installer copy."
            : $"{conflicts.Length} existing files differ from the installer copy.";
        ConflictPaths.Text = string.Join("\n", conflicts);
        var marketplace = operations.FirstOrDefault(op => op?["collision"]?.GetValue<bool>() == true);
        MarketplaceNotice.Visibility = marketplace is null ? Visibility.Collapsed : Visibility.Visible;
        MarketplaceSummary.Text = $"Codex marketplace '{marketplace?["marketplace"]}' already points to a different source.";
        MarketplaceLocations.Text = $"Current source: {marketplace?["previousRoot"]}\nNew source: {marketplace?["destination"]}";
        var blockers = new List<string>();
        var approvals = new List<ReviewDependencyApproval>();
        ReviewSkills.Text = "Selected skills: " + string.Join(", ", choices.Where(skill => skill.Selected).Select(skill => skill.Name));
        ReviewLocations.Text = NeedsUnityProject ? $"Repository: {request["repoRoot"]}\nUnity project: {request["unityProjectRoot"]}"
            : NeedsRepository ? $"Repository: {request["repoRoot"]}" : "";
        ReviewLocations.Visibility = NeedsRepository ? Visibility.Visible : Visibility.Collapsed;
        var summary = new List<ReviewComponent>();
        foreach (var op in operations)
        {
            var details = new List<string>();
            if (op!["installedVersion"] is not null || op["version"] is not null) details.Add($"{op["installedVersion"]?.ToString() ?? "Missing"} → {op["version"]}");
            if (op["message"] is JsonNode message) details.Add(message.ToString());
            if (op["blocker"] is JsonNode blocker) details.Add(blocker.ToString());
            var kind = op["kind"]?.ToString();
            var componentName = ComponentName(kind);
            if (op["blocker"] is JsonNode reason)
                blockers.Add($"{componentName}: {reason}");
            else if (op["action"]?.ToString() == "resolve")
                blockers.Add($"{componentName}: {op["message"]?.ToString() ?? "Go Back and correct this component's setup."}");
            if (ReferenceEquals(op, cliOperation) && cliNeedsResolution)
                blockers.Add("Go Back, choose Advanced Setup, and use Unity CLI recovery.");
            summary.Add(new ReviewComponent
            {
                Name = componentName,
                Destination = op["destination"]?.ToString(),
                Action = DisplayAction(op["action"]),
                Details = string.Join("\n", details)
            });
            if (op["pipeline"] is JsonObject pipeline)
            {
                summary.Add(new ReviewComponent
                {
                    Name = "Unity Pipeline",
                    Action = DisplayAction(pipeline["action"]),
                    Details = $"{pipeline["version"]?.ToString() ?? "Missing"} → {pipeline["target"]}\n{pipeline["message"]}"
                });
                CoreSetupButton.Visibility = pipeline["state"]?.ToString() == "incompatible" ? Visibility.Visible : Visibility.Collapsed;
            }
            if (op["requiresApproval"]?.GetValue<bool>() == true && kind is not null)
            {
                var pipelineApproval = op["pipeline"];
                var dependency = pipelineApproval is null ? componentName : "Unity Pipeline";
                approvals.Add(new ReviewDependencyApproval(kind, $"Approve {dependency} replacement",
                    $"{dependency}: {(pipelineApproval?["version"] ?? op["installedVersion"])?.ToString() ?? "Unknown"} → {pipelineApproval?["target"] ?? op["version"]}."));
            }
        }
        ReviewSummary.ItemsSource = summary;
        ReviewActions.Text = IsVerificationOnly ? "Verify the existing setup." :
            string.Join(" · ", summary.GroupBy(component => component.Action).Select(group => $"{group.Key} {group.Count()}"));
        dependencyApprovals = approvals.ToArray();
        ReviewDependencyApprovals.ItemsSource = dependencyApprovals;
        ReviewApprovals.Visibility = conflicts.Length > 0 || marketplace is not null || dependencyApprovals.Length > 0
            ? Visibility.Visible : Visibility.Collapsed;
        var effects = new List<string>();
        if (operations.Any(op => op!["kind"]?.ToString() == "unityCli" && op["action"]?.ToString() != "keep")) effects.Add("CLI changes affect this user across projects and may change PATH.");
        if (operations.Any(op => op!["kind"]?.ToString() == "project" && op["action"]?.ToString() != "keep")) effects.Add("Project changes may trigger imports and compilation. Finish other operations on this project first.");
        if (operations.Any(op => op!["installPipeline"]?.GetValue<bool>() == true)) effects.Add("Pipeline changes the package manifest and may update its lockfile. Unity CLI may update the unity-pipeline skill in agent clients if it lacks the option to skip that step.");
        if (effects.Count > 0) effects.Add("External dependency changes are not automatically undone.");
        var blockedFiles = ChangedPaths(operations, "blocked");
        if (blockedFiles.Length > 0)
            blockers.Add($"A folder occupies the destination for {Path.GetFileName(blockedFiles[0])}. Check the file details, then move the folder if safe or choose another destination.");
        applyBlocked = blockers.Count > 0;
        SetLiveText(ReviewBlockers, string.Join("\n", blockers));
        ReviewWarning.Text = string.Join("\n", effects);
        ReviewWarning.Visibility = ReviewWarning.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        var text = new StringBuilder();
        foreach (var warning in planned["warnings"]!.AsArray()) text.AppendLine("NOTICE: " + warning!.GetValue<string>()).AppendLine();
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
        ReviewScroll.ScrollToTop();
        Status.Text = applyBlocked ? "Resolve the blockers before continuing."
            : ReviewApprovals.Visibility == Visibility.Visible ? "Review and approve each replacement to continue."
            : "Review the planned actions and destinations.";
        UpdateButtons();
    }

    private static string[] ChangedPaths(JsonArray operations, string state) =>
        operations.SelectMany(op => op!["files"]!.AsArray()).Where(file => file?["state"]?.ToString() == state)
            .Select(file => file!["path"]!.GetValue<string>()).ToArray();

    private bool ApprovalsPending =>
        (ConflictNotice.Visibility == Visibility.Visible && ApproveConflicts.IsChecked != true) ||
        (MarketplaceNotice.Visibility == Visibility.Visible && ApproveMarketplace.IsChecked != true) ||
        dependencyApprovals.Any(approval => !approval.Approved);

    private void ReviewApprovalChanged(object sender, RoutedEventArgs e)
    {
        UpdateButtons();
        if (Steps?.SelectedIndex == 1 && !busy && !applyBlocked && ReviewApprovals.Visibility == Visibility.Visible)
            Announce(ApprovalsPending ? "Review and approve each replacement to continue." : "Required replacements approved.");
    }

    private async Task Apply()
    {
        if (!ValidateSetup()) return;
        var request = Request();
        if (plan is null || reviewedRequest != request.ToJsonString())
        {
            await CreatePlan();
            if (Steps.SelectedIndex == 1 && plan is not null) Announce("Selections changed. Review this fresh plan before installing.");
            return;
        }
        if (!ValidateProject(request)) return;
        if (applyBlocked) throw new InvalidOperationException("Resolve the setup issues shown in Review before installing.");
        if (ApprovalsPending) throw new InvalidOperationException("Approve each listed replacement before installing.");
        request["planId"] = plan["planId"]!.DeepClone();
        request["approveDependencies"] = new JsonArray(dependencyApprovals.Where(approval => approval.Approved)
            .Select(approval => JsonValue.Create(approval.Kind)).ToArray());
        var conflicts = ChangedPaths(plan["operations"]!.AsArray(), "conflict");
        request["replaceFiles"] = new JsonArray((ApproveConflicts.IsChecked == true ? conflicts : []).Select(s => JsonValue.Create(s)).ToArray());
        request["replaceMarketplace"] = ApproveMarketplace.IsChecked == true;
        cancelPath = Path.Combine(InstallerPaths.DirectoryFor("requests"), Guid.NewGuid().ToString("N") + ".cancel");
        request["cancelPath"] = cancelPath;
        bool verificationOnly = IsVerificationOnly;
        resultsAction = ResultsAction.Close;
        logPath = null;
        OutcomeProblem.Text = "";
        ResultComponents.ItemsSource = null;
        OutcomeSummary.Text = verificationOnly ? "Verifying setup…" : "Installing…";
        ResultLogButton.Visibility = Visibility.Collapsed;
        ResultText.Clear();
        GoTo(2);
        CancelButton.IsEnabled = true; CancelButton.Visibility = Visibility.Visible;
        Status.Text = verificationOnly ? "Checking the existing setup." : "Installing. Stop requests take effect after the current operation settles.";
        var completed = new JsonArray();
        try
        {
            var result = await Backend().InvokeAsync("apply", request, record => Dispatcher.Invoke(() =>
            {
                var data = record["data"]!;
                if (record["type"]?.ToString() == "progress")
                {
                    if (data["verification"] is not null) completed.Add(data.DeepClone());
                    Announce($"{ComponentName(data["kind"]?.ToString())}: {data["verification"]?["message"]?.ToString() ?? data["status"]?.ToString()}");
                }
                ResultText.AppendText(record["type"]?.GetValue<string>() == "log" ? data["message"]?.ToString() + Environment.NewLine : $"{data["name"]} · {data["kind"]}: {data["verification"]?["message"]?.ToString() ?? data["status"]?.ToString()}\n");
            }));
            RenderOutcome(result, verificationOnly);
        }
        catch (Exception ex)
        {
            RenderOutcome(new JsonObject { ["status"] = "failed", ["message"] = ex.Message, ["completed"] = completed }, verificationOnly);
        }
        finally { if (File.Exists(cancelPath)) File.Delete(cancelPath); cancelPath = null; plan = null; }
        TrackLocations(); SaveSettings();
    }

    private void RenderOutcome(JsonObject result, bool verificationOnly, bool keepPreviousSummary = false)
    {
        var operations = result["operations"] as JsonArray ?? result["completed"] as JsonArray ?? [];
        string status = result["status"]?.ToString() ?? "";
        if (status == "verified")
        {
            var states = operations.Select(op => op?["verification"]?["status"]?.ToString()).ToArray();
            status = states.Length == 0 || states.Any(state => state is not ("ready" or "activationPending")) ? "partial"
                : states.Contains("activationPending") ? "activationPending" : "completed";
        }
        resultsAction = status switch
        {
            "completed" => ResultsAction.Close,
            "activationPending" => ResultsAction.Verify,
            _ => ResultsAction.Retry
        };
        Announce(status switch
        {
            "completed" => verificationOnly ? "Setup verified." : "Setup complete. Start a new agent session to load the installed skills.",
            "activationPending" => "Activation pending. Open and focus Unity, close any blocking dialogs, then verify setup.",
            "partial" => "Some components need attention. Retry to review the remaining work.",
            "cancelled" => "Setup stopped. Completed work remains in place. Retry to review the remaining work.",
            _ => verificationOnly ? "Verification failed. Retry to review setup." : "Installation failed. Retry to review the remaining work."
        });
        var failure = result["failedOperation"];
        var failureMessage = resultsAction == ResultsAction.Retry && status is not ("partial" or "cancelled")
            ? result["message"]?.ToString() ?? "The installer did not report a recognized outcome."
            : "";
        SetLiveText(OutcomeProblem, failure is null ? failureMessage : $"Failed operation: {DescribeOperation(failure)}\n{failureMessage}");
        if (operations.Count > 0)
        {
            OutcomeSummary.Text = "";
            ResultComponents.ItemsSource = operations.OfType<JsonObject>().Select(op => new ReviewComponent
            {
                Name = OperationTitle(op),
                Destination = op["destination"]?.ToString(),
                Action = VerificationState(op["verification"]),
                Details = op["verification"]?["message"]?.ToString() ?? ""
            }).ToArray();
        }
        else if (keepPreviousSummary && ResultComponents.HasItems)
        {
            OutcomeSummary.Text = "Previously reported";
        }
        else
        {
            ResultComponents.ItemsSource = null;
            OutcomeSummary.Text = "No completed operations were reported.";
        }
        logPath = result["logPath"]?.GetValue<string>() ?? logPath;
        ResultLogButton.Visibility = logPath is not null && File.Exists(logPath) ? Visibility.Visible : Visibility.Collapsed;
        ResultText.AppendText($"\nResult: {result["status"]}\n{result["message"]}\n");
        if (result["backupRoot"] is JsonNode backup) ResultText.AppendText($"Backups and recovery plan: {backup}\n");
        if (logPath is not null) ResultText.AppendText($"Diagnostic log: {logPath}\n");
        GoTo(2);
        ResultsScroll.ScrollToTop();
        UpdateButtons();
    }

    private static string DescribeOperation(JsonNode operation)
    {
        var title = OperationTitle(operation);
        return operation["destination"] is JsonNode destination ? $"{title} — {destination}" : title;
    }

    private static string OperationTitle(JsonNode operation)
    {
        var name = (operation["name"] ?? operation["operation"])?.ToString();
        var kind = operation["kind"]?.ToString();
        return kind is null ? name ?? "Setup" : name is null ? ComponentName(kind) : $"{ComponentName(kind)} · {name}";
    }

    private static string VerificationState(JsonNode? verification)
    {
        return verification?["status"]?.ToString() switch
        {
            "ready" => "Ready",
            "activationPending" => "Activation pending",
            "warning" => "Needs attention",
            _ => "Unverified"
        };
    }

    private static void CheckResult(JsonObject result)
    {
        if (result["status"]?.GetValue<string>() == "failed") throw new IOException(result["message"]?.GetValue<string>() ?? "Installer failed.");
    }

    private void RememberWorkspace(string path)
    {
        // Settings store oldest first. Keep the latest spelling when loading older duplicates.
        var workspace = Path.TrimEndingDirectorySeparator(path.Trim().Replace('/', '\\'));
        if (workspace.Length == 0) return;
        knownWorkspaces.RemoveAll(existing => existing.Equals(workspace, StringComparison.OrdinalIgnoreCase));
        knownWorkspaces.Add(workspace);
    }

    private void TrackLocations()
    {
        if (NeedsRepository && Directory.Exists(WorkspacePath.Text.Trim())) RememberWorkspace(WorkspacePath.Text);
        if (Directory.Exists(ProjectPath.Text) && !knownProjects.Contains(ProjectPath.Text)) knownProjects.Add(ProjectPath.Text);
        RefreshHistory();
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
            foreach (var item in settings["workspaces"]?.AsArray() ?? []) RememberWorkspace(item!.GetValue<string>());
            foreach (var item in settings["projects"]?.AsArray() ?? []) knownProjects.Add(item!.GetValue<string>());
            RefreshHistory();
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
        ProjectCandidates.SelectedIndex = -1;
        ProjectPath.Text = path; plan = null;
        DiscoveryStatus.Text = "Explicit project selected. Unity markers and package manifest will be checked before review.";
    }
    private void SelectCli(object sender, RoutedEventArgs e) { if (busy) return; var dialog = new OpenFileDialog { Title = "Select Unity CLI executable", Filter = "Executable|*.exe" }; if (dialog.ShowDialog() == true) CliPath.Text = dialog.FileName; }
    private async void Review(object sender, RoutedEventArgs e) => await Work(CreatePlan);
    private async void Next(object sender, RoutedEventArgs e)
    {
        if (Steps.SelectedIndex == 2)
        {
            if (resultsAction == ResultsAction.Verify) await Work(VerifySetup);
            else if (resultsAction == ResultsAction.Retry) await Work(CreatePlan);
            else if (!busy) Close();
            return;
        }
        await Work(async () => { if (Steps.SelectedIndex == 0) await CreatePlan(); else await Apply(); });
    }
    private void Back(object sender, RoutedEventArgs e)
    {
        if (busy || Steps.SelectedIndex == 0) return;
        plan = null;
        GoTo(0);
        Announce("Choose which skills to install or update.");
        SetupScroll.ScrollToTop();
    }
    private void CloseResults(object sender, RoutedEventArgs e) { if (!busy) Close(); }
    private void Cancel(object sender, RoutedEventArgs e) { if (cancelPath is not null) { File.WriteAllText(cancelPath, "cancel"); CancelButton.IsEnabled = false; Status.Text = "Stop requested. Waiting for the current operation to settle."; } }
    private async Task VerifySetup()
    {
        if (!ValidateSetup()) return;
        var request = Request();
        if (!ValidateProject(request)) return;
        Announce("Verifying setup…");
        try
        {
            var result = await Backend().InvokeAsync("verify", request);
            ResultText.AppendText("\n" + result.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) + "\n");
            RenderOutcome(result, verificationOnly: true, keepPreviousSummary: true);
        }
        catch (Exception ex)
        {
            RenderOutcome(new JsonObject { ["status"] = "failed", ["message"] = ex.Message },
                verificationOnly: true, keepPreviousSummary: true);
        }
    }
    private void OpenData(object sender, RoutedEventArgs e) => Open(InstallerPaths.DirectoryFor("."));
    private void OpenSource(object sender, RoutedEventArgs e) { if (Directory.Exists(SourcePath.Text)) Open(SourcePath.Text); }
    private void OpenLog(object sender, RoutedEventArgs e) { if (logPath is not null && File.Exists(logPath)) Open(logPath); else Status.Text = "No diagnostic log is available yet."; }
    private async void AppUpdates(object sender, RoutedEventArgs e) => await Work(async () => { var release = await releases.LatestAsync(); Status.Text = $"Latest stable installer: {release.Tag}. Download the EXE to update the app; installed skills are updated separately."; Open(release.Page); });
    private void SetupLinks(object sender, RoutedEventArgs e) => Open("https://github.com/AaronDimac/codex-skills/blob/main/tools/installer/README.md#client-prerequisites");
    private void ScopeChanged(object sender, SelectionChangedEventArgs e)
    {
        UpdateCodexRoute();
        UpdateProjectLocation();
    }
    private void UpdateCodexRoute()
    {
        if (CodexWorkspaceRoute is null) return;
        bool workspace = Scope.SelectedIndex == 1;
        bool codexSelected = ClientChoices.Children.OfType<CheckBox>().Any(c => (string)c.Tag == "Codex" && c.IsChecked == true);
        CodexInstallation.Visibility = codexSelected ? Visibility.Visible : Visibility.Collapsed;
        CodexUserRoute.Visibility = workspace ? Visibility.Collapsed : Visibility.Visible;
        CodexWorkspaceRoute.Visibility = workspace ? Visibility.Visible : Visibility.Collapsed;
    }
    private void StepChanged(object sender, SelectionChangedEventArgs e) { if (ReferenceEquals(e.Source, Steps)) UpdateButtons(); }
    private bool IsVerificationOnly => plan?["operations"]?.AsArray().All(op => op!["action"]?.ToString() == "keep") == true;

    private void GoTo(int step) { ((TabItem)Steps.Items[step]).IsEnabled = true; Steps.SelectedIndex = step; if (busy) foreach (TabItem tab in Steps.Items) tab.IsEnabled = Steps.SelectedItem == tab; }
    private void UpdateButtons()
    {
        if (NextButton is null) return;
        NextButton.IsEnabled = !busy && !(Steps.SelectedIndex == 1 && (applyBlocked || ApprovalsPending));
        BackButton.IsEnabled = !busy && Steps.SelectedIndex > 0;
        CloseResultsButton.Visibility = !busy && Steps.SelectedIndex == 2 && resultsAction != ResultsAction.Close
            ? Visibility.Visible : Visibility.Collapsed;
        NextButton.Content = Steps.SelectedIndex switch
        {
            0 => "Review changes",
            1 => IsVerificationOnly ? "Verify setup" : "Install / update",
            _ => resultsAction switch
            {
                ResultsAction.Verify => "Verify setup",
                ResultsAction.Retry => "Retry remaining setup",
                _ => "Close"
            }
        };
    }
    private static string ComponentName(string? kind) => kind switch { "project" => "Live inspection", "unityCli" => "Unity CLI", "portable" => "Skill", "marketplace" => "Codex plugin", _ => kind ?? "Setup" };
    private static string DisplayAction(JsonNode? action) => System.Globalization.CultureInfo.InvariantCulture.TextInfo.ToTitleCase(action?.ToString() ?? "");
    private void Announce(string message)
    {
        SetLiveText(Status, message);
    }

    private static void SetLiveText(TextBlock label, string message)
    {
        if (label.Text == message) return;
        label.Text = message;
        RaiseLiveRegionChanged(label);
    }

    private static void RaiseLiveRegionChanged(TextBlock label)
    {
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
        if (choices.Any(c => c.Selected)) ClearSetupError(SkillError);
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
    private bool UnitySkillSelected => choices.Any(c => c.Selected && c.Name == "unity-scene-context");
    private bool NeedsUnityProject => UnitySkillSelected && (SetupMode.SelectedIndex == 0 || LiveInspection.IsChecked == true);
    private bool NeedsRepository => Scope.SelectedIndex == 1 || NeedsUnityProject;

    private void UpdateSetupControls()
    {
        if (CliRecovery is null) return;
        UnitySettings.Visibility = UnitySkillSelected ? Visibility.Visible : Visibility.Collapsed;
        bool advanced = SetupMode.SelectedIndex == 1;
        RecommendedSummary.Visibility = advanced ? Visibility.Collapsed : Visibility.Visible;
        AdvancedSettings.Visibility = advanced ? Visibility.Visible : Visibility.Collapsed;
        bool liveInspection = LiveInspection.IsChecked == true;
        InstallCli.IsEnabled = liveInspection;
        if (!liveInspection && InstallCli.IsChecked == true) InstallCli.IsChecked = false;
        bool cliEnabled = liveInspection && InstallCli.IsChecked == true;
        if (!advanced || !cliEnabled || !UnitySkillSelected) ClearSetupError(CliError);
        if (!cliEnabled && InstallPipeline.IsChecked == true) InstallPipeline.IsChecked = false;
        InstallPipeline.IsEnabled = cliEnabled;
        CliRequirement.Visibility = liveInspection ? Visibility.Collapsed : Visibility.Visible;
        PipelineRequirement.Visibility = cliEnabled ? Visibility.Collapsed : Visibility.Visible;
        CliRecovery.Visibility = cliEnabled ? Visibility.Visible : Visibility.Collapsed;
        UpdateProjectLocation();
        plan = null;
    }
    private void UseCoreSetup(object sender, RoutedEventArgs e) { SetupMode.SelectedIndex = 1; LiveInspection.IsChecked = true; InstallPipeline.IsChecked = false; UpdateSetupControls(); }
    private void CliRepairTargetChanged(object sender, TextChangedEventArgs e)
    {
        if (ReferenceEquals(sender, ProjectPath))
            ProjectTitle.Text = "Unity project · " + Path.GetFileName(Path.TrimEndingDirectorySeparator(ProjectPath.Text));
        ClearSetupError(ReferenceEquals(sender, CliPath) ? CliError : ProjectError);
        if (RepairCli is null) return;
        RepairCli.IsChecked = false;
        RepairCli.Visibility = Visibility.Collapsed;
    }
    private void RepositoryChanged(object sender, TextChangedEventArgs e)
    {
        if (!IsLoaded || loadingSettings) return;
        ClearSetupError(RepositoryError);
        ClearSetupError(ProjectError);
        CoreSetupButton.Visibility = Visibility.Collapsed;
        ProjectPath.Clear(); ProjectCandidates.ItemsSource = null; ProjectCandidates.Visibility = Visibility.Collapsed;
        DiscoveryDetails.Visibility = Visibility.Collapsed;
        lastDiscovery = "";
        plan = null;
        UpdateProjectLocation();
    }
    private void UpdateProjectLocation()
    {
        if (!IsInitialized) return;
        bool needsUnity = NeedsUnityProject;
        if (!NeedsRepository) ClearSetupError(RepositoryError);
        if (!needsUnity) ClearSetupError(ProjectError);
        ProjectLocation.Visibility = NeedsRepository ? Visibility.Visible : Visibility.Collapsed;
        UnityProjectFields.Visibility = needsUnity ? Visibility.Visible : Visibility.Collapsed;
        discoveryTimer.Stop();
        if (!IsLoaded || loadingSettings || !needsUnity) return;
        var repository = WorkspacePath.Text.Trim();
        if (repository.Length == 0)
            SetLiveText(DiscoveryStatus, "Choose a repository folder to find Unity projects.");
        else if (powerShell is not null && repository != lastDiscovery)
        {
            SetLiveText(DiscoveryStatus, "Looking for Unity projects…");
            discoveryTimer.Start();
        }
    }
    private async void ScanRepository(object sender, RoutedEventArgs e) => await Work(DiscoverProjects);
    private async Task DiscoverProjects()
    {
        discoveryTimer.Stop();
        if (!NeedsUnityProject || powerShell is null) return;
        var repository = WorkspacePath.Text.Trim();
        if (!Directory.Exists(repository))
        {
            SetLiveText(DiscoveryStatus, "Choose an existing repository folder to find Unity projects.");
            return;
        }
        lastDiscovery = repository;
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
            if (complete && candidates.Length == 1) { ProjectPath.Text = candidates[0].Path; ShowCoreSetup(candidates[0].EditorVersion); }
            else if (candidates.Length > 0) { ProjectCandidates.ItemsSource = candidates; ProjectCandidates.Visibility = Visibility.Visible; }
            DiscoveryStatus.Text = complete && candidates.Length == 1 ? "Unity project found."
                : candidates.Length > 0 ? (complete ? "Choose a Unity project from the list." : "Scan incomplete. Choose a listed project or browse for its folder.")
                : complete ? "No Unity project found. Choose a project folder inside the repository."
                : "The scan could not finish. Choose a project folder inside the repository.";
            DiscoveryIssues.Text = string.Join("\n", result["issues"]!.AsArray().Take(5).Select(i => i!.ToString()));
            DiscoveryDetails.Visibility = DiscoveryIssues.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            DiscoveryDetails.IsExpanded = DiscoveryDetails.Visibility == Visibility.Visible;
            Announce(DiscoveryStatus.Text);
        }
        catch { DiscoveryStatus.Text = "Discovery failed. Check the repository path and access permissions, then scan again."; throw; }
        finally { if (File.Exists(cancelPath)) File.Delete(cancelPath); cancelPath = null; CancelButton.Visibility = Visibility.Collapsed; }
    }
    private void ProjectSelected(object sender, SelectionChangedEventArgs e)
    {
        if (ProjectCandidates.SelectedItem is not ProjectCandidate candidate) return;
        ProjectPath.Text = candidate.Path;
        ShowCoreSetup(candidate.EditorVersion);
        plan = null;
        DiscoveryStatus.Text = "Unity project selected.";
        Announce(DiscoveryStatus.Text);
    }
    private void ShowCoreSetup(string version) => CoreSetupButton.Visibility = int.TryParse(version.Split('.')[0], out int major) && major < 6000 ? Visibility.Visible : Visibility.Collapsed;
    private void WindowKeyDown(object sender, KeyEventArgs e)
    {
        // Let the native selector dismiss its popup before Escape can close the wizard.
        if (e.Key != Key.Escape || DropDownOpen) return;
        e.Handled = true;
        if (busy) Cancel(sender, new RoutedEventArgs()); else Close();
    }
    private void RefreshHistory()
    {
        HistoryItems.ItemsSource = knownWorkspaces.AsEnumerable().Reverse().ToArray();
        RepositoryHistory.Visibility = knownWorkspaces.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void SelectHistory(object sender, RoutedEventArgs e)
    {
        if (busy || sender is not Button { DataContext: string path }) return;
        WorkspacePath.Text = path;
        RepositoryHistory.IsExpanded = false;
        WorkspacePath.Focus();
    }

    private async void CopyPath(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string { Length: > 0 } path } button) return;
        try
        {
            Clipboard.SetText(path);
            button.Content = "Copied";
            await Task.Delay(1500);
            button.Content = "Copy path";
        }
        catch (System.Runtime.InteropServices.ExternalException)
        {
            Announce("Clipboard unavailable. Select the path and press Ctrl+C to try again.");
        }
    }

    private void SetupScrollChanged(object sender, SizeChangedEventArgs e)
    {
        // Use the outer viewport so showing the scrollbar cannot flip the breakpoint.
        if (!e.WidthChanged) return;
        bool wide = e.NewSize.Width >= 824;
        ColumnGap.Width = new GridLength(wide ? 16 : 0);
        OptionsColumn.Width = wide ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        Grid.SetColumn(ProjectOptions, wide ? 2 : 0);
        Grid.SetRow(ProjectOptions, wide ? 0 : 1);
        ProjectOptions.Margin = wide ? default : (Thickness)FindResource("SectionGap");
    }

    private bool DropDownOpen => Scope.IsDropDownOpen || CodexRoute.IsDropDownOpen ||
        ProjectCandidates.IsDropDownOpen || SetupMode.IsDropDownOpen;

    private void ScrollPage(object sender, MouseWheelEventArgs e)
    {
        // A closed, focused ComboBox can change selection on wheel input. Let only an
        // open dropdown own the wheel. Text editors also contain a ScrollViewer.
        if (DropDownOpen) return;
        e.Handled = true;
        ((ScrollViewer)sender).RaiseEvent(new MouseWheelEventArgs(e.MouseDevice, e.Timestamp, e.Delta)
        {
            RoutedEvent = Mouse.MouseWheelEvent
        });
    }

    private void WindowClosing(object? sender, CancelEventArgs e) { if (DesignerProperties.GetIsInDesignMode(this)) return; if (busy) { e.Cancel = true; Cancel(this, new RoutedEventArgs()); Status.Text = "Waiting for the current operation to settle. Completed steps remain installed; close again when it finishes."; } else { discoveryTimer.Stop(); SaveSettings(); releases.Dispose(); } }

    public async Task RenderSmokeTestAsync(string output)
    {
        await initialized.Task.WaitAsync(TimeSpan.FromMinutes(2));
        if (powerShell is null || choices.Count == 0) throw new InvalidOperationException("Packaged startup did not load the embedded catalog: " + Status.Text);
        if (Steps.SelectedIndex != 0) throw new InvalidOperationException("The setup page must be selected at startup.");
        if (NextButton.Style is null || TryFindResource("CardBackgroundFillColorDefaultBrush") is not Brush ||
            Background is not SolidColorBrush { Color.A: 255 })
            throw new InvalidOperationException("The Wizard's Fluent resources were not loaded.");
        if (!SystemParameters.HighContrast)
        {
            var accentText = (AccentTextBrushConverter)FindResource("AccentTextBrush");
            if (accentText.Convert(Brushes.Gold, typeof(Brush), null!, System.Globalization.CultureInfo.InvariantCulture) != Brushes.Black ||
                accentText.Convert(Brushes.Navy, typeof(Brush), null!, System.Globalization.CultureInfo.InvariantCulture) != Brushes.White)
                throw new InvalidOperationException("The primary action does not adapt its text to the accent color.");
        }
        var defaultWidth = Width;
        var defaultHeight = Height;
        var fixture = Path.Combine(Path.GetTempPath(), "agent-skills-ui-" + Guid.NewGuid().ToString("N"));
        var workspace = Path.Combine(fixture, "disposable workspace café"); Directory.CreateDirectory(workspace);
        WorkspacePath.Text = workspace; Scope.SelectedIndex = 1;
        SetupMode.SelectedIndex = 1; LiveInspection.IsChecked = false;
        ClientChoices.Children.OfType<CheckBox>().Single(c => (string)c.Tag == "Agents").IsChecked = true;
        async Task SettleLayout()
        {
            UpdateLayout();
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            UpdateLayout();
        }
        async Task CheckPageWheel(ScrollViewer page, FrameworkElement target)
        {
            page.ScrollToTop();
            await SettleLayout();
            var wheel = new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, -120)
            {
                RoutedEvent = Mouse.PreviewMouseWheelEvent
            };
            target.RaiseEvent(wheel);
            await SettleLayout();
            if (!wheel.Handled || page.VerticalOffset <= 0 || page.ScrollableWidth > 0)
                throw new InvalidOperationException($"Wheel input over {target.Name} did not scroll {page.Name}.");
        }
        void CheckDestination(ItemsControl components, int index, string expected, bool canCopy)
        {
            if (components.ItemContainerGenerator.ContainerFromIndex(index) is not ContentPresenter row ||
                row.ContentTemplate.FindName("CopyDestination", row) is not Button copy ||
                row.ContentTemplate.FindName("DestinationRow", row) is not DockPanel destination ||
                !destination.IsVisible || !Equals(copy.Tag, expected) || copy.IsVisible != canCopy)
                throw new InvalidOperationException($"Incorrect path or copy action in {components.Name} row {index}.");
        }

        async Task Capture(string name)
        {
            InvalidateVisual();
            await SettleLayout();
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
            async Task ExpectSetupError(TextBlock label, FrameworkElement target)
            {
                await Work(CreatePlan);
                if (Steps.SelectedIndex != 0 || setupError != label || label.Visibility != Visibility.Visible || !target.IsFocused)
                    throw new InvalidOperationException($"Review did not show {label.Name} and focus {target.Name}. " +
                        $"Shown: {setupError?.Name} ({label.Visibility}). Focused: {(Keyboard.FocusedElement as FrameworkElement)?.Name}. " +
                        $"Step: {Steps.SelectedIndex}. Status: {Status.Text}");
            }
            var savedPowerShell = powerShell;
            powerShell = null;
            PowerShellButton.Visibility = Visibility.Visible;
            await ExpectSetupError(PrerequisiteError, PowerShellButton);
            powerShell = savedPowerShell;
            PowerShellButton.Visibility = Visibility.Collapsed;
            var savedSource = SourcePath.Text;
            SourcePath.Text = Path.Combine(fixture, "missing-source");
            await ExpectSetupError(SourceError, SelectSourceButton);
            SourcePath.Text = savedSource;
            SetupSupport.IsExpanded = false;
            var initialSkill = choices.Single(c => c.Selected);
            CatalogCheckBox(initialSkill).IsChecked = false;
            await ExpectSetupError(SkillError, SkillSearch);
            CatalogCheckBox(initialSkill).IsChecked = true;
            var agentsClient = ClientChoices.Children.OfType<CheckBox>().Single(c => (string)c.Tag == "Agents");
            agentsClient.IsChecked = false;
            var codexClient = ClientChoices.Children.OfType<CheckBox>().Single(c => (string)c.Tag == "Codex");
            await ExpectSetupError(ClientError, codexClient);
            agentsClient.IsChecked = true;
            WorkspacePath.Text = Path.Combine(fixture, "missing-workspace");
            await ExpectSetupError(RepositoryError, WorkspacePath);
            WorkspacePath.Text = workspace;
            codexClient.IsChecked = true;
            if (CodexInstallation.Visibility != Visibility.Visible || CodexWorkspaceRoute.Visibility != Visibility.Visible ||
                CodexUserRoute.Visibility != Visibility.Collapsed || Request()["codexRoute"]?.GetValue<string>() != "portable")
                throw new InvalidOperationException("Workspace Codex setup did not show its fixed portable route.");
            UpdateLayout();
            CodexInstallation.BringIntoView();
            await Capture("setup-codex-workspace");
            SkillSearch.BringIntoView();
            Scope.SelectedIndex = 0;
            if (CodexUserRoute.Visibility != Visibility.Visible || CodexWorkspaceRoute.Visibility != Visibility.Collapsed ||
                Request()["codexRoute"]?.GetValue<string>() != "marketplace")
                throw new InvalidOperationException("User-scoped Codex setup did not offer the recommended marketplace route.");
            CodexRoute.SelectedIndex = 1;
            Scope.SelectedIndex = 1;
            Scope.SelectedIndex = 0;
            if (Request()["codexRoute"]?.GetValue<string>() != "portable")
                throw new InvalidOperationException("Switching scopes did not preserve the user's portable Codex preference.");
            CodexRoute.SelectedIndex = 0;
            codexClient.IsChecked = false;
            if (CodexInstallation.Visibility != Visibility.Collapsed || Request()["codexRoute"]?.GetValue<string>() != "portable")
                throw new InvalidOperationException("Codex options still applied after clearing the client selection.");
            Scope.SelectedIndex = 1;
            string CreateUnityProject(string name)
            {
                var path = Path.Combine(workspace, name);
                foreach (var folder in new[] { "Assets", "Packages", "ProjectSettings" }) Directory.CreateDirectory(Path.Combine(path, folder));
                File.WriteAllText(Path.Combine(path, "Packages", "manifest.json"), "{\"dependencies\":{}}");
                File.WriteAllText(Path.Combine(path, "ProjectSettings", "ProjectVersion.txt"), "m_EditorVersion: 6000.0.67f1");
                return path;
            }
            SetupMode.SelectedIndex = 0;
            if (UnityProjectFields.Visibility != Visibility.Visible || !discoveryTimer.IsEnabled)
                throw new InvalidOperationException("Enabling live Unity setup did not schedule project discovery.");
            await Work(DiscoverProjects);
            if (ProjectPath.Text.Length != 0 || ProjectCandidates.Visibility != Visibility.Collapsed ||
                !DiscoveryStatus.Text.StartsWith("No Unity project found.", StringComparison.Ordinal))
                throw new InvalidOperationException("An empty repository did not offer manual project selection.");
            await ExpectSetupError(ProjectError, ChooseProjectButton);
            ProjectPath.Text = workspace;
            await ExpectSetupError(ProjectError, ChooseProjectButton);
            var project = CreateUnityProject("game");
            await Work(DiscoverProjects);
            if (ProjectPath.Text != project) throw new InvalidOperationException("Nested project discovery failed.");
            CreateUnityProject("samples");
            await Work(DiscoverProjects);
            if (ProjectPath.Text.Length != 0 || ProjectCandidates.Visibility != Visibility.Visible || ProjectCandidates.Items.Count != 2)
                throw new InvalidOperationException("Multiple Unity projects did not require an explicit choice.");
            ProjectCandidates.SelectedItem = ProjectCandidates.Items.Cast<ProjectCandidate>().Single(candidate => candidate.Path == project);
            if (ProjectPath.Text != project || DiscoveryStatus.Text != "Unity project selected." || Status.Text != DiscoveryStatus.Text)
                throw new InvalidOperationException("The project choice did not update the selected path and status.");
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
            SetupScroll.ScrollToTop();
            await Capture("setup-recommended");
            if (!Equals(CopyProject.Tag, project) || !ProjectTitle.Text.EndsWith("game", StringComparison.Ordinal))
                throw new InvalidOperationException("The project label or copy action lost the selected path.");
            Width = MinWidth; Height = MinHeight;
            await SettleLayout();
            if (Grid.GetRow(ProjectOptions) != 1 || WorkspacePath.TextWrapping != TextWrapping.Wrap)
                throw new InvalidOperationException("The compact layout did not stack columns and wrap the repository.");
            Scope.Focus();
            await CheckPageWheel(SetupScroll, Scope);
            if (Scope.SelectedIndex != 1) throw new InvalidOperationException("Wheel input changed the installation scope.");
            Scope.IsDropDownOpen = true;
            await SettleLayout();
            if (!DropDownOpen) throw new InvalidOperationException("The scope dropdown did not open.");
            var escape = new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(this), Environment.TickCount, Key.Escape)
            {
                RoutedEvent = Keyboard.PreviewKeyDownEvent
            };
            Scope.RaiseEvent(escape);
            if (!escape.Handled)
            {
                escape.RoutedEvent = Keyboard.KeyDownEvent;
                Scope.RaiseEvent(escape);
            }
            await SettleLayout();
            if (DropDownOpen || !IsVisible) throw new InvalidOperationException("Escape did not dismiss just the dropdown.");
            ProjectLocation.BringIntoView();
            await Capture("project-small");
            Width = 920; Height = 650;
            await SettleLayout();
            if (Grid.GetColumn(ProjectOptions) != 2 || SetupScroll.ScrollableWidth > 0)
                throw new InvalidOperationException("The medium layout did not restore the second column.");
            Width = Math.Max(1340, defaultWidth); Height = defaultHeight;
            SetupScroll.ScrollToTop();
            await Capture("setup-wide");
            Width = defaultWidth;
            SetupScroll.ScrollToTop();
#pragma warning disable WPF0001 // Preview both WPF themes without changing Windows settings.
            var originalTheme = ThemeMode;
            try
            {
                ThemeMode = ThemeMode.Light;
                await Capture("setup-light");
                ThemeMode = ThemeMode.Dark;
                await Capture("setup-dark");
            }
            finally { ThemeMode = originalTheme; }
#pragma warning restore WPF0001
            SetupMode.SelectedIndex = 1;
            LiveInspection.IsChecked = true;
            InstallCli.IsChecked = false;
            if (RecommendedSummary.Visibility != Visibility.Collapsed || CliRequirement.Visibility != Visibility.Collapsed ||
                InstallPipeline.IsEnabled || PipelineRequirement.Visibility != Visibility.Visible ||
                CliRecovery.Visibility != Visibility.Collapsed)
                throw new InvalidOperationException("Advanced Setup did not explain the disabled CLI-dependent options.");
            InstallCli.IsChecked = true;
            if (!InstallPipeline.IsEnabled || PipelineRequirement.Visibility != Visibility.Collapsed ||
                CliRecovery.Visibility != Visibility.Visible)
                throw new InvalidOperationException("Enabling diagnostics did not reveal the CLI recovery options.");
            var missingCli = Path.Combine(fixture, "missing-unity.exe");
            CliPath.Text = missingCli;
            await ExpectSetupError(CliError, CliPath);
            RepairCli.Visibility = Visibility.Visible;
            RepairCli.IsChecked = true;
            if (Request()["repairUnityCli"]?.GetValue<bool>() != true)
                throw new InvalidOperationException("The active Unity CLI repair choice was omitted.");
            SetupMode.SelectedIndex = 0;
            if (RecommendedSummary.Visibility != Visibility.Visible || AdvancedSettings.Visibility != Visibility.Collapsed)
                throw new InvalidOperationException("Recommended Setup did not show its own summary.");
            if (Request().ContainsKey("unityCliPath") || Request().ContainsKey("repairUnityCli"))
                throw new InvalidOperationException("Recommended Setup received hidden CLI options.");
            SetupMode.SelectedIndex = 1;
            if (Request()["unityCliPath"]?.GetValue<string>() != missingCli)
                throw new InvalidOperationException("Returning to Advanced Setup lost the CLI override.");
            RepairCli.Visibility = Visibility.Collapsed;
            if (Request().ContainsKey("repairUnityCli"))
                throw new InvalidOperationException("Review received an unavailable repair option.");
            RepairCli.IsChecked = false;
            LiveInspection.IsChecked = false;
            if (InstallCli.IsEnabled || InstallCli.IsChecked == true || CliRequirement.Visibility != Visibility.Visible ||
                InstallPipeline.IsEnabled || InstallPipeline.IsChecked == true ||
                PipelineRequirement.Visibility != Visibility.Visible || CliRecovery.Visibility != Visibility.Collapsed)
                throw new InvalidOperationException("Turning off live inspection did not explain or clear its dependent options.");
            // Leave the invalid value in the field while the portable-only plan and install run.
            Scope.SelectedIndex = 0;
            WorkspacePath.Text = fixture;
            if (ProjectLocation.Visibility != Visibility.Collapsed || discoveryTimer.IsEnabled ||
                Request()["repoRoot"]?.GetValue<string>() != "")
                throw new InvalidOperationException("User-scoped portable setup still required a location.");
            await Work(CreatePlan);
            if (Steps.SelectedIndex != 1 || lastDiscovery.Length != 0 || ReviewLocations.Visibility != Visibility.Collapsed)
                throw new InvalidOperationException("User-scoped portable review did not skip project discovery.");
            Back(this, new RoutedEventArgs());
            WorkspacePath.Text = workspace;
            Scope.SelectedIndex = 1;
            if (ProjectLocation.Visibility != Visibility.Visible || UnityProjectFields.Visibility != Visibility.Collapsed ||
                discoveryTimer.IsEnabled || Request()["repoRoot"]?.GetValue<string>() != workspace)
                throw new InvalidOperationException("Workspace-scoped portable setup did not show only its repository.");
            await Capture("step-1");
            SkillSearch.Text = instructionSkill.Name;
            await Work(CreatePlan);
            if (Steps.SelectedIndex != 1 || plan is null || !ReviewSkills.Text.Contains(selectedSkill.Name, StringComparison.Ordinal))
                throw new InvalidOperationException("Review did not include the hidden selection: " + Status.Text);
            if (ReviewSummary.Items.Cast<ReviewComponent>().SingleOrDefault() is not { Action: "Install" } component ||
                component.Destination?.Contains(workspace, StringComparison.Ordinal) != true)
                throw new InvalidOperationException("Review did not show the planned action and destination.");
            await Capture("step-2");
            Width = MinWidth; Height = MinHeight;
            await Capture("review-small");
            FileDetails.IsExpanded = true;
            await CheckPageWheel(ReviewScroll, ReviewText);
            FileDetails.IsExpanded = false;
            ReviewScroll.ScrollToTop();
            var realPlan = plan!;
            var reviewFixture = JsonNode.Parse("""
                {"operations":[
                  {"kind":"portable","action":"install","files":[{"state":"conflict","path":"C:\\Example\\SKILL.md"}]},
                  {"kind":"marketplace","action":"install","collision":true,"marketplace":"example","previousRoot":"C:\\Old","destination":"C:\\New","files":[]},
                  {"kind":"unityCli","action":"replace","destination":"User-global Unity CLI","requiresApproval":true,"installedVersion":"2.0","version":"1.2","files":[]},
                  {"kind":"project","action":"install","requiresApproval":true,"pipeline":{"action":"replace","version":"2.0","target":"1.0"},"files":[]}
                ],"warnings":[]}
                """)!.AsObject();
            RenderReview(reviewFixture, Request());
            await Capture("review-approvals-small");
            CheckDestination(ReviewSummary, 1, @"C:\New", true);
            CheckDestination(ReviewSummary, 2, "User-global Unity CLI", false);
            if (NextButton.IsEnabled || ConflictNotice.Visibility != Visibility.Visible ||
                MarketplaceNotice.Visibility != Visibility.Visible || dependencyApprovals.Length != 2 ||
                !MarketplaceLocations.Text.Contains("C:\\Old", StringComparison.Ordinal))
                throw new InvalidOperationException("Review did not present all replacement approvals before enabling installation.");
            ApproveConflicts.IsChecked = ApproveMarketplace.IsChecked = true;
            for (int index = 0; index < dependencyApprovals.Length; index++)
            {
                if (NextButton.IsEnabled ||
                    ReviewDependencyApprovals.ItemContainerGenerator.ContainerFromIndex(index) is not ContentPresenter row ||
                    ReviewDependencyApprovals.ItemTemplate.FindName("ApproveDependency", row) is not CheckBox approveDependency)
                    throw new InvalidOperationException("Review did not require independent dependency approval.");
                approveDependency.IsChecked = true;
            }
            if (!NextButton.IsEnabled) throw new InvalidOperationException("Review remained blocked after all replacements were approved.");
            reviewFixture["operations"]![0]!["blocker"] = "Choose a writable destination.";
            RenderReview(reviewFixture, Request());
            if (NextButton.IsEnabled || !ReviewBlockers.Text.Contains("Choose a writable destination.", StringComparison.Ordinal) ||
                !ApprovalsPending)
                throw new InvalidOperationException("Refreshing Review did not show the blocker and reset approval.");
            RenderReview(realPlan, Request());
            await Work(Apply);
            if (!File.Exists(Path.Combine(workspace, ".agents", "skills", selectedSkill.Name, "SKILL.md"))) throw new InvalidOperationException("Desktop installation did not create the selected portable skill.");
            if (!Equals(NextButton.Content, "Close") || CloseResultsButton.Visibility != Visibility.Collapsed ||
                !Status.Text.StartsWith("Setup complete.", StringComparison.Ordinal) ||
                !ResultComponents.Items.Cast<ReviewComponent>().Any(row =>
                    row.Name.Contains(selectedSkill.Name, StringComparison.Ordinal) && row.Destination == component.Destination))
                throw new InvalidOperationException("Successful installation did not identify completed work and offer Close.");
            Width = defaultWidth; Height = defaultHeight;
            if (!ResultText.Text.Contains(workspace, StringComparison.Ordinal))
                throw new InvalidOperationException("Operation details lost the Unicode workspace path.");
            await Capture("step-3");
            CheckDestination(ResultComponents, 0, component.Destination!, true);
            Width = MinWidth; Height = MinHeight;
            OperationDetails.IsExpanded = true;
            await CheckPageWheel(ResultsScroll, ResultText);
            OperationDetails.IsExpanded = false;
            await SettleLayout();
            ResultsScroll.ScrollToTop();
            Width = defaultWidth; Height = defaultHeight;
            var resultFixture = JsonNode.Parse("""
                {"completed":[{"kind":"portable","name":"documentation","verification":{"status":"ready","message":"Installation verified."}},
                              {"kind":"project","name":"unity-scene-context","verification":{"status":"activationPending","message":"Open Unity."}}],
                 "message":"Example installation error."}
                """)!.AsObject();
            foreach (var (status, action) in new[]
            {
                ("activationPending", "Verify setup"), ("partial", "Retry remaining setup"),
                ("cancelled", "Retry remaining setup"), ("failed", "Retry remaining setup")
            })
            {
                resultFixture["status"] = status;
                if (status == "failed")
                    resultFixture["failedOperation"] = new JsonObject { ["kind"] = "unityCli", ["name"] = "unity-scene-context" };
                RenderOutcome(resultFixture, verificationOnly: false);
                if (!Equals(NextButton.Content, action) || CloseResultsButton.Visibility != Visibility.Visible ||
                    !ResultComponents.Items.Cast<ReviewComponent>().Any(row => row.Name.Contains("documentation", StringComparison.Ordinal)) ||
                    (status == "failed" && !OutcomeProblem.Text.Contains("Unity CLI", StringComparison.Ordinal)))
                    throw new InvalidOperationException($"Results did not offer {action} and show completed work for {status}.");
                if (status == "activationPending") await Capture("results-activation-pending");
            }
            RenderOutcome(new JsonObject { ["status"] = "failed" }, verificationOnly: true, keepPreviousSummary: true);
            if (ResultComponents.Items.Count != 2 || OutcomeSummary.Text != "Previously reported")
                throw new InvalidOperationException("A failed verification lost or mislabelled earlier results.");
            RenderOutcome(JsonNode.Parse("""
                {"status":"completed","completed":[{"kind":"unityCli","destination":"User-global Unity CLI"}]}
                """)!.AsObject(), verificationOnly: false);
            await SettleLayout();
            CheckDestination(ResultComponents, 0, "User-global Unity CLI", false);
            var verificationFixture = new JsonObject { ["status"] = "verified", ["operations"] = resultFixture["completed"]!.DeepClone() };
            RenderOutcome(verificationFixture, verificationOnly: true);
            if (!Equals(NextButton.Content, "Verify setup"))
                throw new InvalidOperationException("Verification with pending activation did not offer another check.");
            verificationFixture["operations"]![0]!["verification"]!["status"] = "warning";
            RenderOutcome(verificationFixture, verificationOnly: true);
            if (!Equals(NextButton.Content, "Retry remaining setup"))
                throw new InvalidOperationException("Verification with warnings did not offer a fresh review.");
            GoTo(0);
            await Work(CreatePlan);
            if (!Equals(NextButton.Content, "Verify setup"))
                throw new InvalidOperationException("A current installation did not offer verification.");
            await Work(Apply);
            if (Status.Text != "Setup verified." || !Equals(NextButton.Content, "Close"))
                throw new InvalidOperationException("Verification did not report completion: " + Status.Text);
            await Work(VerifySetup);
            if (Status.Text != "Setup verified." || !Equals(NextButton.Content, "Close"))
                throw new InvalidOperationException("The verification command did not report the existing setup as ready: " + Status.Text);
            Back(this, new RoutedEventArgs()); Width = MinWidth; Height = MinHeight;
            SkillSearch.Clear();
            if (!HistoryItems.Items.Contains(workspace))
                throw new InvalidOperationException("The installed workspace was not added to repository history.");
            RememberWorkspace(fixture);
            RememberWorkspace(workspace.ToUpperInvariant() + "/");
            TrackLocations();
            if (HistoryItems.Items.Count != 2 || !Equals(HistoryItems.Items[0], workspace) ||
                !Equals(HistoryItems.Items[1], fixture))
                throw new InvalidOperationException("Repeated workspace use did not update or deduplicate history.");
            WorkspacePath.Text = Path.Combine(fixture, new string('w', 130), "Deep folder");
            RepositoryHistory.IsExpanded = true;
            await SettleLayout();
            if (WorkspacePath.LineCount < 2 || SetupScroll.ScrollableWidth > 0)
                throw new InvalidOperationException("The long repository path did not wrap.");
            HistoryItems.BringIntoView();
            await Capture("history-small");
            var historyItem = HistoryItems.ItemContainerGenerator.ContainerFromItem(workspace);
            var historyButton = (Button)VisualTreeHelper.GetChild(historyItem, 0);
            historyButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if (WorkspacePath.Text != workspace || RepositoryHistory.IsExpanded)
                throw new InvalidOperationException("Choosing a repository did not restore its exact path.");
            SkillSearch.Focus();
            SetupScroll.ScrollToTop();
            await Capture("setup-small");
            SkillSearch.Text = instructionSkill.Name;
            await Capture("setup-filtered-small");
        }
        finally { if (Path.GetFullPath(fixture).StartsWith(Path.GetFullPath(Path.GetTempPath()), StringComparison.OrdinalIgnoreCase)) Directory.Delete(fixture, true); }
        GoTo(0);
    }
}
