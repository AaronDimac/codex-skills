#if UNITY_EDITOR
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using UnityEditor;
using UnityEngine;
using UnityEngine.SceneManagement;

namespace AgentContext.Editor
{
    public static partial class AgentSceneSnapshotExporter
    {
        private const string FingerprintVersion = "2";
        private const int DefaultRetentionDays = 30;
        private const int DefaultRetainedRequestGroups = 200;

        private static FileStream AcquireArtifactLock()
        {
            Directory.CreateDirectory(GetContextDirectory());
            string path = Path.Combine(GetContextDirectory(), ".artifact.lock");
            // Polling runs on Unity's main thread. Sleeping here stalls Pipeline too.
            try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException exception)
            {
                throw new AgentRequestException("artifact_lock_timeout", "Artifact lock unavailable. Retry when maintenance has finished. " + exception.Message);
            }
        }

        private static void PrepareArtifactIdentity(OperationContext context)
        {
            context.response.projectIdentity = NormalizeProjectIdentity(Directory.GetParent(Application.dataPath).FullName);
            context.response.contentIdentities = CollectContentIdentities(context.request).OrderBy(item => item.kind, StringComparer.Ordinal).ThenBy(item => item.path, StringComparer.Ordinal).ToArray();
            string canonical = CanonicalRequest(context.request);
            string identityBlock = string.Join("\n", context.response.contentIdentities.Select(item => item.kind + "|" + item.path + "|" + item.identity + "|" + item.dirty).ToArray());
            string input = "agent-context-fingerprint-v" + FingerprintVersion + "\n" + canonical + "\n" + context.response.projectIdentity + "\n" + Application.unityVersion + "\n" + ExporterVersion + "\n" + SchemaVersion + "\n" + EditorSessionId + "\n" + identityBlock;
            context.response.requestFingerprint = Sha256(input);
            context.response.fingerprintAlgorithm = "SHA256";
            context.response.fingerprintVersion = FingerprintVersion;
        }

        private static string NormalizeProjectIdentity(string path)
        {
            string full = Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).Replace('\\', '/');
            return Application.platform == RuntimePlatform.WindowsEditor ? full.ToLowerInvariant() : full;
        }

        private static bool UsesActiveScene(RequestEnvelope request)
        {
            RequestQuery query = request.query;
            switch (request.operation)
            {
                case "compareObjects":
                    return new[] { query?.left, query?.right }.Any(target => target != null
                        && string.IsNullOrWhiteSpace(target.assetPath) && string.IsNullOrWhiteSpace(target.scenePath));
                case "descendantComponents":
                    return string.IsNullOrWhiteSpace(query?.assetPath) && string.IsNullOrWhiteSpace(query?.scenePath);
                case "sceneIndex":
                case "findObjects":
                case "objectDetails":
                case "batchObjectDetails":
                case "sceneWiringSummary":
                case "referenceSearch":
                    return string.IsNullOrWhiteSpace(query?.scenePath);
                default:
                    return false;
            }
        }

        private static IEnumerable<ContentIdentity> CollectContentIdentities(RequestEnvelope request)
        {
            if (request.operation == "editorStatus" || request.operation == "refreshAssets" || request.operation == "maintainArtifacts") yield break;
            var paths = new HashSet<string>(FilePathComparer);
            RequestQuery query = request.query;
            bool usesActiveScene = UsesActiveScene(request);
            if (query != null)
            {
                AddIdentityPath(paths, query.scenePath); AddIdentityPath(paths, query.assetPath); AddIdentityPath(paths, query.targetAssetPath);
                AddIdentityPath(paths, query.leftScenePath); AddIdentityPath(paths, query.rightScenePath);
                if (query.assetRoots != null) foreach (string path in query.assetRoots) AddIdentityPath(paths, path);
                if (query.left != null) { AddIdentityPath(paths, query.left.scenePath); AddIdentityPath(paths, query.left.assetPath); }
                if (query.right != null) { AddIdentityPath(paths, query.right.scenePath); AddIdentityPath(paths, query.right.assetPath); }
            }
            if (request.operation == "assetIndex" && paths.Count == 0) AddIdentityPath(paths, "Assets");
            // A reference target or the other side of a comparison can already
            // contribute a path without identifying the scene being inspected.
            if (usesActiveScene)
            {
                Scene active = SceneManager.GetActiveScene();
                if (active.IsValid()) AddIdentityPath(paths, active.path);
            }
            foreach (string path in paths)
            {
                Scene loaded = SceneManager.GetSceneByPath(path);
                bool dirty = loaded.IsValid() && loaded.isLoaded && loaded.isDirty;
                string value = dirty ? HashLiveScene(loaded) : AssetDatabase.IsValidFolder(path) ? HashAssetFolder(path) : AssetDatabase.GetAssetDependencyHash(path).ToString();
                yield return new ContentIdentity { kind = path.EndsWith(".unity", StringComparison.OrdinalIgnoreCase) ? "scene" : "asset", path = path, identity = value, live = dirty, dirty = dirty };
            }
            Scene unsaved = SceneManager.GetActiveScene();
            if (unsaved.IsValid() && unsaved.isLoaded && string.IsNullOrEmpty(unsaved.path) && usesActiveScene)
            {
                yield return new ContentIdentity { kind = "scene", path = "<unsaved-active-scene>", identity = HashLiveScene(unsaved), live = true, dirty = true };
            }
        }

        private static void AddIdentityPath(HashSet<string> paths, string path)
        {
            path = NormalizeAssetPath(path);
            if (IsAssetsPath(path) && (AssetDatabase.IsValidFolder(path) || AssetDatabase.LoadMainAssetAtPath(path) != null)) paths.Add(path);
        }

        private static string HashAssetFolder(string root)
        {
            var builder = new StringBuilder();
            foreach (string guid in AssetDatabase.FindAssets(string.Empty, new[] { root }).OrderBy(item => item, StringComparer.Ordinal))
            {
                string path = AssetDatabase.GUIDToAssetPath(guid);
                if (string.IsNullOrEmpty(path) || AssetDatabase.IsValidFolder(path)) continue;
                builder.Append(path).Append('|').Append(AssetDatabase.GetAssetDependencyHash(path).ToString()).Append('\n');
            }
            return Sha256(builder.ToString());
        }

        private static string HashLiveScene(Scene scene)
        {
            var builder = new StringBuilder();
            foreach (GameObject item in TraverseScene(scene))
            {
                builder.Append(GetSiblingIndexPath(item.transform)).Append('|').Append(item.name).Append('|').Append(item.activeSelf).Append('|').Append(item.layer).Append('\n');
                foreach (Component component in item.GetComponents<Component>())
                {
                    if (component == null) { builder.Append("Missing Script\n"); continue; }
                    builder.Append(component.GetType().FullName).Append('|');
                    try
                    {
                        string serializedJson = EditorJsonUtility.ToJson(component, false);
                        serializedJson = Regex.Replace(serializedJson, "\\\"instanceID\\\":-?[0-9]+", "\\\"instanceID\\\":0");
                        builder.Append(serializedJson).Append('|');
                        SerializedObject serialized = new SerializedObject(component);
                        SerializedProperty property = serialized.GetIterator();
                        bool enter = true;
                        while (property.NextVisible(enter))
                        {
                            enter = false;
                            if (property.propertyPath == "m_ObjectHideFlags" || property.propertyPath == "m_CorrespondingSourceObject" || property.propertyPath == "m_PrefabInstance" || property.propertyPath == "m_PrefabAsset") continue;
                            if (property.propertyType == SerializedPropertyType.ObjectReference) builder.Append(property.propertyPath).Append('=').Append(StableReference(property.objectReferenceValue)).Append(';');
                        }
                    }
                    catch { builder.Append("unavailable"); }
                    builder.Append('\n');
                }
            }
            return Sha256(builder.ToString());
        }

        private static string StableReference(UnityEngine.Object value)
        {
            if (value == null) return "null";
            string path = AssetDatabase.GetAssetPath(value);
            return value.GetType().FullName + "|" + path + "|" + (string.IsNullOrEmpty(path) ? value.name : AssetDatabase.AssetPathToGUID(path));
        }

        private static string CanonicalRequest(RequestEnvelope request)
        {
            RequestQuery q = request.query ?? new RequestQuery();
            RequestLimits l = request.limits ?? new RequestLimits();
            string[] include = GetRequestedProjectionNames(q);
            string[] types = (q.componentTypes ?? new string[0]).Where(item => !string.IsNullOrWhiteSpace(item)).Select(item => item.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray();
            string[] roots = (q.assetRoots ?? new string[0]).Select(NormalizeAssetPath).Distinct(FilePathComparer).OrderBy(item => item, FilePathComparer).ToArray();
            string[] filters = (q.assetFilters ?? new string[0]).Where(item => !string.IsNullOrWhiteSpace(item)).Select(item => item.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray();
            // Each result corresponds to its input position, including failed targets.
            string[] targetSpecs = (q.targets ?? new ObjectTarget[0]).Select(CanonicalObjectTarget).ToArray();
            return "schema=" + SchemaVersion + "\noperation=" + (request.operation ?? string.Empty).Trim() + "\n"
                + "scene=" + NormalizeAssetPath(q.scenePath) + "\nasset=" + NormalizeAssetPath(q.assetPath) + "\nroots=" + string.Join("|", roots) + "\nfilters=" + string.Join("|", filters)
                + "\npathContains=" + (q.pathContains ?? string.Empty) + "\ntypeContains=" + (q.typeContains ?? string.Empty) + "\ncomponentTypeContains=" + (q.componentTypeContains ?? string.Empty)
                + "\nfieldPathContains=" + (q.fieldPathContains ?? string.Empty) + "\nglobalObjectId=" + (q.globalObjectId ?? string.Empty) + "\nindexedPath=" + (q.indexedPath ?? string.Empty)
                + "\nobjectPath=" + NormalizeHierarchyPath(q.objectPath) + "\nobjectName=" + (q.objectName ?? string.Empty) + "\nfieldPaths=" + string.Join("|", (q.fieldPaths ?? new string[0]).OrderBy(item => item, StringComparer.Ordinal)) + "\nrootGlobalObjectId=" + (q.rootGlobalObjectId ?? string.Empty)
                + "\nrootIndexedPath=" + (q.rootIndexedPath ?? string.Empty) + "\nrootPath=" + NormalizeHierarchyPath(q.rootPath) + "\ntargetAsset=" + NormalizeAssetPath(q.targetAssetPath)
                + "\ntargetId=" + (q.targetGlobalObjectId ?? string.Empty) + "\ninclude=" + string.Join("|", include) + "\nincludeSpec=" + string.Join("|", (q.include ?? new string[0]).Where(item => !string.IsNullOrWhiteSpace(item)).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray()) + "\ncomponentTypes=" + string.Join("|", types)
                + "\nmatchAll=" + q.matchAll + "\ntargets=" + string.Join("|", targetSpecs)
                + "\ncomponentScope=" + (string.IsNullOrWhiteSpace(q.componentScope) ? "rootAndDescendants" : q.componentScope.ToLowerInvariant()) + "\ncomponentMatchMode=" + (string.IsNullOrWhiteSpace(q.componentMatchMode) ? "assignable" : q.componentMatchMode.ToLowerInvariant()) + "\ncompareScope=" + (string.IsNullOrWhiteSpace(q.compareScope) ? "target" : q.compareScope.ToLowerInvariant())
                + "\nleftScene=" + NormalizeAssetPath(q.leftScenePath) + "\nrightScene=" + NormalizeAssetPath(q.rightScenePath)
                + "\nleft=" + CanonicalTarget(q.left) + "\nright=" + CanonicalTarget(q.right) + "\nabsTol=" + (q.absoluteTolerance > 0 ? q.absoluteTolerance : 1e-5).ToString("R", CultureInfo.InvariantCulture)
                + "\nrelTol=" + (q.relativeTolerance > 0 ? q.relativeTolerance : 1e-5).ToString("R", CultureInfo.InvariantCulture)
                + "\nmaxResults=" + (l.maxResults > 0 ? l.maxResults : DefaultMaxResults) + "\nmaxSerializedNodes=" + (l.maxSerializedNodes > 0 ? l.maxSerializedNodes : DefaultMaxSerializedNodes)
                + "\nmaxNestingDepth=" + (l.maxNestingDepth > 0 ? l.maxNestingDepth : DefaultMaxNestingDepth) + "\nmaxArrayElements=" + (l.maxArrayElements > 0 ? l.maxArrayElements : DefaultMaxArrayElements)
                + "\nmaxStringLength=" + (l.maxStringLength > 0 ? l.maxStringLength : DefaultMaxStringLength) + "\nmaxHierarchyDepth=" + (l.maxHierarchyDepth > 0 ? l.maxHierarchyDepth : 32);
        }

        private static string CanonicalTarget(CompareTarget target)
        {
            if (target == null) return string.Empty;
            return NormalizeAssetPath(target.scenePath) + "|" + NormalizeAssetPath(target.assetPath) + "|" + (target.globalObjectId ?? string.Empty) + "|" + (target.indexedPath ?? string.Empty) + "|" + NormalizeHierarchyPath(target.objectPath) + "|" + (target.objectName ?? string.Empty);
        }

        private static string CanonicalObjectTarget(ObjectTarget target)
        {
            if (target == null) return string.Empty;
            return (target.globalObjectId ?? string.Empty) + "|" + (target.indexedPath ?? string.Empty) + "|" + NormalizeHierarchyPath(target.objectPath) + "|" + (target.objectName ?? string.Empty) + "|" + string.Join(",", (target.componentTypes ?? new string[0]).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray());
        }

        private static string Sha256(string value)
        {
            using (SHA256 sha = SHA256.Create()) return string.Concat(sha.ComputeHash(Encoding.UTF8.GetBytes(value ?? string.Empty)).Select(item => item.ToString("x2", CultureInfo.InvariantCulture)).ToArray());
        }

        private static string[] GetRequestedProjectionNames(RequestQuery query)
        {
            string[] values = query == null || query.include == null || query.include.Length == 0 ? new[] { "hierarchy", "transform", "components" } : query.include;
            return values.Where(item => !string.IsNullOrWhiteSpace(item)).Select(item => NormalizeProjectionCategory(item.Trim())).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray();
        }

        // The response files are the historical record. Only this Editor domain's
        // bounded working set participates in live lookups, even after a project move.
        private const int MaxLiveResults = 32;
        private const double LiveResultLifetimeSeconds = 300;
        private sealed class LiveResult
        {
            internal ResponseEnvelope response;
            internal double created;
            internal double lastUsed;
        }

        private static readonly Dictionary<string, LiveResult> LiveResults = new Dictionary<string, LiveResult>();

        private static bool CanReuse(ResponseEnvelope response)
        {
            return response.request.operation != "editorStatus" && response.request.operation != "refreshAssets"
                && response.request.operation != "maintainArtifacts" && response.contentIdentities.Length != 0;
        }

        private static bool TryReuseArtifact(OperationContext context)
        {
            ResponseEnvelope response = context.response;
            // An explicitly retained request must own independent files.
            if (response.request.keepArtifacts || !CanReuse(response) || !LiveResults.TryGetValue(response.requestFingerprint, out LiveResult entry)) return false;

            double now = EditorApplication.timeSinceStartup;
            ResponseEnvelope match = entry.response;
            if (now - entry.created >= LiveResultLifetimeSeconds || !match.outputPaths.All(File.Exists))
            {
                LiveResults.Remove(response.requestFingerprint);
                return false;
            }

            // Extend the reader grace period on disk, never the in-memory expiry.
            string owner = Path.Combine(GetResponsesDirectory(), match.request.requestId + ".response.json");
            if (!File.Exists(owner) || !IsSafeArtifactPath(owner)) return false;
            if (match.transient)
            {
                try { File.SetLastWriteTimeUtc(owner, DateTime.UtcNow); }
                catch (IOException) { return false; }
                catch (UnauthorizedAccessException) { return false; }
            }
            entry.lastUsed = now;
            response.success = true;
            response.provenance = "cached";
            response.sharedFromRequestId = match.request.requestId;
            context.completedProjections.AddRange(match.completedProjections);
            context.partialProjections.AddRange(match.partialProjections);
            context.projectionWarnings.AddRange(match.projectionWarnings);
            context.outputPaths.AddRange(match.outputPaths);
            response.counts = match.counts;
            foreach (string warning in match.warnings) context.Warn(warning);
            return true;
        }

        private static void RememberLiveResult(ResponseEnvelope response)
        {
            if (!response.success || response.provenance != "live" || !CanReuse(response)) return;
            if (LiveResults.Count >= MaxLiveResults && !LiveResults.ContainsKey(response.requestFingerprint))
            {
                string oldest = LiveResults.OrderBy(pair => pair.Value.lastUsed).First().Key;
                LiveResults.Remove(oldest);
            }
            double now = EditorApplication.timeSinceStartup;
            LiveResults[response.requestFingerprint] = new LiveResult { response = response, created = now, lastUsed = now };
        }

        private static IEnumerator<string> idleResponses;
        private static double nextSweepTime;

        // Walk a few response envelopes per idle poll. Never scan Results to infer
        // ownership: it can contain user files and outputs shared by other readers.
        private static void RetireIdleArtifacts()
        {
            double now = EditorApplication.timeSinceStartup;
            if (now < nextSweepTime) return;
            string directory = GetResponsesDirectory();
            if (!Directory.Exists(directory) || !IsSafeArtifactPath(Path.Combine(directory, "probe.response.json"))) return;
            try
            {
                using (FileStream guard = new FileStream(Path.Combine(GetContextDirectory(), ".artifact.lock"),
                    FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None))
                {
                    if (idleResponses == null)
                        idleResponses = Directory.EnumerateFiles(directory, "*.response.json").GetEnumerator();
                    var budget = System.Diagnostics.Stopwatch.StartNew();
                    for (int i = 0; i < 8 && budget.ElapsedMilliseconds < 5; i++)
                    {
                        if (!idleResponses.MoveNext())
                        {
                            idleResponses.Dispose();
                            idleResponses = null;
                            nextSweepTime = now + 15;
                            break;
                        }
                        RetireResponse(idleResponses.Current);
                    }
                }
            }
            catch (IOException) { /* A reader or another maintenance pass holds the files. */ }
            catch (UnauthorizedAccessException) { nextSweepTime = now + 15; }
        }

        private static void RetireResponse(string path)
        {
            if (!IsSafeArtifactPath(path)) return;
            var file = new FileInfo(path);
            if (!file.Exists || file.LastWriteTimeUtc > DateTime.UtcNow.AddMinutes(-1)) return;
            ResponseEnvelope response;
            try { response = JsonUtility.FromJson<ResponseEnvelope>(File.ReadAllText(path)); }
            catch (ArgumentException) { return; }
            if (response == null || !response.transient || response.request == null || response.schemaVersion != SchemaVersion) return;
            string id = response.request.requestId;
            if (string.IsNullOrEmpty(id) || file.Name != id + ".response.json") return;
            if (response.request.operation != "editorStatus" && file.LastWriteTimeUtc > DateTime.UtcNow.AddSeconds(-LiveResultLifetimeSeconds)) return;

            // Hits never own their outputs. Only an original response may retire
            // its own generated siblings, even if the project directory moved.
            var ownedPaths = new List<string> { path };
            if (string.IsNullOrEmpty(response.sharedFromRequestId))
            {
                foreach (string output in response.outputPaths ?? new string[0])
                {
                    string name = Path.GetFileName(output);
                    if (string.IsNullOrEmpty(name) || !name.StartsWith(id + ".", StringComparison.Ordinal)
                        || !IsGeneratedResult(name)) return;
                    string owned = Path.Combine(GetResultsDirectory(), name);
                    if (!IsSafeArtifactPath(owned)) return;
                    if (File.Exists(owned)) ownedPaths.Add(owned);
                }
            }
            // Claim all siblings before deleting any. An open reader defers the
            // entire group to a later sweep, including multi-file scene indexes.
            var handles = new List<FileStream>();
            try
            {
                foreach (string owned in ownedPaths)
                    handles.Add(new FileStream(owned, FileMode.Open, FileAccess.Read, FileShare.Delete));
                for (int i = ownedPaths.Count - 1; i >= 0; i--) File.Delete(ownedPaths[i]);
            }
            finally { foreach (FileStream handle in handles) handle.Dispose(); }
        }

        // Only explicit history maintenance pays for reconciliation. Rebuild from
        // local responses, never from stale absolute paths or unowned result files.
        private static List<ArtifactEntry> ReadHistory()
        {
            var entries = new List<ArtifactEntry>();
            foreach (string path in Directory.EnumerateFiles(GetResponsesDirectory(), "*.response.json"))
            {
                if (!IsSafeArtifactPath(path)) continue;
                ResponseEnvelope response;
                try { response = JsonUtility.FromJson<ResponseEnvelope>(File.ReadAllText(path)); }
                catch (ArgumentException) { continue; }
                if (response == null || response.schemaVersion != SchemaVersion || response.request == null
                    || Path.GetFileName(path) != response.request.requestId + ".response.json") continue;

                var outputs = new List<string>();
                foreach (string output in response.outputPaths ?? new string[0])
                {
                    string name = Path.GetFileName(output);
                    if (string.IsNullOrEmpty(name) || !IsGeneratedResult(name)) continue;
                    outputs.Add(Path.Combine(GetResultsDirectory(), name));
                }
                entries.Add(new ArtifactEntry {
                    responsePath = path, outputPaths = outputs.ToArray(),
                    completedAtUtc = response.completedAtUtc,
                    readerGrace = File.GetLastWriteTimeUtc(path) >= DateTime.UtcNow.AddSeconds(-LiveResultLifetimeSeconds)
                });
            }
            return entries;
        }

        private static bool IsGeneratedResult(string name)
        {
            return Regex.IsMatch(name, @"^[\p{L}\p{Nd}_-]+\.(editor-status|refresh-assets|scene-objects|scene-components|assets|object-details|batch-object-details|scene-wiring-summary|find-objects|asset-details|prefab-objects|prefab-details|descendant-components|scene-comparison|object-comparison|references|artifact-maintenance)\.jsonl?$");
        }

        private static void MaintainArtifacts(OperationContext context)
        {
            ArtifactMaintenance options = context.request.maintenance ?? new ArtifactMaintenance();
            if (!options.prune) throw new AgentRequestException("prune_not_requested", "maintainArtifacts deletes nothing unless maintenance.prune is true.");
            int days = options.retentionDays > 0 ? options.retentionDays : DefaultRetentionDays;
            int maxGroups = options.maxRequestGroups > 0 ? options.maxRequestGroups : DefaultRetainedRequestGroups;
            DateTime cutoff = DateTime.UtcNow.AddDays(-days);
            var ordered = ReadHistory().OrderByDescending(item => item.completedAtUtc, StringComparer.Ordinal).ToList();
            var retain = ordered.Where(item => ParseUtc(item.completedAtUtc) >= cutoff).Take(maxGroups)
                .Union(ordered.Where(item => item.readerGrace)).ToList();
            var remove = ordered.Except(retain).ToList();
            var retainedPaths = new HashSet<string>(retain.SelectMany(item => (item.outputPaths ?? new string[0]).Concat(new[] { item.responsePath ?? string.Empty })), FilePathComparer);
            var candidates = remove.SelectMany(item => (item.outputPaths ?? new string[0]).Concat(new[] { item.responsePath ?? string.Empty })).Where(item => !string.IsNullOrEmpty(item) && !retainedPaths.Contains(item) && IsSafeArtifactPath(item)).Distinct(FilePathComparer).ToList();
            if (!options.dryRun)
            {
                foreach (string path in candidates.Distinct(FilePathComparer)) if (IsSafeArtifactPath(path) && File.Exists(path)) File.Delete(path);
            }
            var result = new ArtifactMaintenanceResult { schemaVersion = SchemaVersion, dryRun = options.dryRun, retentionDays = days, maxRequestGroups = maxGroups, retainedGroups = retain.Count, removedGroups = remove.Count, candidatePaths = candidates.Distinct(FilePathComparer).OrderBy(item => item, FilePathComparer).ToArray() };
            string resultPath = RegisterResult(context, "artifact-maintenance.json"); AtomicWriteJson(resultPath, result, true);
            context.response.counts.scanned = ordered.Count; context.response.counts.matched = remove.Count; context.response.counts.returned = result.candidatePaths.Length;
        }

        private static DateTime ParseUtc(string value) { DateTime parsed; return DateTime.TryParse(value, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal, out parsed) ? parsed.ToUniversalTime() : DateTime.MinValue; }

        private static StringComparison FilePathComparison { get { return Application.platform == RuntimePlatform.WindowsEditor ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal; } }
        private static StringComparer FilePathComparer { get { return Application.platform == RuntimePlatform.WindowsEditor ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal; } }

        private static bool IsSafeArtifactPath(string path)
        {
            if (string.IsNullOrEmpty(path) || !Path.IsPathRooted(path)) return false;
            try
            {
                string full = Path.GetFullPath(path);
                string context = Path.GetFullPath(GetContextDirectory()).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
                string[] allowed = { Path.GetFullPath(GetRequestsDirectory()), Path.GetFullPath(GetResponsesDirectory()), Path.GetFullPath(GetResultsDirectory()) };
                if (!allowed.Any(root => full.StartsWith(root.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar, FilePathComparison))) return false;
                string current = context.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) return false;
                foreach (string part in full.Substring(current.Length).TrimStart(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).Split(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar))
                {
                    current = Path.Combine(current, part);
                    if ((Directory.Exists(current) || File.Exists(current)) && (File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) return false;
                }
                return true;
            }
            catch { return false; }
        }

        private sealed class ArtifactEntry
        {
            public string responsePath;
            public string[] outputPaths;
            public string completedAtUtc;
            public bool readerGrace;
        }
        [Serializable] private sealed class ArtifactMaintenanceResult { public string schemaVersion; public bool dryRun; public int retentionDays; public int maxRequestGroups; public int retainedGroups; public int removedGroups; public string[] candidatePaths; }
    }
}
#endif
