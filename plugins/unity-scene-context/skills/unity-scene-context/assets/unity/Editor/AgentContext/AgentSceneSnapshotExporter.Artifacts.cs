#if UNITY_EDITOR
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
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
            DateTime deadline = DateTime.UtcNow.AddSeconds(15);
            Exception last = null;
            while (DateTime.UtcNow < deadline)
            {
                try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
                catch (IOException exception) { last = exception; Thread.Sleep(50); }
            }
            throw new AgentRequestException("artifact_lock_timeout", "Timed out waiting for the exclusive AgentContext artifact lock: " + (last == null ? path : last.Message));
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

        private static IEnumerable<ContentIdentity> CollectContentIdentities(RequestEnvelope request)
        {
            var paths = new HashSet<string>(FilePathComparer);
            RequestQuery query = request == null ? null : request.query;
            bool usesActiveScene = request != null && (request.operation == "sceneIndex" || request.operation == "findObjects" || request.operation == "objectDetails" || request.operation == "referenceSearch" || request.operation == "compareObjects" || (request.operation == "descendantComponents" && (request.query == null || string.IsNullOrEmpty(request.query.assetPath))));
            if (query != null)
            {
                AddIdentityPath(paths, query.scenePath); AddIdentityPath(paths, query.assetPath); AddIdentityPath(paths, query.targetAssetPath);
                AddIdentityPath(paths, query.leftScenePath); AddIdentityPath(paths, query.rightScenePath);
                if (query.assetRoots != null) foreach (string path in query.assetRoots) AddIdentityPath(paths, path);
                if (query.left != null) { AddIdentityPath(paths, query.left.scenePath); AddIdentityPath(paths, query.left.assetPath); }
                if (query.right != null) { AddIdentityPath(paths, query.right.scenePath); AddIdentityPath(paths, query.right.assetPath); }
            }
            if (request != null && request.operation == "assetIndex" && paths.Count == 0) AddIdentityPath(paths, "Assets");
            if (paths.Count == 0 && usesActiveScene)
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
            string[] targetSpecs = (q.targets ?? new ObjectTarget[0]).Select(CanonicalObjectTarget).OrderBy(item => item, StringComparer.Ordinal).ToArray();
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

        private static bool TryReuseArtifact(OperationContext context)
        {
            if (context.request.operation == "editorStatus" || context.request.operation == "refreshAssets" || context.request.operation == "maintainArtifacts") return false;
            ArtifactManifest manifest = ReadManifest();
            ArtifactEntry match = (manifest.entries ?? new ArtifactEntry[0]).Where(item => item.status == "completed" && item.success && item.editorSessionId == EditorSessionId && item.fingerprint == context.response.requestFingerprint && (item.outputPaths ?? new string[0]).All(File.Exists)).OrderByDescending(item => item.completedAtUtc, StringComparer.Ordinal).FirstOrDefault();
            if (match == null) return false;
            context.response.success = true;
            context.response.provenance = "cached";
            context.response.sharedFromRequestId = match.requestId;
            context.completedProjections.AddRange(match.completedProjections ?? context.response.requestedProjections);
            context.partialProjections.AddRange(match.partialProjections ?? new string[0]);
            context.outputPaths.AddRange(match.outputPaths ?? new string[0]);
            context.response.counts = match.counts ?? new CountInfo();
            foreach (string warning in match.warnings ?? new string[0]) context.Warn(warning);
            return true;
        }

        private static void RecordActiveArtifact(OperationContext context, string responsePath)
        {
            ArtifactManifest manifest = ReadManifest();
            var entries = (manifest.entries ?? new ArtifactEntry[0]).Where(item => item.requestId != context.request.requestId).ToList();
            ArtifactEntry previous = entries.Where(item => item.fingerprint == context.response.requestFingerprint && item.status == "completed").OrderByDescending(item => item.completedAtUtc, StringComparer.Ordinal).FirstOrDefault();
            entries.Add(new ArtifactEntry { requestId = context.request.requestId, operation = context.request.operation, fingerprint = context.response.requestFingerprint, projectIdentity = context.response.projectIdentity, contentIdentities = context.response.contentIdentities, editorSessionId = EditorSessionId, requestedAtUtc = context.response.requestedAtUtc, startedAtUtc = context.response.startedAtUtc, responsePath = responsePath, status = "active", supersedesRequestId = previous == null ? string.Empty : previous.requestId, outputPaths = new string[0], outputs = new OutputInfo[0], warnings = new string[0] });
            manifest.schemaVersion = SchemaVersion; manifest.exporterVersion = ExporterVersion; manifest.updatedAtUtc = DateTime.UtcNow.ToString("o"); manifest.entries = entries.ToArray();
            AtomicWriteJson(GetManifestPath(), manifest, true);
        }

        private static void UpdateArtifactManifest(OperationContext context, string responsePath)
        {
            ArtifactManifest manifest = ReadManifest();
            var entries = (manifest.entries ?? new ArtifactEntry[0]).Where(item => item.requestId != context.request.requestId).ToList();
            ArtifactEntry prior = entries.Where(item => item.fingerprint == context.response.requestFingerprint && item.status == "completed").OrderByDescending(item => item.completedAtUtc, StringComparer.Ordinal).FirstOrDefault();
            entries.Add(new ArtifactEntry
            {
                requestId = context.request.requestId, operation = context.request.operation, fingerprint = context.response.requestFingerprint, projectIdentity = context.response.projectIdentity,
                contentIdentities = context.response.contentIdentities, editorSessionId = EditorSessionId, requestedAtUtc = context.response.requestedAtUtc, startedAtUtc = context.response.startedAtUtc,
                completedAtUtc = context.response.completedAtUtc, responsePath = responsePath, outputPaths = context.response.outputPaths, outputs = context.response.outputs, success = context.response.success,
                status = context.response.success ? "completed" : "failed", provenance = context.response.provenance, sharedFromRequestId = context.response.sharedFromRequestId,
                supersedesRequestId = prior == null ? string.Empty : prior.requestId, responseByteSize = File.Exists(responsePath) ? new FileInfo(responsePath).Length : 0L, counts = context.response.counts, warnings = context.response.warnings,
                completedProjections = context.response.completedProjections, partialProjections = context.response.partialProjections
            });
            foreach (ArtifactEntry entry in entries)
            {
                entry.sharedResultFingerprint = entry.fingerprint;
                entry.sharedResultRefCount = entries.Count(item => item.success && SameOutputPaths(item.outputPaths, entry.outputPaths));
            }
            manifest.schemaVersion = SchemaVersion; manifest.exporterVersion = ExporterVersion; manifest.updatedAtUtc = DateTime.UtcNow.ToString("o"); manifest.entries = entries.OrderBy(item => item.requestedAtUtc, StringComparer.Ordinal).ToArray();
            AtomicWriteJson(GetManifestPath(), manifest, true);
        }

        private static bool SameOutputPaths(string[] left, string[] right)
        {
            left = left ?? new string[0]; right = right ?? new string[0];
            return left.Length > 0 && left.Length == right.Length && left.OrderBy(item => item, FilePathComparer).SequenceEqual(right.OrderBy(item => item, FilePathComparer), FilePathComparer);
        }

        private static ArtifactManifest ReadManifest()
        {
            string path = GetManifestPath();
            if (!File.Exists(path)) return ReconcileArtifactManifest(new ArtifactManifest { entries = new ArtifactEntry[0] });
            ArtifactManifest manifest;
            try { manifest = JsonUtility.FromJson<ArtifactManifest>(File.ReadAllText(path)) ?? new ArtifactManifest { entries = new ArtifactEntry[0] }; }
            catch { manifest = new ArtifactManifest { entries = new ArtifactEntry[0] }; }
            return ReconcileArtifactManifest(manifest);
        }

        private static ArtifactManifest ReconcileArtifactManifest(ArtifactManifest manifest)
        {
            var entries = (manifest.entries ?? new ArtifactEntry[0]).ToList();
            var knownResponses = new HashSet<string>(entries.Select(item => item.responsePath ?? string.Empty), FilePathComparer);
            if (Directory.Exists(GetResponsesDirectory()))
            {
                foreach (string responsePath in Directory.GetFiles(GetResponsesDirectory(), "*.response.json"))
                {
                    if (knownResponses.Contains(responsePath)) continue;
                    try
                    {
                        ResponseEnvelope response = JsonUtility.FromJson<ResponseEnvelope>(File.ReadAllText(responsePath));
                        if (response == null) continue;
                        entries.Add(new ArtifactEntry { requestId = response.request == null ? Path.GetFileNameWithoutExtension(responsePath) : response.request.requestId, operation = response.request == null ? "unknown" : response.request.operation, fingerprint = response.requestFingerprint, projectIdentity = response.projectIdentity, contentIdentities = response.contentIdentities, editorSessionId = response.editorSessionId, requestedAtUtc = response.requestedAtUtc, startedAtUtc = response.startedAtUtc, completedAtUtc = response.completedAtUtc, responsePath = responsePath, outputPaths = response.outputPaths, outputs = response.outputs, success = response.success, status = response.success ? "completed" : "failed", provenance = response.provenance, sharedFromRequestId = response.sharedFromRequestId, completedProjections = response.completedProjections, partialProjections = response.partialProjections });
                    }
                    catch { }
                }
            }
            var knownOutputs = new HashSet<string>(entries.SelectMany(item => item.outputPaths ?? new string[0]), FilePathComparer);
            if (Directory.Exists(GetResultsDirectory()))
            {
                foreach (string outputPath in Directory.GetFiles(GetResultsDirectory()))
                {
                    if (knownOutputs.Contains(outputPath) || outputPath.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase)) continue;
                    entries.Add(new ArtifactEntry { requestId = "orphan-" + Sha256(outputPath).Substring(0, 16), operation = "unknown", requestedAtUtc = File.GetCreationTimeUtc(outputPath).ToString("o"), completedAtUtc = File.GetLastWriteTimeUtc(outputPath).ToString("o"), outputPaths = new[] { outputPath }, outputs = CreateOutputMetadata(new[] { outputPath }), status = "orphan", success = false });
                }
            }
            manifest.entries = entries.ToArray();
            return manifest;
        }

        private static string GetManifestPath() { return Path.Combine(GetContextDirectory(), "artifact-manifest.json"); }

        private static void MaintainArtifacts(OperationContext context)
        {
            ArtifactMaintenance options = context.request.maintenance ?? new ArtifactMaintenance();
            if (!options.prune) throw new AgentRequestException("prune_not_requested", "maintainArtifacts deletes nothing unless maintenance.prune is true.");
            int days = options.retentionDays > 0 ? options.retentionDays : DefaultRetentionDays;
            int maxGroups = options.maxRequestGroups > 0 ? options.maxRequestGroups : DefaultRetainedRequestGroups;
            ArtifactManifest manifest = ReadManifest();
            DateTime cutoff = DateTime.UtcNow.AddDays(-days);
            var ordered = (manifest.entries ?? new ArtifactEntry[0]).OrderByDescending(item => item.completedAtUtc, StringComparer.Ordinal).ToList();
            foreach (ArtifactEntry entry in ordered.Where(item => item.status == "active" && ParseUtc(item.startedAtUtc) < cutoff)) entry.status = "abandoned";
            var active = ordered.Where(item => item.status == "active").ToList();
            var retain = active.Concat(ordered.Where(item => item.status != "active" && ParseUtc(item.completedAtUtc) >= cutoff).Take(maxGroups)).Distinct().ToList();
            var remove = ordered.Except(retain).Where(item => item.status != "active").ToList();
            var retainedPaths = new HashSet<string>(retain.SelectMany(item => (item.outputPaths ?? new string[0]).Concat(new[] { item.responsePath ?? string.Empty })), FilePathComparer);
            var candidates = remove.SelectMany(item => (item.outputPaths ?? new string[0]).Concat(new[] { item.responsePath ?? string.Empty })).Where(item => !string.IsNullOrEmpty(item) && !retainedPaths.Contains(item) && IsSafeArtifactPath(item)).Distinct(FilePathComparer).ToList();
            foreach (string directory in new[] { GetRequestsDirectory(), GetResponsesDirectory(), GetResultsDirectory() })
            {
                if (!Directory.Exists(directory)) continue;
                candidates.AddRange(Directory.GetFiles(directory, "*.tmp").Where(path => File.GetLastWriteTimeUtc(path) < cutoff && IsSafeArtifactPath(path)));
            }
            if (Directory.Exists(GetRequestsDirectory())) candidates.AddRange(Directory.GetFiles(GetRequestsDirectory(), "*.request.json").Where(path => File.GetCreationTimeUtc(path) < cutoff && IsSafeArtifactPath(path)));
            if (!options.dryRun)
            {
                foreach (string path in candidates.Distinct(FilePathComparer)) if (IsSafeArtifactPath(path) && File.Exists(path)) File.Delete(path);
                manifest.entries = retain.ToArray(); manifest.updatedAtUtc = DateTime.UtcNow.ToString("o"); AtomicWriteJson(GetManifestPath(), manifest, true);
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
                foreach (string part in full.Substring(current.Length).TrimStart(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).Split(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar))
                {
                    current = Path.Combine(current, part);
                    if ((Directory.Exists(current) || File.Exists(current)) && (File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) return false;
                }
                return true;
            }
            catch { return false; }
        }

        [Serializable] private sealed class ArtifactManifest { public string schemaVersion; public string exporterVersion; public string updatedAtUtc; public ArtifactEntry[] entries; }
        [Serializable] private sealed class ArtifactEntry { public string requestId; public string operation; public string fingerprint; public string projectIdentity; public ContentIdentity[] contentIdentities; public string editorSessionId; public string requestedAtUtc; public string startedAtUtc; public string completedAtUtc; public string responsePath; public long responseByteSize; public string[] outputPaths; public OutputInfo[] outputs; public CountInfo counts; public string[] warnings; public bool success; public string status; public string provenance; public string sharedFromRequestId; public string supersedesRequestId; public string sharedResultFingerprint; public int sharedResultRefCount; public string[] completedProjections; public string[] partialProjections; }
        [Serializable] private sealed class ArtifactMaintenanceResult { public string schemaVersion; public bool dryRun; public int retentionDays; public int maxRequestGroups; public int retainedGroups; public int removedGroups; public string[] candidatePaths; }
    }
}
#endif
