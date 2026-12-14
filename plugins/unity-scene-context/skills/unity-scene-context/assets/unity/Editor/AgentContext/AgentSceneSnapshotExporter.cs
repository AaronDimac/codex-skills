#if UNITY_EDITOR
#pragma warning disable 0649 // JsonUtility populates request DTO fields through reflection.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using UnityEditor;
using UnityEditor.Compilation;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.SceneManagement;
using Object = UnityEngine.Object;

namespace AgentContext.Editor
{
    [InitializeOnLoad]
    public static partial class AgentSceneSnapshotExporter
    {
        private const string SchemaVersion = "3.0";
        private const string ExporterVersion = "3.5.1";
        private const int DefaultMaxResults = 5000;
        private const int DefaultMaxSerializedNodes = 2000;
        private const int DefaultMaxNestingDepth = 8;
        private const int DefaultMaxArrayElements = 24;
        private const int DefaultMaxStringLength = 500;
        private const int DefaultMaxWarnings = 50;

        private static readonly string EditorSessionId = Guid.NewGuid().ToString("N");
        private static double nextRequestPollTime;
        private static bool isProcessingRequest;

        private static double nextHealthWriteTime;
        private static double nextWarningTime;
        private static readonly string ReadyAtUtc = DateTime.UtcNow.ToString("o");

        // InitializeOnLoad also runs in asset import workers sharing this project.
        // Reflection preserves compilation on older Editors without this API.
        private static readonly bool IsImportWorker = DetectImportWorker();

        private static bool DetectImportWorker()
        {
            var method = typeof(AssetDatabase).GetMethod("IsAssetImportWorkerProcess", System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Static);
            return method != null && (bool)method.Invoke(null, null);
        }

        static AgentSceneSnapshotExporter()
        {
            if (IsImportWorker) return;
            EditorApplication.quitting += WithdrawReadiness;
            EditorApplication.projectChanged += LiveResults.Clear;
            EditorApplication.hierarchyChanged += LiveResults.Clear;
            EditorApplication.playModeStateChanged += _ => LiveResults.Clear();
            Undo.undoRedoPerformed += LiveResults.Clear;
            AttachWatcher();
            RefreshBridgeHealth();
        }

        private static void WithdrawReadiness()
        {
            EditorApplication.update -= WatchForAgentContextRequests;
            string path = Path.Combine(GetContextDirectory(), "exporter-ready.json");
            try
            {
                if (!File.Exists(path)) return;
                var current = JsonUtility.FromJson<ExporterReadyInfo>(File.ReadAllText(path));
                if (current != null && current.editorSessionId == EditorSessionId) File.Delete(path);
            }
            catch (Exception exception) { WarnBridgeFailure(exception); }
        }

        private static void AttachWatcher()
        {
            if (IsImportWorker) return;
            EditorApplication.update -= WatchForAgentContextRequests;
            EditorApplication.update += WatchForAgentContextRequests;
        }

        [MenuItem("Tools/Agent Context v3/Repair Bridge")]
        public static void RepairBridgeFromMenu()
        {
            if (IsImportWorker) return;
            // Never clear an in-flight request or save authored content.
            AttachWatcher();
            nextRequestPollTime = 0;
            nextHealthWriteTime = 0;
            RefreshBridgeHealth();
            UnityEngine.Debug.Log("Agent Context bridge polling reattached; inspect exporter-ready.json for readiness.");
        }

        private static void WarnBridgeFailure(Exception exception)
        {
            if (EditorApplication.timeSinceStartup < nextWarningTime) return;
            nextWarningTime = EditorApplication.timeSinceStartup + 30d;
            UnityEngine.Debug.LogWarning("Agent Context bridge failure (will retry): " + exception);
        }

        private static void RefreshBridgeHealth(bool force = false)
        {
            if (IsImportWorker) return;
            if (!force && EditorApplication.timeSinceStartup < nextHealthWriteTime) return;
            nextHealthWriteTime = EditorApplication.timeSinceStartup + 5d;
            try { WriteExporterReadyStatus(); }
            catch (Exception exception) { WarnBridgeFailure(exception); }
        }

        [MenuItem("Tools/Agent Context v3/Export Editor Status")]
        public static void ExportEditorStatusFromMenu()
        {
            RequestEnvelope request = CreateMenuRequest("editorStatus");
            ProcessEnvelope(request, "<menu>");
        }

        [MenuItem("Tools/Agent Context v3/Export Active Scene Index")]
        public static void ExportActiveSceneIndexFromMenu()
        {
            RequestEnvelope request = CreateMenuRequest("sceneIndex");
            ProcessEnvelope(request, "<menu>");
        }

        public static void ProcessRequestForAgent()
        {
            string requestPath = GetCommandLineValue("-agentRequestPath");
            if (string.IsNullOrEmpty(requestPath))
            {
                throw new InvalidOperationException("Set -agentRequestPath to a schema-3 .request.json file.");
            }

            RequestEnvelope request = ReadAndValidateRequest(requestPath);
            ProcessEnvelope(request, requestPath);
        }

        private static RequestEnvelope CreateMenuRequest(string operation)
        {
            return new RequestEnvelope
            {
                schemaVersion = SchemaVersion,
                requestId = "menu-" + DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture),
                operation = operation,
                query = new RequestQuery(),
                limits = new RequestLimits()
            };
        }

        private static void WatchForAgentContextRequests()
        {
            RefreshBridgeHealth();
            try { PollAgentContextRequests(); }
            catch (Exception exception) { WarnBridgeFailure(exception); }
        }

        private static void PollAgentContextRequests()
        {
            if (IsImportWorker) return;
            if (isProcessingRequest || EditorApplication.timeSinceStartup < nextRequestPollTime)
            {
                return;
            }

            nextRequestPollTime = EditorApplication.timeSinceStartup + 0.5d;
            if (EditorApplication.isCompiling || EditorApplication.isUpdating)
            {
                return;
            }

            string directory = GetRequestsDirectory();
            if (!Directory.Exists(directory))
            {
                return;
            }

            string requestPath = Directory.GetFiles(directory, "*.request.json")
                .Where(path => !Path.GetFileName(path).StartsWith(".", StringComparison.Ordinal)
                    && path.IndexOf(".tmp", StringComparison.OrdinalIgnoreCase) < 0)
                .OrderBy(path => File.GetCreationTimeUtc(path))
                .FirstOrDefault();
            if (string.IsNullOrEmpty(requestPath))
            {
                RetireIdleArtifacts();
                return;
            }

            isProcessingRequest = true;
            RequestEnvelope request = null;
            try
            {
                RefreshBridgeHealth(true);
                request = ReadAndValidateRequest(requestPath);
                ProcessEnvelope(request, requestPath);
            }
            catch (Exception exception)
            {
                WriteRequestFailure(requestPath, request, exception);
            }
            finally
            {
                TryDeleteRequest(requestPath);
                isProcessingRequest = false;
                RefreshBridgeHealth(true);
            }
        }

        private static RequestEnvelope ReadAndValidateRequest(string requestPath)
        {
            if (!IsSafeArtifactPath(requestPath))
            {
                throw new AgentRequestException("unsafe_request_path", "Request paths must remain under Library/AgentContext/Requests.");
            }
            string json = File.ReadAllText(requestPath);
            if (string.IsNullOrWhiteSpace(json))
            {
                throw new AgentRequestException("malformed_request", "The request file is empty.");
            }

            RequestEnvelope request;
            try
            {
                request = JsonUtility.FromJson<RequestEnvelope>(json);
            }
            catch (Exception exception)
            {
                throw new AgentRequestException("malformed_request", "Invalid JSON: " + exception.Message);
            }

            if (request == null || request.schemaVersion != SchemaVersion)
            {
                throw new AgentRequestException("unsupported_schema", "schemaVersion must be " + SchemaVersion + ". Reinstall the exporter with install-project.ps1 -Force.");
            }

            ValidateRequestId(request.requestId);
            string fileRequestId = Path.GetFileName(requestPath);
            const string suffix = ".request.json";
            if (fileRequestId.EndsWith(suffix, StringComparison.OrdinalIgnoreCase))
            {
                fileRequestId = fileRequestId.Substring(0, fileRequestId.Length - suffix.Length);
            }

            if (!string.Equals(fileRequestId, request.requestId, StringComparison.Ordinal))
            {
                throw new AgentRequestException("request_id_mismatch", "The filename request ID must match requestId.");
            }

            if (string.IsNullOrWhiteSpace(request.operation))
            {
                throw new AgentRequestException("missing_operation", "operation is required.");
            }

            request.query = request.query ?? new RequestQuery();
            request.limits = request.limits ?? new RequestLimits();
            ValidateQueryOptions(request.operation, request.query);
            return request;
        }

        private static void ValidateQueryOptions(string operation, RequestQuery query)
        {
            if (query.include != null)
            {
                string[] allowed = { "hierarchy", "transform", "components", "components.type", "physics", "components.collider", "events", "events:summary", "eventSummary", "unityEvents:summary", "components.unityEvents", "references", "references:summary", "keyReferences", "components.references", "rendering", "components.rendering", "serializedFields", "components.serializedFields", "prefabOverrides", "identity", "activeState", "all" };
                string invalid = query.include.FirstOrDefault(value => string.IsNullOrWhiteSpace(value) || (!allowed.Any(item => string.Equals(item, value, StringComparison.OrdinalIgnoreCase)) && !AgentContextProjectionRegistry.Registrations.Any(item => string.Equals(item.Name, value, StringComparison.OrdinalIgnoreCase))));
                if (!string.IsNullOrEmpty(invalid))
                {
                    throw new AgentRequestException("invalid_projection", "Unsupported include projection: " + invalid);
                }

                if (string.Equals(operation, "findObjects", StringComparison.OrdinalIgnoreCase))
                {
                    throw new AgentRequestException("invalid_find_projection", "findObjects returns identity-only records; omit include and use objectDetails or batchObjectDetails for projections.");
                }
            }

            if (string.Equals(operation, "batchObjectDetails", StringComparison.OrdinalIgnoreCase) && (query.targets == null || query.targets.Length == 0))
            {
                throw new AgentRequestException("missing_batch_targets", "batchObjectDetails requires a non-empty targets array.");
            }

            if (string.Equals(operation, "batchObjectDetails", StringComparison.OrdinalIgnoreCase) && query.targets != null && query.targets.Length > 256)
            {
                throw new AgentRequestException("batch_limit_exceeded", "batchObjectDetails accepts at most 256 targets per request; split the batch and reuse the same status token.");
            }

            if (string.Equals(operation, "sceneWiringSummary", StringComparison.OrdinalIgnoreCase) && (query.componentTypes == null || query.componentTypes.Length == 0))
            {
                throw new AgentRequestException("missing_component_types", "sceneWiringSummary requires componentTypes.");
            }

            if (string.Equals(operation, "compareScenes", StringComparison.OrdinalIgnoreCase))
            {
                if (string.IsNullOrWhiteSpace(query.leftScenePath) || string.IsNullOrWhiteSpace(query.rightScenePath))
                {
                    throw new AgentRequestException("missing_scene_paths", "compareScenes requires leftScenePath and rightScenePath.");
                }
                if (query.include == null || query.include.Length == 0)
                {
                    query.include = new[] { "all" };
                }
            }

            if (!string.IsNullOrWhiteSpace(query.componentScope)
                && !string.Equals(query.componentScope, "rootAndDescendants", StringComparison.OrdinalIgnoreCase)
                && !string.Equals(query.componentScope, "descendants", StringComparison.OrdinalIgnoreCase))
            {
                throw new AgentRequestException("invalid_component_scope", "componentScope must be rootAndDescendants or descendants.");
            }

            if (!string.IsNullOrWhiteSpace(query.componentMatchMode)
                && !string.Equals(query.componentMatchMode, "assignable", StringComparison.OrdinalIgnoreCase)
                && !string.Equals(query.componentMatchMode, "exact", StringComparison.OrdinalIgnoreCase))
            {
                throw new AgentRequestException("invalid_component_match_mode", "componentMatchMode must be assignable or exact.");
            }

            if (!string.IsNullOrWhiteSpace(query.compareScope)
                && !string.Equals(query.compareScope, "target", StringComparison.OrdinalIgnoreCase)
                && !string.Equals(query.compareScope, "subtree", StringComparison.OrdinalIgnoreCase))
            {
                throw new AgentRequestException("invalid_compare_scope", "compareScope must be target or subtree.");
            }

            if (query.fieldPaths != null && query.fieldPaths.Length > 0
                && !IncludesProjection(query, "serializedFields") && !IncludesProjection(query, "references") && !IsCompleteProjection(query))
            {
                throw new AgentRequestException("invalid_field_paths", "fieldPaths requires serializedFields, references, or all in include.");
            }
        }

        private static void ValidateRequestId(string requestId)
        {
            if (string.IsNullOrWhiteSpace(requestId) || requestId.Length > 100)
            {
                throw new AgentRequestException("invalid_request_id", "requestId must contain 1-100 characters.");
            }

            foreach (char character in requestId)
            {
                bool valid = char.IsLetterOrDigit(character) || character == '-' || character == '_';
                if (!valid)
                {
                    throw new AgentRequestException("invalid_request_id", "requestId may contain only letters, digits, '-' and '_'.");
                }
            }
        }

        private static bool IsCoreProjectionName(string value)
        {
            string[] names = { "hierarchy", "transform", "components", "physics", "events", "references", "rendering", "serializedFields", "prefabOverrides", "all" };
            return names.Any(item => string.Equals(item, value, StringComparison.OrdinalIgnoreCase));
        }

        private static string[] GetCompletedProjectionNames(OperationContext context)
        {
            return context.response.requestedProjections.Where(item => IsCoreProjectionName(item) && !context.partialProjections.Contains(item, StringComparer.OrdinalIgnoreCase)).Concat(context.completedProjections).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray();
        }

        private static string[] GetPartialProjectionNames(OperationContext context)
        {
            return context.partialProjections.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray();
        }

        private static ProjectionWarning[] GetProjectionWarnings(OperationContext context)
        {
            return context.projectionWarnings.GroupBy(item => (item.projection ?? string.Empty) + "\n" + (item.message ?? string.Empty), StringComparer.OrdinalIgnoreCase).Select(group => group.First()).OrderBy(item => item.projection, StringComparer.OrdinalIgnoreCase).ThenBy(item => item.message, StringComparer.Ordinal).ToArray();
        }

        private static void ProcessEnvelope(RequestEnvelope request, string requestPath)
        {
            DateTime requestedAtUtc = GetFileTimestampOrNow(requestPath);
            DateTime startedAtUtc = DateTime.UtcNow;
            var context = new OperationContext(request, requestedAtUtc, startedAtUtc);
            string responsePath = Path.Combine(GetResponsesDirectory(), request.requestId + ".response.json");

            using (FileStream artifactLock = request.operation == "editorStatus" ? null : AcquireArtifactLock())
            try
            {
                PrepareArtifactIdentity(context);
                if (request.operation == "refreshAssets") LiveResults.Clear();
                if (!TryReuseArtifact(context))
                {
                    DispatchOperation(context);
                    context.response.success = true;
                    context.response.provenance = "live";
                }
            }
            catch (AgentRequestException exception)
            {
                context.response.success = false;
                context.response.error = new ErrorInfo
                {
                    code = exception.Code,
                    message = exception.Message,
                    candidates = exception.Candidates.ToArray()
                };
            }
            catch (Exception exception)
            {
                context.response.success = false;
                context.response.error = new ErrorInfo
                {
                    code = "export_failed",
                    message = exception.GetType().Name + ": " + exception.Message,
                    candidates = new CandidateInfo[0]
                };
                UnityEngine.Debug.LogError("Agent Context schema-3 request failed: " + exception);
            }
            finally
            {
                context.response.completedAtUtc = DateTime.UtcNow.ToString("o");
                foreach (string projection in context.response.requestedProjections.Where(IsCoreProjectionName))
                {
                    if (!context.partialProjections.Contains(projection, StringComparer.OrdinalIgnoreCase) && !context.completedProjections.Contains(projection, StringComparer.OrdinalIgnoreCase)) context.completedProjections.Add(projection);
                }
                context.response.completedProjections = context.completedProjections.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(item => item, StringComparer.OrdinalIgnoreCase).ToArray();
                context.response.partialProjections = GetPartialProjectionNames(context);
                context.response.projectionWarnings = GetProjectionWarnings(context);
                context.response.outputPaths = context.outputPaths.ToArray();
                context.response.outputs = CreateOutputMetadata(context.outputPaths);
                context.response.warnings = context.warnings.ToArray();
                context.response.transient = request.operation == "editorStatus" || !request.keepArtifacts;
                AtomicWriteJson(responsePath, context.response, false);
                RememberLiveResult(context.response);
            }
        }

        private static void DispatchOperation(OperationContext context)
        {
            switch (context.request.operation)
            {
                case "editorStatus":
                    ExportEditorStatus(context);
                    break;
                case "refreshAssets":
                    RefreshAssets(context);
                    break;
                case "sceneIndex":
                    RejectSceneIndexFilters(context.request.query);
                    WithRequestedScene(context.request.query.scenePath, scene => ExportSceneIndexes(context, scene));
                    break;
                case "findObjects":
                    WithRequestedScene(context.request.query.scenePath, scene => ExportFindObjects(context, scene));
                    break;
                case "assetIndex":
                    ExportAssetIndex(context);
                    break;
                case "objectDetails":
                    WithRequestedScene(context.request.query.scenePath, scene => ExportObjectDetails(context, scene));
                    break;
                case "batchObjectDetails":
                    WithRequestedScene(context.request.query.scenePath, scene => ExportBatchObjectDetails(context, scene));
                    break;
                case "assetDetails":
                    ExportAssetDetails(context);
                    break;
                case "prefabQuery":
                    ExportPrefabQuery(context);
                    break;
                case "prefabDetails":
                    ExportPrefabDetails(context);
                    break;
                case "referenceSearch":
                    WithRequestedScene(context.request.query.scenePath, scene => ExportReferenceSearch(context, scene));
                    break;
                case "compareObjects":
                    ExportObjectComparison(context);
                    break;
                case "compareScenes":
                    ExportSceneComparison(context);
                    break;
                case "descendantComponents":
                    ExportDescendantComponents(context);
                    break;
                case "sceneWiringSummary":
                    WithRequestedScene(context.request.query.scenePath, scene => ExportSceneWiringSummary(context, scene));
                    break;
                case "maintainArtifacts":
                    MaintainArtifacts(context);
                    break;
                default:
                    throw new AgentRequestException("unsupported_operation", "Unsupported operation: " + context.request.operation);
            }
        }

        private static void WithRequestedScene(string requestedPath, Action<Scene> action)
        {
            if (string.IsNullOrWhiteSpace(requestedPath))
            {
                Scene active = SceneManager.GetActiveScene();
                if (!active.IsValid() || !active.isLoaded)
                {
                    throw new AgentRequestException("scene_unavailable", "No valid active scene is loaded.");
                }

                action(active);
                return;
            }

            string scenePath = NormalizeAssetPath(requestedPath);
            if (!scenePath.StartsWith("Assets/", StringComparison.Ordinal) || !scenePath.EndsWith(".unity", StringComparison.OrdinalIgnoreCase))
            {
                throw new AgentRequestException("invalid_scene_path", "scenePath must be an Assets/... .unity path.");
            }

            Scene scene = SceneManager.GetSceneByPath(scenePath);
            bool loadedForRequest = false;
            if (!scene.IsValid() || !scene.isLoaded)
            {
                if (AssetDatabase.LoadAssetAtPath<SceneAsset>(scenePath) == null)
                {
                    throw new AgentRequestException("scene_not_found", "Could not find scene: " + scenePath);
                }

                scene = EditorSceneManager.OpenScene(scenePath, OpenSceneMode.Additive);
                loadedForRequest = true;
            }

            try
            {
                action(scene);
            }
            finally
            {
                if (loadedForRequest && scene.IsValid() && scene.isLoaded)
                {
                    EditorSceneManager.CloseScene(scene, true);
                }
            }
        }

        private static GameObject ResolveSceneObject(Scene scene, RequestQuery query, OperationContext context)
        {
            List<GameObject> objects = TraverseScene(scene).ToList();
            string sceneGuid = AssetDatabase.AssetPathToGUID(scene.path);
            GameObject match = ResolveObject(objects, query, sceneGuid);
            WarnIdentityDisagreement(context, objects, query, match, sceneGuid);
            return match;
        }

        private static void WarnIdentityDisagreement(OperationContext context, IList<GameObject> objects, RequestQuery query, GameObject selected, string containerGuid)
        {
            if (context == null || query == null || string.IsNullOrWhiteSpace(query.globalObjectId) || string.IsNullOrWhiteSpace(query.indexedPath)) return;
            string wanted = query.indexedPath.Trim('/');
            GameObject indexedMatch = objects.FirstOrDefault(item => string.Equals(GetSiblingIndexPath(item.transform), wanted, StringComparison.Ordinal));
            if (indexedMatch == null)
            {
                context.Warn("identity_disagreement: indexedPath did not resolve while globalObjectId resolved; globalObjectId was preferred. Rediscover the target with findObjects if the indexed path is needed.");
                return;
            }
            if (!ReferenceEquals(indexedMatch, selected))
            {
                context.Warn("identity_disagreement: globalObjectId and indexedPath identify different objects; globalObjectId was preferred. Rediscover the target with findObjects.");
            }
        }

        private static GameObject ResolveObject(IList<GameObject> objects, RequestQuery query, string containerGuid)
        {
            if (!string.IsNullOrWhiteSpace(query.globalObjectId))
            {
                GameObject match = objects.FirstOrDefault(item => string.Equals(GetStableId(item, containerGuid), query.globalObjectId, StringComparison.Ordinal));
                if (match == null)
                {
                    throw new AgentRequestException("object_not_found", "No object matches globalObjectId.");
                }

                return match;
            }

            if (!string.IsNullOrWhiteSpace(query.indexedPath))
            {
                string wanted = query.indexedPath.Trim('/');
                GameObject match = objects.FirstOrDefault(item => string.Equals(GetSiblingIndexPath(item.transform), wanted, StringComparison.Ordinal));
                if (match == null)
                {
                    throw new AgentRequestException("indexed_path_invalid", "No object matches indexedPath. Rediscover the target with findObjects and use its current globalObjectId or indexedPath.");
                }

                return match;
            }

            IEnumerable<GameObject> candidates = objects;
            if (!string.IsNullOrWhiteSpace(query.objectPath))
            {
                string wanted = NormalizeHierarchyPath(query.objectPath);
                candidates = candidates.Where(item => string.Equals(NormalizeHierarchyPath(GetHierarchyPath(item.transform)), wanted, StringComparison.OrdinalIgnoreCase));
            }
            else if (!string.IsNullOrWhiteSpace(query.objectName))
            {
                candidates = candidates.Where(item => string.Equals(item.name, query.objectName, StringComparison.OrdinalIgnoreCase));
            }
            else
            {
                throw new AgentRequestException("missing_object_identity", "Set globalObjectId, indexedPath, objectPath, or objectName.");
            }

            List<GameObject> matches = candidates.ToList();
            if (matches.Count == 0)
            {
                throw new AgentRequestException("object_not_found", "No object matches the requested identity.");
            }

            if (matches.Count > 1)
            {
                throw new AgentRequestException("ambiguous_object", "The object identity is ambiguous.", matches.Select(item => CreateCandidate(item, containerGuid)));
            }

            return matches[0];
        }

        private static CandidateInfo CreateCandidate(GameObject gameObject, string containerGuid)
        {
            return new CandidateInfo
            {
                globalObjectId = GetStableId(gameObject, containerGuid),
                hierarchyPath = GetHierarchyPath(gameObject.transform),
                indexedPath = GetSiblingIndexPath(gameObject.transform)
            };
        }

        private static IEnumerable<GameObject> TraverseScene(Scene scene)
        {
            foreach (GameObject root in scene.GetRootGameObjects())
            {
                foreach (GameObject item in TraverseHierarchy(root))
                {
                    yield return item;
                }
            }
        }

        private static IEnumerable<GameObject> TraverseHierarchy(GameObject root)
        {
            var stack = new Stack<GameObject>();
            stack.Push(root);
            while (stack.Count > 0)
            {
                GameObject current = stack.Pop();
                yield return current;
                for (int index = current.transform.childCount - 1; index >= 0; index--)
                {
                    stack.Push(current.transform.GetChild(index).gameObject);
                }
            }
        }

        private static string GetStableId(Object target, string containerGuid)
        {
            try
            {
                GlobalObjectId globalId = GlobalObjectId.GetGlobalObjectIdSlow(target);
                string value = globalId.ToString();
                if (!string.IsNullOrEmpty(value) && value.IndexOf("-0-0", StringComparison.Ordinal) < 0)
                {
                    return value;
                }
            }
            catch
            {
                // Prefab-content objects may not have a resolvable GlobalObjectId.
            }

            GameObject gameObject = target as GameObject;
            if (gameObject == null && target is Component component)
            {
                gameObject = component.gameObject;
            }

            return "fallback:" + (containerGuid ?? string.Empty) + ":" + (gameObject == null ? target.GetInstanceID().ToString(CultureInfo.InvariantCulture) : GetSiblingIndexPath(gameObject.transform));
        }

        private static string GetSiblingIndexPath(Transform transform)
        {
            var indices = new Stack<int>();
            Transform current = transform;
            while (current != null)
            {
                indices.Push(current.GetSiblingIndex());
                current = current.parent;
            }

            return string.Join("/", indices.Select(index => index.ToString(CultureInfo.InvariantCulture)).ToArray());
        }

        private static string GetHierarchyPath(Transform transform)
        {
            var names = new Stack<string>();
            Transform current = transform;
            while (current != null)
            {
                names.Push(current.name);
                current = current.parent;
            }

            return string.Join("/", names.ToArray());
        }

        private static string NormalizeHierarchyPath(string value)
        {
            return string.IsNullOrEmpty(value) ? string.Empty : value.Replace('\\', '/').Trim('/');
        }

        private static string NormalizeAssetPath(string value)
        {
            return string.IsNullOrEmpty(value) ? string.Empty : value.Replace('\\', '/').Trim();
        }

        private static bool IsAssetsPath(string value)
        {
            return string.Equals(value, "Assets", StringComparison.Ordinal)
                || value.StartsWith("Assets/", StringComparison.Ordinal);
        }

        private static string GetPrefabSourcePath(GameObject gameObject)
        {
            GameObject source = PrefabUtility.GetCorrespondingObjectFromSource(gameObject);
            return source == null ? string.Empty : AssetDatabase.GetAssetPath(source);
        }

        private static string[] GetComponentTypeNames(GameObject gameObject)
        {
            return gameObject.GetComponents<Component>()
                .Select(component => component == null ? "Missing Script" : component.GetType().FullName)
                .ToArray();
        }

        private static string GetScriptPath(Component component)
        {
            MonoBehaviour behaviour = component as MonoBehaviour;
            if (behaviour == null)
            {
                return string.Empty;
            }

            MonoScript script = MonoScript.FromMonoBehaviour(behaviour);
            return script == null ? string.Empty : AssetDatabase.GetAssetPath(script);
        }

        private static int GetMaxResults(RequestLimits limits)
        {
            return limits != null && limits.maxResults > 0 ? limits.maxResults : DefaultMaxResults;
        }

        private static void AtomicWriteJson(string path, object value, bool pretty)
        {
            string json = JsonUtility.ToJson(value, pretty);
            AtomicWriteText(path, json + Environment.NewLine);
        }

        private static void AtomicWriteJsonLines(string path, IEnumerable<object> values)
        {
            string content = string.Join(Environment.NewLine, values.Select(value => JsonUtility.ToJson(value, false)).ToArray()) + Environment.NewLine;
            AtomicWriteText(path, content);
        }

        private static OutputInfo[] CreateOutputMetadata(IEnumerable<string> paths)
        {
            return paths.Select(path =>
            {
                long bytes = File.Exists(path) ? new FileInfo(path).Length : 0L;
                int records = 0;
                if (bytes > 0)
                {
                    records = path.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)
                        ? File.ReadLines(path).Count(line => !string.IsNullOrWhiteSpace(line))
                        : 1;
                }

                return new OutputInfo
                {
                    path = path,
                    byteSize = bytes,
                    recordCount = records,
                    estimatedContextTokens = (int)Math.Min(int.MaxValue, Math.Max(0L, (bytes + 3L) / 4L))
                };
            }).ToArray();
        }

        private static void AtomicWriteText(string path, string content)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            string temporaryPath = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllText(temporaryPath, content);
            if (File.Exists(path))
            {
                try
                {
                    File.Replace(temporaryPath, path, null);
                }
                catch (IOException)
                {
                    ReplaceFileWithFallback(temporaryPath, path);
                }
                catch (PlatformNotSupportedException)
                {
                    ReplaceFileWithFallback(temporaryPath, path);
                }
            }
            else
            {
                File.Move(temporaryPath, path);
            }
        }

        private static void RejectSceneIndexFilters(RequestQuery query)
        {
            if (!string.IsNullOrWhiteSpace(query.objectName) || !string.IsNullOrWhiteSpace(query.pathContains) || (query.componentTypes != null && query.componentTypes.Length > 0))
            {
                throw new AgentRequestException("unsupported_scene_index_filter", "sceneIndex does not accept objectName, pathContains, or componentTypes; use findObjects.");
            }
        }

        private static void ReplaceFileWithFallback(string temporaryPath, string destinationPath)
        {
            File.Copy(temporaryPath, destinationPath, true);
            File.Delete(temporaryPath);
        }

        private static void WriteExporterReadyStatus()
        {
            AtomicWriteJson(Path.Combine(GetContextDirectory(), "exporter-ready.json"), new ExporterReadyInfo
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                readyAtUtc = ReadyAtUtc,
                heartbeatAtUtc = DateTime.UtcNow.ToString("o"),
                isCompiling = EditorApplication.isCompiling,
                isUpdating = EditorApplication.isUpdating,
                isPlaying = EditorApplication.isPlaying,
                isProcessingRequest = isProcessingRequest,
                editorSessionId = EditorSessionId,
                editorProcessId = Process.GetCurrentProcess().Id,
                projectPath = Directory.GetParent(Application.dataPath).FullName,
                unityVersion = Application.unityVersion,
                platform = Application.platform.ToString()
            }, false);
        }

        private static string RegisterResult(OperationContext context, string suffix)
        {
            string path = Path.Combine(GetResultsDirectory(), context.request.requestId + "." + suffix);
            context.outputPaths.Add(path);
            return path;
        }

        private static string GetContextDirectory()
        {
            return Path.Combine(Directory.GetParent(Application.dataPath).FullName, "Library", "AgentContext");
        }

        private static string GetRequestsDirectory()
        {
            return Path.Combine(GetContextDirectory(), "Requests");
        }

        private static string GetResponsesDirectory()
        {
            return Path.Combine(GetContextDirectory(), "Responses");
        }

        private static string GetResultsDirectory()
        {
            return Path.Combine(GetContextDirectory(), "Results");
        }

        private static string GetCommandLineValue(string key)
        {
            string[] arguments = Environment.GetCommandLineArgs();
            for (int index = 0; index < arguments.Length - 1; index++)
            {
                if (string.Equals(arguments[index], key, StringComparison.OrdinalIgnoreCase))
                {
                    return arguments[index + 1];
                }
            }

            return string.Empty;
        }

        private static DateTime GetFileTimestampOrNow(string path)
        {
            return File.Exists(path) ? File.GetCreationTimeUtc(path) : DateTime.UtcNow;
        }

        private static void TryDeleteRequest(string path)
        {
            try
            {
                if (IsSafeArtifactPath(path) && File.Exists(path))
                {
                    File.Delete(path);
                }
            }
            catch (Exception exception)
            {
                UnityEngine.Debug.LogWarning("Could not delete Agent Context request: " + exception.Message);
            }
        }

        private static void WriteRequestFailure(string requestPath, RequestEnvelope request, Exception exception)
        {
            string fileName = Path.GetFileName(requestPath);
            string requestId = fileName.EndsWith(".request.json", StringComparison.OrdinalIgnoreCase)
                ? fileName.Substring(0, fileName.Length - ".request.json".Length)
                : "malformed-" + DateTime.UtcNow.ToString("yyyyMMddHHmmss", CultureInfo.InvariantCulture);
            if (requestId.Any(character => !(char.IsLetterOrDigit(character) || character == '-' || character == '_')))
            {
                requestId = "malformed-" + DateTime.UtcNow.ToString("yyyyMMddHHmmss", CultureInfo.InvariantCulture);
            }

            AgentRequestException requestException = exception as AgentRequestException;
            var response = CreateBaseResponse(request ?? new RequestEnvelope { requestId = requestId }, GetFileTimestampOrNow(requestPath), DateTime.UtcNow);
            response.transient = true;
            response.success = false;
            response.completedAtUtc = DateTime.UtcNow.ToString("o");
            response.error = new ErrorInfo
            {
                code = requestException == null ? "malformed_request" : requestException.Code,
                message = exception.Message,
                candidates = requestException == null ? new CandidateInfo[0] : requestException.Candidates.ToArray()
            };
            AtomicWriteJson(Path.Combine(GetResponsesDirectory(), requestId + ".response.json"), response, false);
        }

        private static ResponseEnvelope CreateBaseResponse(RequestEnvelope request, DateTime requestedAtUtc, DateTime startedAtUtc)
        {
            Scene active = SceneManager.GetActiveScene();
            return new ResponseEnvelope
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                request = request,
                requestedAtUtc = requestedAtUtc.ToString("o"),
                startedAtUtc = startedAtUtc.ToString("o"),
                completedAtUtc = string.Empty,
                requestFingerprint = string.Empty,
                editorSessionId = EditorSessionId,
                editorProcessId = Process.GetCurrentProcess().Id,
                projectPath = Directory.GetParent(Application.dataPath).FullName,
                unityVersion = Application.unityVersion,
                activeScenePath = active.IsValid() ? active.path : string.Empty,
                activeSceneIsDirty = active.IsValid() && active.isDirty,
                provenance = string.Empty,
                fingerprintAlgorithm = "SHA256",
                fingerprintVersion = "2",
                projectIdentity = string.Empty,
                contentIdentities = new ContentIdentity[0],
                requestedProjections = GetRequestedProjectionNames(request == null ? null : request.query),
                completedProjections = new string[0],
                partialProjections = new string[0],
                projectionWarnings = new ProjectionWarning[0],
                sharedFromRequestId = string.Empty,
                success = false,
                error = null,
                outputPaths = new string[0],
                outputs = new OutputInfo[0],
                counts = new CountInfo(),
                warnings = new string[0]
            };
        }

        [Serializable]
        private sealed class ExporterReadyInfo
        {
            public string schemaVersion;
            public string exporterVersion;
            public string readyAtUtc;
            public string heartbeatAtUtc;
            public bool isCompiling;
            public bool isUpdating;
            public bool isPlaying;
            public bool isProcessingRequest;
            public string editorSessionId;
            public int editorProcessId;
            public string projectPath;
            public string unityVersion;
            public string platform;
        }

        [Serializable]
        private sealed class RequestEnvelope
        {
            public string schemaVersion;
            public string requestId;
            public string operation;
            public RequestQuery query;
            public RequestLimits limits;
            public ArtifactMaintenance maintenance;
            public bool keepArtifacts;
        }

        [Serializable] private sealed class ArtifactMaintenance { public bool prune; public bool dryRun; public int retentionDays; public int maxRequestGroups; }

        [Serializable]
        private sealed class RequestQuery
        {
            public string scenePath;
            public string assetPath;
            public string[] assetRoots;
            public string[] assetFilters;
            public string pathContains;
            public string typeContains;
            public string componentTypeContains;
            public string fieldPathContains;
            public string globalObjectId;
            public string indexedPath;
            public string objectPath;
            public string objectName;
            public string[] fieldPaths;
            public string rootGlobalObjectId;
            public string rootIndexedPath;
            public string rootPath;
            public string targetAssetPath;
            public string targetGlobalObjectId;
            public string[] include;
            public string[] componentTypes;
            public bool matchAll;
            public string componentScope;
            public string componentMatchMode;
            public string compareScope;
            public string leftScenePath;
            public string rightScenePath;
            public CompareTarget left;
            public CompareTarget right;
            public double absoluteTolerance;
            public double relativeTolerance;
            public ObjectTarget[] targets;
        }

        [Serializable]
        private sealed class ObjectTarget
        {
            public string globalObjectId;
            public string indexedPath;
            public string objectPath;
            public string objectName;
            public string[] componentTypes;
        }

        [Serializable]
        private sealed class CompareTarget
        {
            public string scenePath;
            public string assetPath;
            public string globalObjectId;
            public string indexedPath;
            public string objectPath;
            public string objectName;
            public string[] fieldPaths;
        }

        [Serializable]
        private sealed class RequestLimits
        {
            public int maxResults;
            public int maxSerializedNodes;
            public int maxNestingDepth;
            public int maxArrayElements;
            public int maxStringLength;
            public int maxHierarchyDepth;
        }

        [Serializable]
        private sealed class ResponseEnvelope
        {
            public string schemaVersion;
            public string exporterVersion;
            public RequestEnvelope request;
            public string requestedAtUtc;
            public string startedAtUtc;
            public string completedAtUtc;
            public string requestFingerprint;
            public string editorSessionId;
            public int editorProcessId;
            public string projectPath;
            public string unityVersion;
            public string activeScenePath;
            public bool activeSceneIsDirty;
            public string provenance;
            public string fingerprintAlgorithm;
            public string fingerprintVersion;
            public string projectIdentity;
            public ContentIdentity[] contentIdentities;
            public string[] requestedProjections;
            public string[] completedProjections;
            public string[] partialProjections;
            public ProjectionWarning[] projectionWarnings;
            public string sharedFromRequestId;
            public bool transient;
            public bool success;
            public ErrorInfo error;
            public string[] outputPaths;
            public OutputInfo[] outputs;
            public CountInfo counts;
            public string[] warnings;
        }

        [Serializable] private sealed class ContentIdentity { public string kind; public string path; public string identity; public bool live; public bool dirty; }
        [Serializable] private sealed class ProjectionWarning { public string projection; public string message; }

        [Serializable]
        private sealed class OutputInfo
        {
            public string path;
            public long byteSize;
            public int recordCount;
            public int estimatedContextTokens;
        }

        [Serializable]
        private sealed class ErrorInfo
        {
            public string code;
            public string message;
            public CandidateInfo[] candidates;
        }

        [Serializable]
        private sealed class CandidateInfo
        {
            public string globalObjectId;
            public string hierarchyPath;
            public string indexedPath;
        }

        [Serializable]
        private sealed class CountInfo
        {
            public int scanned;
            public int matched;
            public int returned;
            public int omitted;
            public bool hasMore;
        }

        private sealed class OperationContext
        {
            public readonly RequestEnvelope request;
            public readonly ResponseEnvelope response;
            public readonly List<string> outputPaths = new List<string>();
            public readonly List<string> warnings = new List<string>();
            public readonly List<string> completedProjections = new List<string>();
            public readonly List<string> partialProjections = new List<string>();
            public readonly List<ProjectionWarning> projectionWarnings = new List<ProjectionWarning>();

            public OperationContext(RequestEnvelope request, DateTime requestedAtUtc, DateTime startedAtUtc)
            {
                this.request = request;
                response = CreateBaseResponse(request, requestedAtUtc, startedAtUtc);
            }

            public void Warn(string warning)
            {
                if (warnings.Count < DefaultMaxWarnings && !warnings.Contains(warning))
                {
                    warnings.Add(warning);
                }
            }
        }

        private sealed class AgentRequestException : Exception
        {
            public readonly string Code;
            public readonly List<CandidateInfo> Candidates;

            public AgentRequestException(string code, string message, IEnumerable<CandidateInfo> candidates = null) : base(message)
            {
                Code = code;
                Candidates = candidates == null ? new List<CandidateInfo>() : candidates.ToList();
            }
        }
    }
}
#pragma warning restore 0649
#endif
