#if UNITY_EDITOR
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using UnityEditor;
using UnityEditor.Compilation;
using UnityEngine;
using UnityEngine.SceneManagement;
using Object = UnityEngine.Object;

namespace AgentContext.Editor
{
    public static partial class AgentSceneSnapshotExporter
    {
        private static void ExportEditorStatus(OperationContext context)
        {
            Scene active = SceneManager.GetActiveScene();
            var result = new EditorStatusResult
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                capturedAtUtc = DateTime.UtcNow.ToString("o"),
                editorSessionId = EditorSessionId,
                editorProcessId = System.Diagnostics.Process.GetCurrentProcess().Id,
                projectPath = Directory.GetParent(Application.dataPath).FullName,
                unityVersion = Application.unityVersion,
                isCompiling = EditorApplication.isCompiling,
                isUpdating = EditorApplication.isUpdating,
                isPlaying = EditorApplication.isPlaying,
                isPaused = EditorApplication.isPaused,
                activeScenePath = active.IsValid() ? active.path : string.Empty,
                activeSceneIsDirty = active.IsValid() && active.isDirty
            };
            string path = RegisterResult(context, "editor-status.json");
            AtomicWriteJson(path, result, false);
            context.response.counts.scanned = 1;
            context.response.counts.matched = 1;
            context.response.counts.returned = 1;
        }

        private static void RefreshAssets(OperationContext context)
        {
            AssetDatabase.Refresh(ImportAssetOptions.ForceUpdate | ImportAssetOptions.ForceSynchronousImport);
            CompilationPipeline.RequestScriptCompilation();
            var result = new RefreshResult
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                requestedAtUtc = DateTime.UtcNow.ToString("o"),
                compilationRequested = true
            };
            string path = RegisterResult(context, "refresh-assets.json");
            AtomicWriteJson(path, result, false);
            context.response.counts.scanned = 1;
            context.response.counts.matched = 1;
            context.response.counts.returned = 1;
        }

        private static void ExportSceneIndexes(OperationContext context, Scene scene)
        {
            string sceneGuid = AssetDatabase.AssetPathToGUID(scene.path);
            List<GameObject> allObjects = TraverseScene(scene).ToList();
            GameObject root = ResolveOptionalRoot(allObjects, context.request.query, sceneGuid);
            List<GameObject> scopedObjects = root == null ? allObjects : TraverseHierarchy(root).ToList();
            Dictionary<GameObject, int> descendants = CalculateDescendantCounts(scopedObjects);
            string typeFilter = context.request.query.componentTypeContains;

            var objectMatches = new List<SceneObjectIndexLine>();
            var componentMatches = new List<SceneComponentIndexLine>();
            int componentScanned = 0;
            foreach (GameObject gameObject in scopedObjects)
            {
                Component[] components = gameObject.GetComponents<Component>();
                bool objectMatchesType = string.IsNullOrEmpty(typeFilter) || components.Any(component => TypeContains(component, typeFilter));
                if (objectMatchesType)
                {
                    objectMatches.Add(CreateSceneObjectLine(gameObject, scene, sceneGuid, descendants[gameObject]));
                }

                foreach (Component component in components)
                {
                    componentScanned++;
                    if (!string.IsNullOrEmpty(typeFilter) && !TypeContains(component, typeFilter))
                    {
                        continue;
                    }

                    componentMatches.Add(CreateSceneComponentLine(gameObject, component, scene, sceneGuid));
                }
            }

            int maxResults = GetMaxResults(context.request.limits);
            List<SceneObjectIndexLine> returnedObjects = objectMatches.Take(maxResults).ToList();
            List<SceneComponentIndexLine> returnedComponents = componentMatches.Take(maxResults).ToList();
            string objectPath = RegisterResult(context, "scene-objects.jsonl");
            string componentPath = RegisterResult(context, "scene-components.jsonl");
            AtomicWriteJsonLines(objectPath, returnedObjects.Cast<object>());
            AtomicWriteJsonLines(componentPath, returnedComponents.Cast<object>());

            context.response.counts.scanned = scopedObjects.Count + componentScanned;
            context.response.counts.matched = objectMatches.Count + componentMatches.Count;
            context.response.counts.returned = returnedObjects.Count + returnedComponents.Count;
            context.response.counts.omitted = context.response.counts.matched - context.response.counts.returned;
            if (context.response.counts.omitted > 0)
            {
                context.Warn("Scene index results were truncated by maxResults per index.");
            }
        }

        private static GameObject ResolveOptionalRoot(IList<GameObject> objects, RequestQuery query, string containerGuid)
        {
            if (string.IsNullOrWhiteSpace(query.rootGlobalObjectId)
                && string.IsNullOrWhiteSpace(query.rootIndexedPath)
                && string.IsNullOrWhiteSpace(query.rootPath))
            {
                return null;
            }

            var rootQuery = new RequestQuery
            {
                globalObjectId = query.rootGlobalObjectId,
                indexedPath = query.rootIndexedPath,
                objectPath = query.rootPath
            };
            return ResolveObject(objects, rootQuery, containerGuid);
        }

        private static Dictionary<GameObject, int> CalculateDescendantCounts(IList<GameObject> objects)
        {
            var counts = new Dictionary<GameObject, int>();
            for (int index = objects.Count - 1; index >= 0; index--)
            {
                GameObject gameObject = objects[index];
                int count = 0;
                for (int childIndex = 0; childIndex < gameObject.transform.childCount; childIndex++)
                {
                    GameObject child = gameObject.transform.GetChild(childIndex).gameObject;
                    if (counts.TryGetValue(child, out int childDescendants))
                    {
                        count += childDescendants + 1;
                    }
                }

                counts[gameObject] = count;
            }

            return counts;
        }

        private static bool TypeContains(Component component, string filter)
        {
            string typeName = component == null ? "Missing Script" : component.GetType().FullName;
            return typeName.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private static SceneObjectIndexLine CreateSceneObjectLine(GameObject gameObject, Scene scene, string sceneGuid, int descendantCount)
        {
            Transform parent = gameObject.transform.parent;
            return new SceneObjectIndexLine
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                recordType = "sceneObject",
                sceneGuid = sceneGuid,
                scenePath = scene.path,
                globalObjectId = GetStableId(gameObject, sceneGuid),
                hierarchyPath = GetHierarchyPath(gameObject.transform),
                indexedPath = GetSiblingIndexPath(gameObject.transform),
                parentGlobalObjectId = parent == null ? string.Empty : GetStableId(parent.gameObject, sceneGuid),
                name = gameObject.name,
                activeSelf = gameObject.activeSelf,
                activeInHierarchy = gameObject.activeInHierarchy,
                childCount = gameObject.transform.childCount,
                descendantCount = descendantCount,
                componentTypes = GetComponentTypeNames(gameObject),
                prefabSourcePath = GetPrefabSourcePath(gameObject)
            };
        }

        private static SceneComponentIndexLine CreateSceneComponentLine(GameObject owner, Component component, Scene scene, string sceneGuid)
        {
            Behaviour behaviour = component as Behaviour;
            Collider colliderState = component as Collider;
            Renderer rendererState = component as Renderer;
            return new SceneComponentIndexLine
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                recordType = "sceneComponent",
                sceneGuid = sceneGuid,
                scenePath = scene.path,
                ownerGlobalObjectId = GetStableId(owner, sceneGuid),
                ownerHierarchyPath = GetHierarchyPath(owner.transform),
                ownerIndexedPath = GetSiblingIndexPath(owner.transform),
                componentGlobalObjectId = component == null ? string.Empty : GetStableId(component, sceneGuid),
                componentType = component == null ? "Missing Script" : component.GetType().FullName,
                scriptPath = component == null ? string.Empty : GetScriptPath(component),
                hasEnabledState = behaviour != null || colliderState != null || rendererState != null,
                enabled = behaviour != null ? behaviour.enabled : colliderState != null ? colliderState.enabled : rendererState != null && rendererState.enabled,
                prefabSourcePath = GetPrefabSourcePath(owner)
            };
        }

        private static void ExportAssetIndex(OperationContext context)
        {
            RequestQuery query = context.request.query;
            string[] roots = GetAssetRoots(query.assetRoots);
            string[] filters = query.assetFilters != null && query.assetFilters.Length > 0
                ? query.assetFilters.Where(item => !string.IsNullOrWhiteSpace(item)).ToArray()
                : new[] { "t:SceneAsset", "t:Prefab", "t:ScriptableObject", "t:AudioClip", "t:MonoScript", "t:Material" };
            if (filters.Length == 0)
            {
                throw new AgentRequestException("invalid_asset_filter", "assetFilters contains no usable filters.");
            }

            var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string filter in filters)
            {
                foreach (string guid in AssetDatabase.FindAssets(filter, roots))
                {
                    paths.Add(AssetDatabase.GUIDToAssetPath(guid));
                }
            }

            List<AssetIndexLine> matches = paths
                .Where(path => string.IsNullOrEmpty(query.pathContains) || path.IndexOf(query.pathContains, StringComparison.OrdinalIgnoreCase) >= 0)
                .Select(CreateAssetIndexLine)
                .Where(line => string.IsNullOrEmpty(query.typeContains)
                    || line.mainType.IndexOf(query.typeContains, StringComparison.OrdinalIgnoreCase) >= 0
                    || line.scriptClass.IndexOf(query.typeContains, StringComparison.OrdinalIgnoreCase) >= 0
                    || line.scriptKind.IndexOf(query.typeContains, StringComparison.OrdinalIgnoreCase) >= 0)
                .OrderBy(line => line.assetPath, StringComparer.OrdinalIgnoreCase)
                .ToList();
            int maxResults = GetMaxResults(context.request.limits);
            List<AssetIndexLine> returned = matches.Take(maxResults).ToList();
            string path = RegisterResult(context, "assets.jsonl");
            AtomicWriteJsonLines(path, returned.Cast<object>());
            context.response.counts.scanned = paths.Count;
            context.response.counts.matched = matches.Count;
            context.response.counts.returned = returned.Count;
            context.response.counts.omitted = matches.Count - returned.Count;
            if (context.response.counts.omitted > 0)
            {
                context.Warn("Asset index results were truncated by maxResults.");
            }
        }

        private static string[] GetAssetRoots(string[] explicitRoots)
        {
            if (explicitRoots == null || explicitRoots.Length == 0)
            {
                return new[] { "Assets" };
            }

            var roots = new List<string>();
            foreach (string root in explicitRoots)
            {
                string normalized = NormalizeAssetPath(root);
                if (string.IsNullOrEmpty(normalized) || !IsAssetsPath(normalized) || !AssetDatabase.IsValidFolder(normalized))
                {
                    throw new AgentRequestException("invalid_asset_root", "Explicit asset roots must be valid folders under Assets/: " + root);
                }

                if (!roots.Contains(normalized))
                {
                    roots.Add(normalized);
                }
            }

            return roots.ToArray();
        }

        private static AssetIndexLine CreateAssetIndexLine(string assetPath)
        {
            Type mainType = AssetDatabase.GetMainAssetTypeAtPath(assetPath);
            Object mainAsset = AssetDatabase.LoadMainAssetAtPath(assetPath);
            string scriptClass = string.Empty;
            string scriptKind = string.Empty;
            if (mainType == typeof(MonoScript))
            {
                MonoScript script = AssetDatabase.LoadAssetAtPath<MonoScript>(assetPath);
                Type type = script == null ? null : script.GetClass();
                scriptClass = type == null ? string.Empty : type.FullName;
                if (type != null)
                {
                    scriptKind = typeof(MonoBehaviour).IsAssignableFrom(type) ? "MonoBehaviour"
                        : typeof(ScriptableObject).IsAssignableFrom(type) ? "ScriptableObject"
                        : typeof(UnityEditor.Editor).IsAssignableFrom(type) ? "Editor" : "CSharp";
                }
            }

            return new AssetIndexLine
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                recordType = "asset",
                guid = AssetDatabase.AssetPathToGUID(assetPath),
                assetPath = assetPath,
                mainType = mainType == null ? string.Empty : mainType.FullName,
                scriptClass = scriptClass,
                scriptKind = scriptKind,
                labels = mainAsset == null ? new string[0] : AssetDatabase.GetLabels(mainAsset)
            };
        }

        private static void ExportObjectDetails(OperationContext context, Scene scene)
        {
            string sceneGuid = AssetDatabase.AssetPathToGUID(scene.path);
            GameObject gameObject = ResolveSceneObject(scene, context.request.query);
            BudgetState budget = new BudgetState(context.request.limits, context);
            ObjectDetailsResult result = CreateObjectDetails(gameObject, scene.path, sceneGuid, budget, context.request.query);
            string path = RegisterResult(context, "object-details.json");
            AtomicWriteJson(path, result, false);
            context.response.counts.scanned = 1;
            context.response.counts.matched = 1;
            context.response.counts.returned = 1;
            context.response.counts.hasMore = budget.HasMore;
        }

        private static ObjectDetailsResult CreateObjectDetails(GameObject gameObject, string containerPath, string containerGuid, BudgetState budget)
        {
            return CreateObjectDetails(gameObject, containerPath, containerGuid, budget, null);
        }

        private static ObjectDetailsResult CreateObjectDetails(GameObject gameObject, string containerPath, string containerGuid, BudgetState budget, RequestQuery query)
        {
            var components = new List<ComponentDetails>();
            foreach (Component component in gameObject.GetComponents<Component>())
            {
                components.Add(CreateComponentDetails(component, containerGuid, budget, query));
            }

            return new ObjectDetailsResult
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                containerPath = containerPath,
                globalObjectId = GetStableId(gameObject, containerGuid),
                hierarchyPath = GetHierarchyPath(gameObject.transform),
                indexedPath = GetSiblingIndexPath(gameObject.transform),
                name = gameObject.name,
                activeSelf = gameObject.activeSelf,
                activeInHierarchy = gameObject.activeInHierarchy,
                tag = gameObject.tag,
                layer = gameObject.layer,
                prefabSourcePath = GetPrefabSourcePath(gameObject),
                childCount = gameObject.transform.childCount,
                components = components.ToArray(),
                prefabOverrides = (IsCompleteProjection(query) || IncludesProjection(query, "prefabOverrides")) ? CreatePrefabOverrides(gameObject, containerGuid, budget) : new PrefabOverrideInfo[0],
                limits = budget.Snapshot()
            };
        }

        private static PrefabOverrideInfo[] CreatePrefabOverrides(GameObject gameObject, string containerGuid, BudgetState budget)
        {
            PropertyModification[] modifications;
            try
            {
                modifications = PrefabUtility.GetPropertyModifications(gameObject) ?? new PropertyModification[0];
            }
            catch (Exception exception)
            {
                budget.Context.Warn("Could not inspect prefab overrides: " + exception.Message);
                return new PrefabOverrideInfo[0];
            }

            var result = new List<PrefabOverrideInfo>();
            foreach (PropertyModification modification in modifications)
            {
                if (!budget.TryConsumeNode())
                {
                    break;
                }

                result.Add(new PrefabOverrideInfo
                {
                    targetType = modification.target == null ? string.Empty : modification.target.GetType().FullName,
                    propertyPath = modification.propertyPath,
                    value = modification.value,
                    reference = CreateReferenceForObject(modification.objectReference, containerGuid)
                });
            }

            return result.ToArray();
        }

        private static ComponentDetails CreateComponentDetails(Component component, string containerGuid, BudgetState budget)
        {
            return CreateComponentDetails(component, containerGuid, budget, null);
        }

        private static ComponentDetails CreateComponentDetails(Component component, string containerGuid, BudgetState budget, RequestQuery query)
        {
            if (component == null)
            {
                return new ComponentDetails
                {
                    componentType = "Missing Script",
                    notes = new[] { "The serialized component reference is missing." },
                    projection = new Projection { kind = "missing", values = new ProjectionValue[0] },
                    summaryFields = new SerializedField[0],
                    serializedFields = new SerializedField[0],
                    unityEvents = new UnityEventListener[0]
                };
            }

            Behaviour behaviour = component as Behaviour;
            Collider colliderState = component as Collider;
            Renderer rendererState = component as Renderer;
            bool complete = IsCompleteProjection(query);
            bool includeComponents = complete || IncludesProjection(query, "components");
            bool includePhysics = complete || IncludesProjection(query, "physics");
            bool includeRendering = complete || IncludesProjection(query, "rendering");
            bool includeTransform = complete || IncludesProjection(query, "transform");
            bool includeSerialized = complete || IncludesProjection(query, "serializedFields") || IncludesProjection(query, "references");
            bool includeEvents = complete || IncludesProjection(query, "events");
            Projection projection = includeTransform && component is Transform || includePhysics && (component is Collider || component is Rigidbody || component is Collider2D || component is Rigidbody2D)
                || includeRendering && component is Renderer
                ? CreateProjection(component)
                : new Projection { kind = includeComponents ? "metadata" : "omitted", values = new ProjectionValue[0] };
            var notes = new List<string>();
            List<SerializedField> fields = new List<SerializedField>();
            List<UnityEventListener> events = new List<UnityEventListener>();
            if (component is MonoBehaviour && (includeSerialized || includeEvents))
            {
                if (includeSerialized)
                {
                    fields = SerializeFields(component, containerGuid, budget);
                    if (!complete && IncludesProjection(query, "references") && !IncludesProjection(query, "serializedFields"))
                    {
                        fields = fields.Where(field => field.reference != null).ToList();
                    }
                }
                if (includeEvents)
                {
                    events = ExtractUnityEvents(component, containerGuid, budget);
                }
            }
            else if (projection.kind == "unsupported")
            {
                notes.Add("Inspector projection is unsupported for this native component; metadata only was returned.");
            }

            return new ComponentDetails
            {
                componentGlobalObjectId = GetStableId(component, containerGuid),
                componentType = component.GetType().FullName,
                scriptPath = GetScriptPath(component),
                hasEnabledState = behaviour != null || colliderState != null || rendererState != null,
                enabled = behaviour != null ? behaviour.enabled : colliderState != null ? colliderState.enabled : rendererState != null && rendererState.enabled,
                projection = projection,
                summaryFields = includeSerialized ? fields.Where(IsMeaningfulSummaryField).ToArray() : new SerializedField[0],
                serializedFields = includeSerialized ? fields.ToArray() : new SerializedField[0],
                unityEvents = events.ToArray(),
                notes = notes.ToArray()
            };
        }

        private static bool IsMeaningfulSummaryField(SerializedField field)
        {
            if (field.reference != null)
            {
                return true;
            }

            if (field.depth > 1 || field.type == "Generic" || string.IsNullOrEmpty(field.value))
            {
                return false;
            }

            return field.value != "0" && field.value != "False" && field.value != "";
        }

        private static bool IsCompleteProjection(RequestQuery query)
        {
            return query == null || query.include == null || query.include.Length == 0;
        }

        private static bool IncludesProjection(RequestQuery query, string category)
        {
            return query != null && query.include != null && query.include.Any(item => string.Equals(NormalizeProjectionCategory(item), category, StringComparison.OrdinalIgnoreCase));
        }

        private static string NormalizeProjectionCategory(string value)
        {
            if (string.IsNullOrEmpty(value)) return string.Empty;
            if (string.Equals(value, "components.type", StringComparison.OrdinalIgnoreCase)) return "components";
            if (string.Equals(value, "components.collider", StringComparison.OrdinalIgnoreCase)) return "physics";
            if (string.Equals(value, "components.unityEvents", StringComparison.OrdinalIgnoreCase)) return "events";
            if (string.Equals(value, "components.references", StringComparison.OrdinalIgnoreCase)) return "references";
            if (string.Equals(value, "components.rendering", StringComparison.OrdinalIgnoreCase)) return "rendering";
            if (string.Equals(value, "components.serializedFields", StringComparison.OrdinalIgnoreCase)) return "serializedFields";
            return value;
        }

        private static Projection CreateProjection(Component component)
        {
            var values = new List<ProjectionValue>();
            string kind = "unsupported";
            RectTransform rect = component as RectTransform;
            Transform transform = component as Transform;
            if (rect != null)
            {
                kind = "rectTransform";
                Add(values, "localPosition", rect.localPosition);
                Add(values, "localRotation", rect.localEulerAngles);
                Add(values, "localScale", rect.localScale);
                Add(values, "anchorMin", rect.anchorMin);
                Add(values, "anchorMax", rect.anchorMax);
                Add(values, "pivot", rect.pivot);
                Add(values, "anchoredPosition", rect.anchoredPosition);
                Add(values, "sizeDelta", rect.sizeDelta);
            }
            else if (transform != null)
            {
                kind = "transform";
                Add(values, "localPosition", transform.localPosition);
                Add(values, "localRotation", transform.localEulerAngles);
                Add(values, "localScale", transform.localScale);
            }
            else if (component is AudioSource audio)
            {
                kind = "audio";
                Add(values, "clip", DescribeObject(audio.clip));
                Add(values, "playOnAwake", audio.playOnAwake);
                Add(values, "loop", audio.loop);
                Add(values, "volume", audio.volume);
                Add(values, "spatialBlend", audio.spatialBlend);
                Add(values, "outputAudioMixerGroup", DescribeObject(audio.outputAudioMixerGroup));
            }
            else if (component is Animator animator)
            {
                kind = "animation";
                Add(values, "runtimeAnimatorController", DescribeObject(animator.runtimeAnimatorController));
                Add(values, "avatar", DescribeObject(animator.avatar));
                Add(values, "applyRootMotion", animator.applyRootMotion);
                Add(values, "updateMode", animator.updateMode);
            }
            else if (component is Animation animation)
            {
                kind = "animation";
                Add(values, "clip", DescribeObject(animation.clip));
                Add(values, "playAutomatically", animation.playAutomatically);
            }
            else if (component is Rigidbody rigidbody)
            {
                kind = "physics";
                Add(values, "mass", rigidbody.mass);
                Add(values, "useGravity", rigidbody.useGravity);
                Add(values, "isKinematic", rigidbody.isKinematic);
                Add(values, "constraints", rigidbody.constraints);
                Add(values, "collisionDetectionMode", rigidbody.collisionDetectionMode);
            }
            else if (component is Collider collider)
            {
                kind = "physics";
                Add(values, "enabled", collider.enabled);
                Add(values, "isTrigger", collider.isTrigger);
                Add(values, "material", DescribeObject(collider.sharedMaterial));
                Add(values, "bounds", collider.bounds);
                if (collider is BoxCollider box)
                {
                    Add(values, "shape", "Box");
                    Add(values, "center", box.center);
                    Add(values, "size", box.size);
                }
                else if (collider is SphereCollider sphere)
                {
                    Add(values, "shape", "Sphere");
                    Add(values, "center", sphere.center);
                    Add(values, "radius", sphere.radius);
                }
                else if (collider is CapsuleCollider capsule)
                {
                    Add(values, "shape", "Capsule");
                    Add(values, "center", capsule.center);
                    Add(values, "radius", capsule.radius);
                    Add(values, "height", capsule.height);
                    Add(values, "direction", capsule.direction);
                }
                else if (collider is MeshCollider mesh)
                {
                    Add(values, "shape", "Mesh");
                    Add(values, "convex", mesh.convex);
                    Add(values, "sharedMesh", DescribeObject(mesh.sharedMesh));
                }
            }
            else if (component is Rigidbody2D rigidbody2D)
            {
                kind = "physics2D";
                Add(values, "mass", rigidbody2D.mass);
                Add(values, "gravityScale", rigidbody2D.gravityScale);
                Add(values, "bodyType", rigidbody2D.bodyType);
            }
            else if (component is Collider2D collider2D)
            {
                kind = "physics2D";
                Add(values, "enabled", collider2D.enabled);
                Add(values, "isTrigger", collider2D.isTrigger);
                Add(values, "material", DescribeObject(collider2D.sharedMaterial));
                Add(values, "bounds", collider2D.bounds);
            }
            else if (component is Renderer renderer)
            {
                kind = "renderer";
                Add(values, "enabled", renderer.enabled);
                Add(values, "shadowCastingMode", renderer.shadowCastingMode);
                Add(values, "receiveShadows", renderer.receiveShadows);
                Add(values, "materials", string.Join(", ", renderer.sharedMaterials.Select(DescribeObject).ToArray()));
            }
            else if (component is Light light)
            {
                kind = "light";
                Add(values, "type", light.type);
                Add(values, "color", light.color);
                Add(values, "intensity", light.intensity);
                Add(values, "range", light.range);
                Add(values, "shadows", light.shadows);
            }
            else if (component is Camera camera)
            {
                kind = "camera";
                Add(values, "projection", camera.orthographic ? "Orthographic" : "Perspective");
                Add(values, "fieldOfView", camera.fieldOfView);
                Add(values, "orthographicSize", camera.orthographicSize);
                Add(values, "nearClipPlane", camera.nearClipPlane);
                Add(values, "farClipPlane", camera.farClipPlane);
                Add(values, "cullingMask", camera.cullingMask);
            }
            else if (component is MonoBehaviour)
            {
                kind = "serializedScript";
            }

            return new Projection { kind = kind, values = values.ToArray() };
        }

        private static void Add(List<ProjectionValue> values, string name, object value)
        {
            values.Add(new ProjectionValue { name = name, value = value == null ? "null" : value.ToString() });
        }

        private static string DescribeObject(Object value)
        {
            if (value == null)
            {
                return "null";
            }

            string path = AssetDatabase.GetAssetPath(value);
            return string.IsNullOrEmpty(path) ? value.name + " (" + value.GetType().FullName + ")" : path;
        }

        private static void ExportAssetDetails(OperationContext context)
        {
            string assetPath = RequireAssetPath(context.request.query.assetPath);
            Object asset = AssetDatabase.LoadMainAssetAtPath(assetPath);
            if (asset == null)
            {
                throw new AgentRequestException("asset_not_found", "Could not load asset: " + assetPath);
            }

            BudgetState budget = new BudgetState(context.request.limits, context);
            List<SerializedField> fields = asset is ScriptableObject ? SerializeFields(asset, AssetDatabase.AssetPathToGUID(assetPath), budget) : new List<SerializedField>();
            var result = new AssetDetailsResult
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                assetPath = assetPath,
                guid = AssetDatabase.AssetPathToGUID(assetPath),
                name = asset.name,
                type = asset.GetType().FullName,
                labels = AssetDatabase.GetLabels(asset),
                summaryFields = fields.Where(IsMeaningfulSummaryField).ToArray(),
                serializedFields = fields.ToArray(),
                notes = asset is ScriptableObject ? new string[0] : new[] { "Serialized detail projection is supported for ScriptableObject assets only." },
                limits = budget.Snapshot()
            };
            string path = RegisterResult(context, "asset-details.json");
            AtomicWriteJson(path, result, false);
            context.response.counts.scanned = 1;
            context.response.counts.matched = 1;
            context.response.counts.returned = 1;
            context.response.counts.hasMore = budget.HasMore;
        }

        private static string RequireAssetPath(string assetPath)
        {
            string normalized = NormalizeAssetPath(assetPath);
            if (string.IsNullOrEmpty(normalized) || !IsAssetsPath(normalized))
            {
                throw new AgentRequestException("invalid_asset_path", "assetPath must be an Assets/... path.");
            }

            return normalized;
        }

        private static void ExportPrefabQuery(OperationContext context)
        {
            string assetPath = RequirePrefabPath(context.request.query.assetPath);
            GameObject root = PrefabUtility.LoadPrefabContents(assetPath);
            try
            {
                string guid = AssetDatabase.AssetPathToGUID(assetPath);
                List<GameObject> all = TraverseHierarchy(root).ToList();
                GameObject requestedRoot = ResolveOptionalRoot(all, context.request.query, guid);
                List<GameObject> scoped = requestedRoot == null ? all : TraverseHierarchy(requestedRoot).ToList();
                Dictionary<GameObject, int> descendants = CalculateDescendantCounts(scoped);
                string filter = context.request.query.componentTypeContains;
                List<PrefabObjectIndexLine> matches = scoped
                    .Where(item => string.IsNullOrEmpty(filter) || item.GetComponents<Component>().Any(component => TypeContains(component, filter)))
                    .Select(item => CreatePrefabObjectLine(item, assetPath, guid, descendants[item]))
                    .ToList();
                int maxResults = GetMaxResults(context.request.limits);
                List<PrefabObjectIndexLine> returned = matches.Take(maxResults).ToList();
                string path = RegisterResult(context, "prefab-objects.jsonl");
                AtomicWriteJsonLines(path, returned.Cast<object>());
                context.response.counts.scanned = scoped.Count;
                context.response.counts.matched = matches.Count;
                context.response.counts.returned = returned.Count;
                context.response.counts.omitted = matches.Count - returned.Count;
                if (context.response.counts.omitted > 0)
                {
                    context.Warn("Prefab query results were truncated by maxResults.");
                }
            }
            finally
            {
                PrefabUtility.UnloadPrefabContents(root);
            }
        }

        private static PrefabObjectIndexLine CreatePrefabObjectLine(GameObject gameObject, string assetPath, string guid, int descendantCount)
        {
            Transform parent = gameObject.transform.parent;
            return new PrefabObjectIndexLine
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                recordType = "prefabObject",
                prefabGuid = guid,
                prefabPath = assetPath,
                globalObjectId = GetStableId(gameObject, guid),
                hierarchyPath = GetHierarchyPath(gameObject.transform),
                indexedPath = GetSiblingIndexPath(gameObject.transform),
                parentGlobalObjectId = parent == null ? string.Empty : GetStableId(parent.gameObject, guid),
                name = gameObject.name,
                activeSelf = gameObject.activeSelf,
                childCount = gameObject.transform.childCount,
                descendantCount = descendantCount,
                componentTypes = GetComponentTypeNames(gameObject)
            };
        }

        private static void ExportPrefabDetails(OperationContext context)
        {
            string assetPath = RequirePrefabPath(context.request.query.assetPath);
            GameObject root = PrefabUtility.LoadPrefabContents(assetPath);
            try
            {
                string guid = AssetDatabase.AssetPathToGUID(assetPath);
                GameObject target = ResolveObject(TraverseHierarchy(root).ToList(), context.request.query, guid);
                BudgetState budget = new BudgetState(context.request.limits, context);
                ObjectDetailsResult result = CreateObjectDetails(target, assetPath, guid, budget, context.request.query);
                string path = RegisterResult(context, "prefab-details.json");
                AtomicWriteJson(path, result, false);
                context.response.counts.scanned = 1;
                context.response.counts.matched = 1;
                context.response.counts.returned = 1;
                context.response.counts.hasMore = budget.HasMore;
            }
            finally
            {
                PrefabUtility.UnloadPrefabContents(root);
            }
        }

        private static void ExportDescendantComponents(OperationContext context)
        {
            RequestQuery query = context.request.query;
            if (query.componentTypes == null || query.componentTypes.Length == 0)
            {
                throw new AgentRequestException("missing_component_types", "componentTypes must contain at least one component type.");
            }

            Type[] requestedTypes = ResolveComponentTypes(query.componentTypes);
            if (!string.IsNullOrWhiteSpace(query.assetPath))
            {
                string assetPath = RequirePrefabPath(query.assetPath);
                GameObject prefabRoot = PrefabUtility.LoadPrefabContents(assetPath);
                try
                {
                    ExportDescendantComponentsInContainer(context, query, requestedTypes, TraverseHierarchy(prefabRoot).ToList(), assetPath, AssetDatabase.AssetPathToGUID(assetPath));
                }
                finally
                {
                    PrefabUtility.UnloadPrefabContents(prefabRoot);
                }
            }
            else
            {
                WithRequestedScene(query.scenePath, scene => ExportDescendantComponentsInContainer(context, query, requestedTypes, TraverseScene(scene).ToList(), scene.path, AssetDatabase.AssetPathToGUID(scene.path)));
            }
        }

        private static Type[] ResolveComponentTypes(string[] names)
        {
            var result = new List<Type>();
            foreach (string name in names.Where(item => !string.IsNullOrWhiteSpace(item)))
            {
                string wanted = name.Trim();
                Type match = null;
                foreach (System.Reflection.Assembly assembly in AppDomain.CurrentDomain.GetAssemblies())
                {
                    try
                    {
                        match = assembly.GetTypes().FirstOrDefault(type => string.Equals(type.FullName, wanted, StringComparison.Ordinal) || string.Equals(type.Name, wanted, StringComparison.Ordinal));
                    }
                    catch (System.Reflection.ReflectionTypeLoadException)
                    {
                        // Optional package assemblies can contain unloadable editor types.
                    }

                    if (match != null)
                    {
                        break;
                    }
                }

                if (match == null || !typeof(Component).IsAssignableFrom(match))
                {
                    throw new AgentRequestException("invalid_component_type", "Could not resolve a Unity Component type: " + wanted);
                }

                if (!result.Contains(match))
                {
                    result.Add(match);
                }
            }

            if (result.Count == 0)
            {
                throw new AgentRequestException("missing_component_types", "componentTypes must contain at least one component type.");
            }

            return result.ToArray();
        }

        private static void ExportDescendantComponentsInContainer(OperationContext context, RequestQuery query, Type[] requestedTypes, IList<GameObject> objects, string containerPath, string containerGuid)
        {
            GameObject root = ResolveSearchRoot(objects, query, containerGuid);
            bool descendantsOnly = string.Equals(query.componentScope, "descendants", StringComparison.OrdinalIgnoreCase);
            int maxResults = GetMaxResults(context.request.limits);
            int maxDepth = context.request.limits.maxHierarchyDepth > 0 ? context.request.limits.maxHierarchyDepth : 32;
            var matches = new List<ComponentSearchMatch>();
            int scanned = 0;
            foreach (GameObject gameObject in TraverseHierarchy(root))
            {
                int relativeDepth = GetRelativeDepth(root.transform, gameObject.transform);
                if (relativeDepth > maxDepth || (descendantsOnly && relativeDepth == 0))
                {
                    continue;
                }

                foreach (Component component in gameObject.GetComponents<Component>())
                {
                    scanned++;
                    if (component == null || !requestedTypes.Any(type => type.IsAssignableFrom(component.GetType())))
                    {
                        continue;
                    }

                    if (matches.Count >= maxResults)
                    {
                        continue;
                    }

                    Behaviour behaviour = component as Behaviour;
                    Collider colliderState = component as Collider;
                    Renderer rendererState = component as Renderer;
                    matches.Add(new ComponentSearchMatch
                    {
                        globalObjectId = GetStableId(gameObject, containerGuid),
                        componentGlobalObjectId = GetStableId(component, containerGuid),
                        hierarchyPath = GetHierarchyPath(gameObject.transform),
                        indexedPath = GetSiblingIndexPath(gameObject.transform),
                        relativeIndexedPath = GetRelativeIndexedPath(root.transform, gameObject.transform),
                        name = gameObject.name,
                        activeSelf = gameObject.activeSelf,
                        activeInHierarchy = gameObject.activeInHierarchy,
                        layer = gameObject.layer,
                        componentType = component.GetType().FullName,
                        componentOrdinal = GetComponentOrdinal(gameObject, component),
                        hasEnabledState = behaviour != null || colliderState != null || rendererState != null,
                        enabled = behaviour != null ? behaviour.enabled : colliderState != null ? colliderState.enabled : rendererState != null && rendererState.enabled,
                        projection = CreateSearchProjection(component, query)
                    });
                }
            }

            var result = new ComponentSearchResult
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                containerPath = containerPath,
                rootGlobalObjectId = GetStableId(root, containerGuid),
                rootHierarchyPath = GetHierarchyPath(root.transform),
                rootIndexedPath = GetSiblingIndexPath(root.transform),
                componentTypes = requestedTypes.Select(type => type.FullName).ToArray(),
                scope = descendantsOnly ? "descendants" : "rootAndDescendants",
                matches = matches.ToArray()
            };
            string path = RegisterResult(context, "descendant-components.json");
            AtomicWriteJson(path, result, false);
            context.response.counts.scanned = scanned;
            context.response.counts.matched = matches.Count;
            context.response.counts.returned = matches.Count;
            context.response.counts.omitted = Math.Max(0, scanned - matches.Count);
            context.response.counts.hasMore = matches.Count >= maxResults;
            if (context.response.counts.hasMore)
            {
                context.Warn("Component results were truncated by maxResults.");
            }
        }

        private static GameObject ResolveSearchRoot(IList<GameObject> objects, RequestQuery query, string containerGuid)
        {
            if (!string.IsNullOrWhiteSpace(query.rootGlobalObjectId) || !string.IsNullOrWhiteSpace(query.rootIndexedPath) || !string.IsNullOrWhiteSpace(query.rootPath))
            {
                return ResolveObject(objects, new RequestQuery
                {
                    globalObjectId = query.rootGlobalObjectId,
                    indexedPath = query.rootIndexedPath,
                    objectPath = query.rootPath
                }, containerGuid);
            }

            if (!string.IsNullOrWhiteSpace(query.globalObjectId) || !string.IsNullOrWhiteSpace(query.indexedPath) || !string.IsNullOrWhiteSpace(query.objectPath) || !string.IsNullOrWhiteSpace(query.objectName))
            {
                return ResolveObject(objects, query, containerGuid);
            }

            throw new AgentRequestException("missing_root_identity", "Set rootGlobalObjectId, rootIndexedPath, rootPath, or an object identity.");
        }

        private static int GetRelativeDepth(Transform root, Transform target)
        {
            int depth = 0;
            Transform current = target;
            while (current != null && current != root)
            {
                depth++;
                current = current.parent;
            }

            return current == root ? depth : int.MaxValue;
        }

        private static string GetRelativeIndexedPath(Transform root, Transform target)
        {
            var indices = new Stack<int>();
            Transform current = target;
            while (current != null && current != root)
            {
                indices.Push(current.GetSiblingIndex());
                current = current.parent;
            }

            return indices.Count == 0 ? string.Empty : string.Join("/", indices.Select(index => index.ToString(CultureInfo.InvariantCulture)).ToArray());
        }

        private static int GetComponentOrdinal(GameObject gameObject, Component component)
        {
            return gameObject.GetComponents<Component>().TakeWhile(item => item != component).Count(item => item != null && item.GetType() == component.GetType());
        }

        private static Projection CreateSearchProjection(Component component, RequestQuery query)
        {
            if (IsCompleteProjection(query))
            {
                return CreateProjection(component);
            }

            string category = ProjectionCategory(CreateProjection(component), null);
            return IncludesProjection(query, category) ? CreateProjection(component) : new Projection { kind = "metadata", values = new ProjectionValue[0] };
        }

        private static string RequirePrefabPath(string path)
        {
            string normalized = RequireAssetPath(path);
            if (!normalized.EndsWith(".prefab", StringComparison.OrdinalIgnoreCase) || AssetDatabase.LoadAssetAtPath<GameObject>(normalized) == null)
            {
                throw new AgentRequestException("prefab_not_found", "assetPath must identify an existing prefab.");
            }

            return normalized;
        }

        private static List<SerializedField> SerializeFields(Object target, string containerGuid, BudgetState budget)
        {
            var fields = new List<SerializedField>();
            try
            {
                var serializedObject = new SerializedObject(target);
                SerializedProperty property = serializedObject.GetIterator();
                bool enterChildren = true;
                while (property.NextVisible(enterChildren))
                {
                    enterChildren = true;
                    if (property.propertyPath == "m_Script")
                    {
                        continue;
                    }

                    if (property.depth > budget.MaxDepth)
                    {
                        budget.MarkMore("Serialized nesting depth was truncated.");
                        enterChildren = false;
                        continue;
                    }

                    if (IsOmittedArrayElement(property.propertyPath, budget.MaxArrayElements))
                    {
                        enterChildren = false;
                        continue;
                    }

                    if (!budget.TryConsumeNode())
                    {
                        break;
                    }

                    fields.Add(CreateSerializedField(property.Copy(), containerGuid, budget));
                }
            }
            catch (Exception exception)
            {
                budget.Context.Warn("Could not inspect " + target.GetType().FullName + ": " + exception.Message);
                budget.MarkMore("A serialized object could not be fully scanned.");
            }

            return fields;
        }

        private static bool IsOmittedArrayElement(string propertyPath, int maxElements)
        {
            int search = 0;
            while ((search = propertyPath.IndexOf(".Array.data[", search, StringComparison.Ordinal)) >= 0)
            {
                int numberStart = search + ".Array.data[".Length;
                int numberEnd = propertyPath.IndexOf(']', numberStart);
                if (numberEnd > numberStart
                    && int.TryParse(propertyPath.Substring(numberStart, numberEnd - numberStart), out int index)
                    && index >= maxElements)
                {
                    return true;
                }

                search = numberEnd > 0 ? numberEnd + 1 : numberStart;
            }

            return false;
        }

        private static SerializedField CreateSerializedField(SerializedProperty property, string containerGuid, BudgetState budget)
        {
            int originalSize = property.isArray && property.propertyType != SerializedPropertyType.String ? property.arraySize : 0;
            int returnedElements = originalSize > 0 ? Math.Min(originalSize, budget.MaxArrayElements) : 0;
            if (originalSize > returnedElements)
            {
                budget.MarkMore("One or more serialized arrays were truncated to a prefix.");
            }

            if (property.propertyType == SerializedPropertyType.String
                && property.stringValue != null
                && property.stringValue.Length > budget.MaxStringLength)
            {
                budget.MarkMore("One or more serialized strings were truncated.");
            }

            return new SerializedField
            {
                path = property.propertyPath,
                displayName = property.displayName,
                type = property.propertyType.ToString(),
                depth = property.depth,
                value = GetSerializedValue(property, budget.MaxStringLength),
                reference = CreateReference(property, containerGuid),
                originalArraySize = originalSize,
                returnedArrayElements = returnedElements,
                omittedArrayElements = originalSize - returnedElements
            };
        }

        private static string GetSerializedValue(SerializedProperty property, int maxStringLength)
        {
            switch (property.propertyType)
            {
                case SerializedPropertyType.Integer: return property.longValue.ToString(CultureInfo.InvariantCulture);
                case SerializedPropertyType.Boolean: return property.boolValue.ToString();
                case SerializedPropertyType.Float: return property.doubleValue.ToString("R", CultureInfo.InvariantCulture);
                case SerializedPropertyType.String:
                    string value = property.stringValue ?? string.Empty;
                    return value.Length <= maxStringLength ? value : value.Substring(0, maxStringLength);
                case SerializedPropertyType.Color: return property.colorValue.ToString();
                case SerializedPropertyType.Enum:
                    return property.enumValueIndex >= 0 && property.enumValueIndex < property.enumDisplayNames.Length
                        ? property.enumDisplayNames[property.enumValueIndex] : property.enumValueIndex.ToString(CultureInfo.InvariantCulture);
                case SerializedPropertyType.Vector2: return property.vector2Value.ToString();
                case SerializedPropertyType.Vector3: return property.vector3Value.ToString();
                case SerializedPropertyType.Vector4: return property.vector4Value.ToString();
                case SerializedPropertyType.Rect: return property.rectValue.ToString();
                case SerializedPropertyType.Bounds: return property.boundsValue.ToString();
                case SerializedPropertyType.Quaternion: return property.quaternionValue.ToString();
                case SerializedPropertyType.ObjectReference: return DescribeObject(property.objectReferenceValue);
                case SerializedPropertyType.ArraySize: return property.intValue.ToString(CultureInfo.InvariantCulture);
                case SerializedPropertyType.Generic: return property.isArray ? "Array" : "Object";
                default: return property.propertyType.ToString();
            }
        }

        private static ObjectReferenceInfo CreateReference(SerializedProperty property, string containerGuid)
        {
            if (property.propertyType != SerializedPropertyType.ObjectReference || property.objectReferenceValue == null)
            {
                return null;
            }

            Object value = property.objectReferenceValue;
            string assetPath = AssetDatabase.GetAssetPath(value);
            GameObject gameObject = value as GameObject;
            if (gameObject == null && value is Component component)
            {
                gameObject = component.gameObject;
            }

            return new ObjectReferenceInfo
            {
                name = value.name,
                type = value.GetType().FullName,
                assetPath = assetPath,
                guid = string.IsNullOrEmpty(assetPath) ? string.Empty : AssetDatabase.AssetPathToGUID(assetPath),
                globalObjectId = GetStableId(value, containerGuid),
                hierarchyPath = gameObject == null ? string.Empty : GetHierarchyPath(gameObject.transform),
                indexedPath = gameObject == null ? string.Empty : GetSiblingIndexPath(gameObject.transform)
            };
        }

        private static List<UnityEventListener> ExtractUnityEvents(Object target, string containerGuid, BudgetState budget)
        {
            var listeners = new List<UnityEventListener>();
            var seen = new HashSet<string>();
            try
            {
                var serializedObject = new SerializedObject(target);
                SerializedProperty iterator = serializedObject.GetIterator();
                bool enterChildren = true;
                while (iterator.NextVisible(enterChildren))
                {
                    enterChildren = true;
                    SerializedProperty calls = iterator.FindPropertyRelative("m_PersistentCalls.m_Calls");
                    if (calls == null || !calls.isArray || !seen.Add(iterator.propertyPath))
                    {
                        continue;
                    }

                    for (int index = 0; index < calls.arraySize; index++)
                    {
                        if (!budget.TryConsumeNode())
                        {
                            return listeners;
                        }

                        SerializedProperty call = calls.GetArrayElementAtIndex(index);
                        SerializedProperty targetProperty = call.FindPropertyRelative("m_Target");
                        SerializedProperty method = call.FindPropertyRelative("m_MethodName");
                        SerializedProperty mode = call.FindPropertyRelative("m_Mode");
                        listeners.Add(new UnityEventListener
                        {
                            eventPath = iterator.propertyPath,
                            target = targetProperty == null ? null : CreateReference(targetProperty, containerGuid),
                            component = targetProperty == null || targetProperty.objectReferenceValue == null ? string.Empty : targetProperty.objectReferenceValue.GetType().FullName,
                            method = method == null ? string.Empty : method.stringValue,
                            mode = mode == null ? string.Empty : ((UnityEngine.Events.PersistentListenerMode)mode.intValue).ToString(),
                            argument = DescribeUnityEventArgument(call.FindPropertyRelative("m_Arguments"))
                        });
                    }
                }
            }
            catch (Exception exception)
            {
                budget.Context.Warn("UnityEvent projection was partial: " + exception.Message);
            }

            return listeners;
        }

        private static string DescribeUnityEventArgument(SerializedProperty arguments)
        {
            if (arguments == null)
            {
                return string.Empty;
            }

            SerializedProperty objectArgument = arguments.FindPropertyRelative("m_ObjectArgument");
            if (objectArgument != null && objectArgument.objectReferenceValue != null)
            {
                return DescribeObject(objectArgument.objectReferenceValue);
            }

            SerializedProperty stringArgument = arguments.FindPropertyRelative("m_StringArgument");
            if (stringArgument != null && !string.IsNullOrEmpty(stringArgument.stringValue))
            {
                return stringArgument.stringValue;
            }

            SerializedProperty floatArgument = arguments.FindPropertyRelative("m_FloatArgument");
            SerializedProperty intArgument = arguments.FindPropertyRelative("m_IntArgument");
            SerializedProperty boolArgument = arguments.FindPropertyRelative("m_BoolArgument");
            return "float=" + (floatArgument == null ? "" : floatArgument.floatValue.ToString("R", CultureInfo.InvariantCulture))
                + ", int=" + (intArgument == null ? "" : intArgument.intValue.ToString(CultureInfo.InvariantCulture))
                + ", bool=" + (boolArgument == null ? "" : boolArgument.boolValue.ToString());
        }

        private static void ExportObjectComparison(OperationContext context)
        {
            RequestQuery query = context.request.query;
            if (!HasCompareTarget(query.left) || !HasCompareTarget(query.right))
            {
                throw new AgentRequestException("missing_compare_target", "compareObjects requires left and right targets.");
            }

            TargetCapture left = CaptureCompareTarget(context, query.left, query);
            TargetCapture right = CaptureCompareTarget(context, query.right, query);
            List<ComparisonDifference> differences = CompareCaptures(left, right, query);
            var result = new ObjectComparisonResult
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                scope = string.Equals(query.compareScope, "subtree", StringComparison.OrdinalIgnoreCase) ? "subtree" : "target",
                left = left.summary,
                right = right.summary,
                differences = differences.ToArray()
            };
            string path = RegisterResult(context, "object-comparison.json");
            AtomicWriteJson(path, result, false);
            context.response.counts.scanned = left.records.Count + right.records.Count;
            context.response.counts.matched = differences.Count;
            context.response.counts.returned = differences.Count;
        }

        private static bool HasCompareTarget(CompareTarget target)
        {
            return target != null
                && (!string.IsNullOrWhiteSpace(target.assetPath) || !string.IsNullOrWhiteSpace(target.scenePath) || !string.IsNullOrWhiteSpace(target.globalObjectId) || !string.IsNullOrWhiteSpace(target.indexedPath) || !string.IsNullOrWhiteSpace(target.objectPath) || !string.IsNullOrWhiteSpace(target.objectName))
                && (!string.IsNullOrWhiteSpace(target.assetPath) || !string.IsNullOrWhiteSpace(target.globalObjectId) || !string.IsNullOrWhiteSpace(target.indexedPath) || !string.IsNullOrWhiteSpace(target.objectPath) || !string.IsNullOrWhiteSpace(target.objectName));
        }

        private static TargetCapture CaptureCompareTarget(OperationContext context, CompareTarget target, RequestQuery query)
        {
            if (!string.IsNullOrWhiteSpace(target.assetPath))
            {
                string assetPath = RequirePrefabPath(target.assetPath);
                GameObject prefabRoot = PrefabUtility.LoadPrefabContents(assetPath);
                try
                {
                    return CaptureCompareTargetInContainer(context, target, query, TraverseHierarchy(prefabRoot).ToList(), assetPath, AssetDatabase.AssetPathToGUID(assetPath));
                }
                finally
                {
                    PrefabUtility.UnloadPrefabContents(prefabRoot);
                }
            }

            TargetCapture capture = null;
            WithRequestedScene(target.scenePath, scene =>
            {
                capture = CaptureCompareTargetInContainer(context, target, query, TraverseScene(scene).ToList(), scene.path, AssetDatabase.AssetPathToGUID(scene.path));
            });
            return capture;
        }

        private static TargetCapture CaptureCompareTargetInContainer(OperationContext context, CompareTarget target, RequestQuery query, IList<GameObject> objects, string containerPath, string containerGuid)
        {
            GameObject selected = ResolveObject(objects, new RequestQuery
            {
                globalObjectId = target.globalObjectId,
                indexedPath = target.indexedPath,
                objectPath = target.objectPath,
                objectName = target.objectName
            }, containerGuid);
            bool subtree = string.Equals(query.compareScope, "subtree", StringComparison.OrdinalIgnoreCase);
            int maxDepth = context.request.limits.maxHierarchyDepth > 0 ? context.request.limits.maxHierarchyDepth : 16;
            var records = new List<ComparisonObjectRecord>();
            foreach (GameObject item in TraverseHierarchy(selected))
            {
                int depth = GetRelativeDepth(selected.transform, item.transform);
                if (!subtree && depth > 0 || depth > maxDepth)
                {
                    continue;
                }

                BudgetState budget = new BudgetState(context.request.limits, context);
                records.Add(new ComparisonObjectRecord
                {
                    relativeIndexedPath = GetRelativeIndexedPath(selected.transform, item.transform),
                    details = CreateObjectDetails(item, containerPath, containerGuid, budget, query)
                });
            }

            return new TargetCapture
            {
                summary = new ComparisonTargetSummary
                {
                    containerPath = containerPath,
                    globalObjectId = GetStableId(selected, containerGuid),
                    hierarchyPath = GetHierarchyPath(selected.transform),
                    indexedPath = GetSiblingIndexPath(selected.transform),
                    name = selected.name
                },
                records = records
            };
        }

        private static ObjectReferenceInfo CreateReferenceForObject(Object value, string containerGuid)
        {
            if (value == null)
            {
                return null;
            }

            string assetPath = AssetDatabase.GetAssetPath(value);
            GameObject gameObject = value as GameObject;
            if (gameObject == null && value is Component component)
            {
                gameObject = component.gameObject;
            }

            return new ObjectReferenceInfo
            {
                name = value.name,
                type = value.GetType().FullName,
                assetPath = assetPath,
                guid = string.IsNullOrEmpty(assetPath) ? string.Empty : AssetDatabase.AssetPathToGUID(assetPath),
                globalObjectId = GetStableId(value, containerGuid),
                hierarchyPath = gameObject == null ? string.Empty : GetHierarchyPath(gameObject.transform),
                indexedPath = gameObject == null ? string.Empty : GetSiblingIndexPath(gameObject.transform)
            };
        }

        private static List<ComparisonDifference> CompareCaptures(TargetCapture left, TargetCapture right, RequestQuery query)
        {
            bool complete = IsCompleteProjection(query);
            var differences = new List<ComparisonDifference>();
            var leftByPath = left.records.ToDictionary(record => record.relativeIndexedPath, StringComparer.Ordinal);
            var rightByPath = right.records.ToDictionary(record => record.relativeIndexedPath, StringComparer.Ordinal);
            foreach (string relativePath in leftByPath.Keys.Union(rightByPath.Keys).OrderBy(value => value, StringComparer.Ordinal))
            {
                ComparisonObjectRecord leftRecord = leftByPath.ContainsKey(relativePath) ? leftByPath[relativePath] : null;
                ComparisonObjectRecord rightRecord = rightByPath.ContainsKey(relativePath) ? rightByPath[relativePath] : null;
                if (leftRecord == null || rightRecord == null)
                {
                    AddDifference(differences, "hierarchy", relativePath, leftRecord == null ? "added" : "removed", leftRecord == null ? string.Empty : leftRecord.details.name, rightRecord == null ? string.Empty : rightRecord.details.name);
                    continue;
                }

                CompareObjectDetails(differences, relativePath, leftRecord.details, rightRecord.details, query, complete);
            }

            return differences;
        }

        private static void CompareObjectDetails(List<ComparisonDifference> differences, string path, ObjectDetailsResult left, ObjectDetailsResult right, RequestQuery query, bool complete)
        {
            string prefix = string.IsNullOrEmpty(path) ? string.Empty : path + ".";
            if (ShouldCompare(query, "hierarchy") || complete)
            {
                CompareValue(differences, "hierarchy", prefix + "name", left.name, right.name);
                CompareValue(differences, "hierarchy", prefix + "activeSelf", left.activeSelf.ToString(), right.activeSelf.ToString());
                CompareValue(differences, "hierarchy", prefix + "layer", left.layer.ToString(CultureInfo.InvariantCulture), right.layer.ToString(CultureInfo.InvariantCulture));
            }

            var leftComponents = left.components ?? new ComponentDetails[0];
            var rightComponents = right.components ?? new ComponentDetails[0];
            int count = Math.Max(leftComponents.Length, rightComponents.Length);
            for (int index = 0; index < count; index++)
            {
                ComponentDetails leftComponent = index < leftComponents.Length ? leftComponents[index] : null;
                ComponentDetails rightComponent = index < rightComponents.Length ? rightComponents[index] : null;
                string componentPath = prefix + "components[" + index.ToString(CultureInfo.InvariantCulture) + "]";
                if (leftComponent == null || rightComponent == null)
                {
                    AddDifference(differences, "components", componentPath, leftComponent == null ? "added" : "removed", leftComponent == null ? string.Empty : leftComponent.componentType, rightComponent == null ? string.Empty : rightComponent.componentType);
                    continue;
                }

                if (ShouldCompare(query, "components") || complete)
                {
                    CompareValue(differences, "components", componentPath + ".type", leftComponent.componentType, rightComponent.componentType);
                    CompareValue(differences, "components", componentPath + ".enabled", leftComponent.enabled.ToString(), rightComponent.enabled.ToString());
                }

                if (ShouldCompare(query, "transform") || ShouldCompare(query, "physics") || ShouldCompare(query, "rendering") || complete)
                {
                    string category = ProjectionCategory(leftComponent.projection, rightComponent.projection);
                    if (complete || ShouldCompare(query, category))
                    {
                        CompareProjectionValues(differences, category, componentPath, leftComponent.projection, rightComponent.projection);
                    }
                }

                if (ShouldCompare(query, "serializedFields") || ShouldCompare(query, "references") || complete)
                {
                    CompareSerializedFields(differences, componentPath, leftComponent.serializedFields, rightComponent.serializedFields, query, complete);
                }

                if (ShouldCompare(query, "events") || complete)
                {
                    CompareEvents(differences, componentPath, leftComponent.unityEvents, rightComponent.unityEvents);
                }
            }

            if (ShouldCompare(query, "prefabOverrides") || complete)
            {
                string leftOverrides = string.Join(";", (left.prefabOverrides ?? new PrefabOverrideInfo[0]).Select(item => item.propertyPath + "=" + item.value + ReferenceSuffix(item.reference)).ToArray());
                string rightOverrides = string.Join(";", (right.prefabOverrides ?? new PrefabOverrideInfo[0]).Select(item => item.propertyPath + "=" + item.value + ReferenceSuffix(item.reference)).ToArray());
                CompareValue(differences, "prefabOverrides", prefix + "overrides", leftOverrides, rightOverrides);
            }
        }

        private static string ProjectionCategory(Projection left, Projection right)
        {
            string kind = left == null ? string.Empty : left.kind;
            if (string.IsNullOrEmpty(kind) && right != null)
            {
                kind = right.kind;
            }

            if (kind == "transform" || kind == "rectTransform") return "transform";
            if (kind == "physics" || kind == "physics2D") return "physics";
            if (kind == "renderer") return "rendering";
            return "components";
        }

        private static void CompareProjectionValues(List<ComparisonDifference> differences, string category, string path, Projection left, Projection right)
        {
            var leftValues = (left == null || left.values == null ? new ProjectionValue[0] : left.values).ToDictionary(value => value.name, value => value.value, StringComparer.Ordinal);
            var rightValues = (right == null || right.values == null ? new ProjectionValue[0] : right.values).ToDictionary(value => value.name, value => value.value, StringComparer.Ordinal);
            foreach (string name in leftValues.Keys.Union(rightValues.Keys).OrderBy(value => value, StringComparer.Ordinal))
            {
                CompareValue(differences, category, path + "." + name, leftValues.ContainsKey(name) ? leftValues[name] : string.Empty, rightValues.ContainsKey(name) ? rightValues[name] : string.Empty);
            }
        }

        private static void CompareSerializedFields(List<ComparisonDifference> differences, string path, SerializedField[] left, SerializedField[] right, RequestQuery query, bool complete)
        {
            IEnumerable<SerializedField> leftFields = left ?? new SerializedField[0];
            IEnumerable<SerializedField> rightFields = right ?? new SerializedField[0];
            if (!complete && ShouldCompare(query, "references") && !ShouldCompare(query, "serializedFields"))
            {
                leftFields = leftFields.Where(field => field.reference != null);
                rightFields = rightFields.Where(field => field.reference != null);
            }

            var leftValues = leftFields.ToDictionary(value => value.path, value => value, StringComparer.Ordinal);
            var rightValues = rightFields.ToDictionary(value => value.path, value => value, StringComparer.Ordinal);
            foreach (string fieldPath in leftValues.Keys.Union(rightValues.Keys).OrderBy(value => value, StringComparer.Ordinal))
            {
                SerializedField leftField = leftValues.ContainsKey(fieldPath) ? leftValues[fieldPath] : null;
                SerializedField rightField = rightValues.ContainsKey(fieldPath) ? rightValues[fieldPath] : null;
                string leftValue = leftField == null ? string.Empty : leftField.value + ReferenceSuffix(leftField.reference);
                string rightValue = rightField == null ? string.Empty : rightField.value + ReferenceSuffix(rightField.reference);
                string category = !complete && ShouldCompare(query, "references") && !ShouldCompare(query, "serializedFields") ? "references" : "serializedFields";
                CompareValue(differences, category, path + "." + fieldPath, leftValue, rightValue);
            }
        }

        private static string ReferenceSuffix(ObjectReferenceInfo reference)
        {
            return reference == null ? string.Empty : "|reference=" + reference.globalObjectId + "|asset=" + reference.assetPath;
        }

        private static void CompareEvents(List<ComparisonDifference> differences, string path, UnityEventListener[] left, UnityEventListener[] right)
        {
            string leftValue = string.Join(";", (left ?? new UnityEventListener[0]).Select(listener => listener.eventPath + "|" + listener.method + "|" + listener.mode + "|" + (listener.target == null ? string.Empty : listener.target.globalObjectId)).ToArray());
            string rightValue = string.Join(";", (right ?? new UnityEventListener[0]).Select(listener => listener.eventPath + "|" + listener.method + "|" + listener.mode + "|" + (listener.target == null ? string.Empty : listener.target.globalObjectId)).ToArray());
            CompareValue(differences, "events", path + ".listeners", leftValue, rightValue);
        }

        private static bool ShouldCompare(RequestQuery query, string category)
        {
            return IncludesProjection(query, category);
        }

        private static void CompareValue(List<ComparisonDifference> differences, string category, string path, string left, string right)
        {
            if (!string.Equals(left ?? string.Empty, right ?? string.Empty, StringComparison.Ordinal))
            {
                AddDifference(differences, category, path, "changed", left ?? string.Empty, right ?? string.Empty);
            }
        }

        private static void AddDifference(List<ComparisonDifference> differences, string category, string path, string kind, string left, string right)
        {
            differences.Add(new ComparisonDifference { category = category, path = path, kind = kind, leftValue = left, rightValue = right });
        }

        private static void ExportReferenceSearch(OperationContext context, Scene scene)
        {
            RequestQuery query = context.request.query;
            Object targetAsset = null;
            GameObject targetObject = null;
            string targetAssetPath = NormalizeAssetPath(query.targetAssetPath);
            if (!string.IsNullOrEmpty(targetAssetPath))
            {
                if (!IsAssetsPath(targetAssetPath))
                {
                    throw new AgentRequestException("invalid_asset_path", "targetAssetPath must be an Assets/... path.");
                }

                targetAsset = AssetDatabase.LoadMainAssetAtPath(targetAssetPath);
                if (targetAsset == null)
                {
                    throw new AgentRequestException("target_not_found", "Could not load targetAssetPath: " + targetAssetPath);
                }
            }
            else if (!string.IsNullOrEmpty(query.targetGlobalObjectId))
            {
                targetObject = ResolveObject(TraverseScene(scene).ToList(), new RequestQuery { globalObjectId = query.targetGlobalObjectId }, AssetDatabase.AssetPathToGUID(scene.path));
            }
            else
            {
                throw new AgentRequestException("missing_reference_target", "Set targetAssetPath or targetGlobalObjectId.");
            }

            int maxResults = GetMaxResults(context.request.limits);
            int maxNodes = context.request.limits.maxSerializedNodes > 0 ? context.request.limits.maxSerializedNodes : DefaultMaxSerializedNodes;
            int scannedNodes = 0;
            int matchCount = 0;
            bool partial = false;
            var returned = new List<ReferenceMatch>();
            string sceneGuid = AssetDatabase.AssetPathToGUID(scene.path);
            foreach (GameObject owner in TraverseScene(scene))
            {
                foreach (Component component in owner.GetComponents<Component>())
                {
                    if (component == null || (!string.IsNullOrEmpty(query.componentTypeContains) && !TypeContains(component, query.componentTypeContains)))
                    {
                        continue;
                    }

                    var serializedObject = new SerializedObject(component);
                    SerializedProperty property = serializedObject.GetIterator();
                    bool enterChildren = true;
                    while (property.NextVisible(enterChildren))
                    {
                        enterChildren = true;
                        scannedNodes++;
                        if (scannedNodes > maxNodes)
                        {
                            partial = true;
                            break;
                        }

                        if (property.propertyType != SerializedPropertyType.ObjectReference || property.objectReferenceValue == null
                            || (!string.IsNullOrEmpty(query.fieldPathContains) && property.propertyPath.IndexOf(query.fieldPathContains, StringComparison.OrdinalIgnoreCase) < 0)
                            || !ReferenceTargetMatches(property.objectReferenceValue, targetAsset, targetObject))
                        {
                            continue;
                        }

                        matchCount++;
                        if (returned.Count < maxResults)
                        {
                            returned.Add(new ReferenceMatch
                            {
                                ownerGlobalObjectId = GetStableId(owner, sceneGuid),
                                ownerHierarchyPath = GetHierarchyPath(owner.transform),
                                ownerIndexedPath = GetSiblingIndexPath(owner.transform),
                                componentType = component.GetType().FullName,
                                fieldPath = property.propertyPath,
                                referenced = CreateReference(property, sceneGuid)
                            });
                        }
                    }

                    if (partial) break;
                }

                if (partial) break;
            }

            var result = new ReferenceSearchResult
            {
                schemaVersion = SchemaVersion,
                exporterVersion = ExporterVersion,
                scenePath = scene.path,
                targetAssetPath = targetAssetPath,
                targetGlobalObjectId = targetObject == null ? string.Empty : GetStableId(targetObject, sceneGuid),
                matches = returned.ToArray()
            };
            string path = RegisterResult(context, "references.json");
            AtomicWriteJson(path, result, false);
            context.response.counts.scanned = Math.Min(scannedNodes, maxNodes);
            context.response.counts.matched = matchCount;
            context.response.counts.returned = returned.Count;
            context.response.counts.omitted = partial ? 0 : matchCount - returned.Count;
            context.response.counts.hasMore = partial;
            if (partial)
            {
                context.Warn("Reference scan stopped at maxSerializedNodes; omitted count is unknown and hasMore is true.");
            }
            else if (matchCount > returned.Count)
            {
                context.Warn("Reference results were truncated by maxResults.");
            }
        }

        private static bool ReferenceTargetMatches(Object referenced, Object asset, GameObject gameObject)
        {
            if (asset != null)
            {
                return referenced == asset || AssetDatabase.GetAssetPath(referenced) == AssetDatabase.GetAssetPath(asset);
            }

            if (referenced == gameObject)
            {
                return true;
            }

            Component component = referenced as Component;
            return component != null && component.gameObject == gameObject;
        }

        private sealed class BudgetState
        {
            private readonly int maxNodes;
            private int usedNodes;
            public readonly int MaxDepth;
            public readonly int MaxArrayElements;
            public readonly int MaxStringLength;
            public readonly OperationContext Context;
            public bool HasMore { get; private set; }

            public BudgetState(RequestLimits limits, OperationContext context)
            {
                limits = limits ?? new RequestLimits();
                maxNodes = limits.maxSerializedNodes > 0 ? limits.maxSerializedNodes : DefaultMaxSerializedNodes;
                MaxDepth = limits.maxNestingDepth > 0 ? limits.maxNestingDepth : DefaultMaxNestingDepth;
                MaxArrayElements = limits.maxArrayElements > 0 ? limits.maxArrayElements : DefaultMaxArrayElements;
                MaxStringLength = limits.maxStringLength > 0 ? limits.maxStringLength : DefaultMaxStringLength;
                Context = context;
            }

            public bool TryConsumeNode()
            {
                if (usedNodes >= maxNodes)
                {
                    MarkMore("The global serialized-node budget was exhausted.");
                    return false;
                }

                usedNodes++;
                return true;
            }

            public void MarkMore(string warning)
            {
                HasMore = true;
                Context.Warn(warning);
            }

            public LimitsResult Snapshot()
            {
                return new LimitsResult
                {
                    maxSerializedNodes = maxNodes,
                    serializedNodesUsed = usedNodes,
                    maxNestingDepth = MaxDepth,
                    maxArrayElements = MaxArrayElements,
                    maxStringLength = MaxStringLength,
                    hasMore = HasMore
                };
            }
        }

        [Serializable] private sealed class EditorStatusResult { public string schemaVersion; public string exporterVersion; public string capturedAtUtc; public string editorSessionId; public int editorProcessId; public string projectPath; public string unityVersion; public bool isCompiling; public bool isUpdating; public bool isPlaying; public bool isPaused; public string activeScenePath; public bool activeSceneIsDirty; }
        [Serializable] private sealed class RefreshResult { public string schemaVersion; public string exporterVersion; public string requestedAtUtc; public bool compilationRequested; }
        [Serializable] private sealed class SceneObjectIndexLine { public string schemaVersion; public string exporterVersion; public string recordType; public string sceneGuid; public string scenePath; public string globalObjectId; public string hierarchyPath; public string indexedPath; public string parentGlobalObjectId; public string name; public bool activeSelf; public bool activeInHierarchy; public int childCount; public int descendantCount; public string[] componentTypes; public string prefabSourcePath; }
        [Serializable] private sealed class SceneComponentIndexLine { public string schemaVersion; public string exporterVersion; public string recordType; public string sceneGuid; public string scenePath; public string ownerGlobalObjectId; public string ownerHierarchyPath; public string ownerIndexedPath; public string componentGlobalObjectId; public string componentType; public string scriptPath; public bool hasEnabledState; public bool enabled; public string prefabSourcePath; }
        [Serializable] private sealed class AssetIndexLine { public string schemaVersion; public string exporterVersion; public string recordType; public string guid; public string assetPath; public string mainType; public string scriptClass; public string scriptKind; public string[] labels; }
        [Serializable] private sealed class PrefabObjectIndexLine { public string schemaVersion; public string exporterVersion; public string recordType; public string prefabGuid; public string prefabPath; public string globalObjectId; public string hierarchyPath; public string indexedPath; public string parentGlobalObjectId; public string name; public bool activeSelf; public int childCount; public int descendantCount; public string[] componentTypes; }
        [Serializable] private sealed class ObjectDetailsResult { public string schemaVersion; public string exporterVersion; public string containerPath; public string globalObjectId; public string hierarchyPath; public string indexedPath; public string name; public bool activeSelf; public bool activeInHierarchy; public string tag; public int layer; public string prefabSourcePath; public int childCount; public ComponentDetails[] components; public PrefabOverrideInfo[] prefabOverrides; public LimitsResult limits; }
        [Serializable] private sealed class ComponentDetails { public string componentGlobalObjectId; public string componentType; public string scriptPath; public bool hasEnabledState; public bool enabled; public Projection projection; public SerializedField[] summaryFields; public SerializedField[] serializedFields; public UnityEventListener[] unityEvents; public string[] notes; }
        [Serializable] private sealed class Projection { public string kind; public ProjectionValue[] values; }
        [Serializable] private sealed class ProjectionValue { public string name; public string value; }
        [Serializable] private sealed class SerializedField { public string path; public string displayName; public string type; public int depth; public string value; public ObjectReferenceInfo reference; public int originalArraySize; public int returnedArrayElements; public int omittedArrayElements; }
        [Serializable] private sealed class ObjectReferenceInfo { public string name; public string type; public string assetPath; public string guid; public string globalObjectId; public string hierarchyPath; public string indexedPath; }
        [Serializable] private sealed class UnityEventListener { public string eventPath; public ObjectReferenceInfo target; public string component; public string method; public string mode; public string argument; }
        [Serializable] private sealed class PrefabOverrideInfo { public string targetType; public string propertyPath; public string value; public ObjectReferenceInfo reference; }
        [Serializable] private sealed class AssetDetailsResult { public string schemaVersion; public string exporterVersion; public string assetPath; public string guid; public string name; public string type; public string[] labels; public SerializedField[] summaryFields; public SerializedField[] serializedFields; public string[] notes; public LimitsResult limits; }
        [Serializable] private sealed class LimitsResult { public int maxSerializedNodes; public int serializedNodesUsed; public int maxNestingDepth; public int maxArrayElements; public int maxStringLength; public bool hasMore; }
        [Serializable] private sealed class ReferenceMatch { public string ownerGlobalObjectId; public string ownerHierarchyPath; public string ownerIndexedPath; public string componentType; public string fieldPath; public ObjectReferenceInfo referenced; }
        [Serializable] private sealed class ReferenceSearchResult { public string schemaVersion; public string exporterVersion; public string scenePath; public string targetAssetPath; public string targetGlobalObjectId; public ReferenceMatch[] matches; }
        [Serializable] private sealed class ComponentSearchResult { public string schemaVersion; public string exporterVersion; public string containerPath; public string rootGlobalObjectId; public string rootHierarchyPath; public string rootIndexedPath; public string[] componentTypes; public string scope; public ComponentSearchMatch[] matches; }
        [Serializable] private sealed class ComponentSearchMatch { public string globalObjectId; public string componentGlobalObjectId; public string hierarchyPath; public string indexedPath; public string relativeIndexedPath; public string name; public bool activeSelf; public bool activeInHierarchy; public int layer; public string componentType; public int componentOrdinal; public bool hasEnabledState; public bool enabled; public Projection projection; }
        [Serializable] private sealed class ObjectComparisonResult { public string schemaVersion; public string exporterVersion; public string scope; public ComparisonTargetSummary left; public ComparisonTargetSummary right; public ComparisonDifference[] differences; }
        [Serializable] private sealed class ComparisonTargetSummary { public string containerPath; public string globalObjectId; public string hierarchyPath; public string indexedPath; public string name; }
        [Serializable] private sealed class ComparisonDifference { public string category; public string path; public string kind; public string leftValue; public string rightValue; }
        private sealed class TargetCapture { public ComparisonTargetSummary summary; public List<ComparisonObjectRecord> records; }
        private sealed class ComparisonObjectRecord { public string relativeIndexedPath; public ObjectDetailsResult details; }
    }
}
#endif
