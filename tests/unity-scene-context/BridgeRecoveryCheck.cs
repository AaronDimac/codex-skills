using System;
using System.Collections;
using System.IO;
using System.Reflection;
using AgentContext.Editor;
using UnityEditor;
using UnityEngine;
public static class BridgeRecoveryCheck {
    static int checks;
    static readonly Type Exporter = typeof(AgentSceneSnapshotExporter);
    static string context;
    static DateTime clientDeadline;
    static void AwaitClient() {
        try {
            if (DateTime.UtcNow > clientDeadline) throw new Exception("External bridge client timed out");
            if (EditorApplication.isCompiling || EditorApplication.isUpdating) return;
            string ready = Path.Combine(context, "client-check-ready.txt");
            if (!File.Exists(ready)) File.WriteAllText(ready, "ready");
            if (!File.Exists(Path.Combine(context, "client-check-complete.txt"))) return;
            Check(!EditorApplication.isPlaying, "Client queries must leave Play mode unchanged");
            Check(!File.Exists(Path.Combine(Application.dataPath, "DependencyFreeFixture.unity")), "Client queries must not save the fixture scene");
            File.WriteAllText(Path.Combine(context, "bridge-check-result.txt"), "Passed " + checks + " Unity Editor recovery assertions and external dependency-free client queries");
            EditorApplication.update -= AwaitClient;
            EditorApplication.Exit(0);
        } catch (Exception e) { EditorApplication.update -= AwaitClient; Debug.LogException(e); EditorApplication.Exit(1); }
    }
    static void Check(bool ok, string message) { if (!ok) throw new Exception(message); checks++; }
    static object Field(object value, string name) { return value.GetType().GetField(name).GetValue(value); }
    static void CheckUnityEvents(GameObject target) {
        var fixture = ScriptableObject.CreateInstance<BridgeEventFixture>();
        var audio = target.AddComponent<AudioSource>();
        var secondAudio = target.AddComponent<AudioSource>();
        try {
            UnityEditor.Events.UnityEventTools.AddVoidPersistentListener(fixture.clicked, secondAudio.Play);
            UnityEditor.Events.UnityEventTools.AddVoidPersistentListener(fixture.clicked, secondAudio.Stop);
            var budgetType = Exporter.GetNestedType("BudgetState", BindingFlags.NonPublic);
            var budget = Activator.CreateInstance(budgetType, new object[] { null, null });
            var summaries = (IEnumerable)Exporter.GetMethod("ExtractUnityEventSummaries", BindingFlags.NonPublic | BindingFlags.Static).Invoke(null, new object[] { fixture, "", budget });
            int index = 0;
            foreach (var summary in summaries) {
                Check((int)Field(summary, "listenerIndex") == index++, "Compact events preserve listener indices");
                Check((string)Field(summary, "targetName") == target.name && (string)Field(summary, "targetHierarchyPath") == target.name
                    && !string.IsNullOrEmpty((string)Field(summary, "targetIndexedPath")) && (int)Field(summary, "targetComponentOrdinal") == 1,
                    "Compact events identify the exact target component");
            }
            Check(index == 2, "Compact events include both persistent listeners");
            var receiver = target.GetComponent<BridgeFieldFixture>();
            UnityEditor.Events.UnityEventTools.AddVoidPersistentListener(fixture.clicked, receiver.Receive);
            summaries = (IEnumerable)Exporter.GetMethod("ExtractUnityEventSummaries", BindingFlags.NonPublic | BindingFlags.Static).Invoke(null, new object[] { fixture, "", budget });
            int receiverChecks = 0;
            foreach (var summary in summaries) {
                string scriptPath = (string)Field(summary, "targetScriptPath");
                Check((int)Field(summary, "listenerIndex") == 2 ? scriptPath == "Assets/BridgeFieldFixture.cs" : string.IsNullOrEmpty(scriptPath),
                    "Compact events identify the receiver script only for MonoBehaviour targets");
                receiverChecks++;
            }
            Check(receiverChecks == 3, "Compact events include the managed receiver");
            UnityEditor.Events.UnityEventTools.RemovePersistentListener(fixture.clicked, 2);
            var extract = Exporter.GetMethod("ExtractUnityEvents", BindingFlags.NonPublic | BindingFlags.Static);
            var left = extract.Invoke(null, new object[] { fixture, "", budget });
            UnityEditor.Events.UnityEventTools.RemovePersistentListener(fixture.clicked, 1);
            UnityEditor.Events.UnityEventTools.AddVoidPersistentListener(fixture.clicked, secondAudio.Pause);
            var right = extract.Invoke(null, new object[] { fixture, "", budget });
            var compare = Exporter.GetMethod("CompareEvents", BindingFlags.NonPublic | BindingFlags.Static);
            var differences = (IList)Activator.CreateInstance(compare.GetParameters()[0].ParameterType);
            compare.Invoke(null, new object[] { differences, "fixture", left.GetType().GetMethod("ToArray").Invoke(left, null), right.GetType().GetMethod("ToArray").Invoke(right, null) });
            Check(differences.Count == 1 && (string)Field(differences[0], "path") == "fixture.events[clicked].listeners[1]"
                && (string)Field(differences[0], "kind") == "modified", "Event comparison reports only the changed listener");
        } finally {
            UnityEngine.Object.DestroyImmediate(fixture);
            UnityEngine.Object.DestroyImmediate(secondAudio);
            UnityEngine.Object.DestroyImmediate(audio);
        }
    }
    static void Poll() { Exporter.GetField("nextHealthWriteTime", BindingFlags.NonPublic | BindingFlags.Static).SetValue(null, 0d); Exporter.GetMethod("WatchForAgentContextRequests", BindingFlags.NonPublic | BindingFlags.Static).Invoke(null, null); }
    const BindingFlags PrivateStatic = BindingFlags.NonPublic | BindingFlags.Static;
    static string ResponsePath(string id) { return Path.Combine(context, "Responses", id + ".response.json"); }
    static string Inspect(string id, string name, bool keep = false) {
        string json = "{\"schemaVersion\":\"3.0\",\"requestId\":\"" + id + "\",\"operation\":\"findObjects\",\"query\":{\"objectName\":\"" +
            name + "\"},\"limits\":{},\"keepArtifacts\":" + (keep ? "true" : "false") + "}";
        object request = JsonUtility.FromJson(json, Exporter.GetNestedType("RequestEnvelope", BindingFlags.NonPublic));
        Exporter.GetMethod("ProcessEnvelope", PrivateStatic).Invoke(null, new object[] { request, ResponsePath(id) });
        string response = File.ReadAllText(ResponsePath(id));
        object parsed = JsonUtility.FromJson(response, Exporter.GetNestedType("ResponseEnvelope", BindingFlags.NonPublic));
        Check((bool)Field(parsed, "success"), "Inspection failed: " + id);
        return (string)Field(parsed, "provenance");
    }

    static void CheckLiveCache(GameObject target) {
        var results = (IDictionary)Exporter.GetField("LiveResults", PrivateStatic).GetValue(null);
        results.Clear();
        var requestType = Exporter.GetNestedType("RequestEnvelope", BindingFlags.NonPublic);
        var active = Exporter.GetMethod("UsesActiveScene", PrivateStatic);
        var search = JsonUtility.FromJson("{\"operation\":\"referenceSearch\",\"query\":{\"targetAssetPath\":\"Assets/Target.asset\"}}", requestType);
        var comparison = JsonUtility.FromJson("{\"operation\":\"compareObjects\",\"query\":{\"left\":{\"objectName\":\"A\"},\"right\":{\"assetPath\":\"Assets/B.prefab\"}}}", requestType);
        Check((bool)active.Invoke(null, new[] { search }), "Reference search tracks the scene as well as its target asset");
        Check((bool)active.Invoke(null, new[] { comparison }), "A mixed comparison tracks the implicit scene");
        Check(Inspect("owner", target.name) == "live", "Cold query");
        Check(Inspect("repeat", target.name) == "cached", "Exact repeat");
        foreach (object entry in results.Values) {
            var created = entry.GetType().GetField("created", BindingFlags.NonPublic | BindingFlags.Instance);
            created.SetValue(entry, EditorApplication.timeSinceStartup - 301);
        }
        Check(Inspect("expired", target.name) == "live", "A hit must not extend the original lifetime");
        target.transform.position += Vector3.right;
        Check(Inspect("edited", target.name) == "live", "Unsaved changes must invalidate the result");
        target.transform.position -= Vector3.right;
        for (int i = 0; i < 33; i++) Inspect("fill" + i, "Lookup" + i);
        Check(results.Count == 32, "Bounded session index");
        Check(Inspect("evicted", "Lookup0") == "live", "Old entries must be evicted");
        Check(Inspect("retained", target.name, true) == "live", "Explicit history owns independent output");

        string owner = ResponsePath("owner");
        string result = Path.Combine(context, "Results", "owner.find-objects.jsonl");
        string custom = Path.Combine(context, "Results", "user-notes.json");
        File.WriteAllText(custom, "{}");
        var retire = Exporter.GetMethod("RetireResponse", PrivateStatic);
        foreach (string id in new[] { "repeat", "retained" }) {
            File.SetLastWriteTimeUtc(ResponsePath(id), DateTime.UtcNow.AddHours(-1));
            retire.Invoke(null, new object[] { ResponsePath(id) });
        }
        Check(!File.Exists(ResponsePath("repeat")) && File.Exists(result), "Retiring a hit preserves the shared output");
        Check(File.Exists(ResponsePath("retained")), "Explicit history survives automatic cleanup");
        File.SetLastWriteTimeUtc(owner, DateTime.UtcNow.AddHours(-1));
        using (File.Open(result, FileMode.Open, FileAccess.Read, FileShare.Read)) {
            try { retire.Invoke(null, new object[] { owner }); }
            catch (TargetInvocationException e) when (e.InnerException is IOException) { }
            Check(File.Exists(owner) && File.Exists(result), "A reader protects the group");
        }
        Exporter.GetField("nextSweepTime", PrivateStatic).SetValue(null, 0d);
        for (int i = 0; i < 60 && File.Exists(owner); i++)
            Exporter.GetMethod("RetireIdleArtifacts", PrivateStatic).Invoke(null, null);
        Check(!File.Exists(owner) && !File.Exists(result) && File.Exists(custom), "Idle cleanup removes only expired generated files");
        results.Clear();
    }

    public static void Run() {
        try {
            bool windows = Application.platform == RuntimePlatform.WindowsEditor;
            var comparer = (StringComparer)Exporter.GetProperty("FilePathComparer", BindingFlags.NonPublic | BindingFlags.Static).GetValue(null);
            Check(comparer.Equals("Assets/Case.asset", "Assets/case.asset") == windows, "Artifact path equality must match the platform policy");
            var projectIdentity = Exporter.GetMethod("NormalizeProjectIdentity", BindingFlags.NonPublic | BindingFlags.Static);
            string upper = (string)projectIdentity.Invoke(null, new object[] { Path.Combine(Application.dataPath, "Case") });
            string lower = (string)projectIdentity.Invoke(null, new object[] { Path.Combine(Application.dataPath, "case") });
            Check((upper == lower) == windows, "Project identities must preserve Unix path case");
            context = Path.Combine(Directory.GetParent(Application.dataPath).FullName, "Library/AgentContext");
            string ready = Path.Combine(context, "exporter-ready.json");
            AgentSceneSnapshotExporter.RepairBridgeFromMenu();
            Check(File.Exists(ready), "Repair must create readiness");
            string original = File.ReadAllText(ready);
            Check(original.Contains("heartbeatAtUtc"), "Readiness must include heartbeat");
            File.Delete(ready); Poll();
            Check(File.Exists(ready), "Polling must repair deleted readiness");
            File.WriteAllText(ready, "broken"); Poll();
            Check(File.ReadAllText(ready).Contains("editorSessionId"), "Polling must repair malformed readiness");
            using (var locked = new FileStream(ready, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) {
                Poll(); // Failure must be contained, not poison the update callback.
                Check(true, "Readiness write failure must not escape polling");
            }
            File.Delete(ready); Poll();
            Check(File.Exists(ready), "Polling must recover after a transient write failure");
            var schedule = Exporter.GetField("nextRequestPollTime", BindingFlags.NonPublic | BindingFlags.Static);
            schedule.SetValue(null, double.MaxValue);
            AgentSceneSnapshotExporter.RepairBridgeFromMenu();
            Check((double)schedule.GetValue(null) == 0d, "Manual repair must reset polling schedule");
            Check(!EditorApplication.isPlaying, "Repair must not enter Play mode");
            var target = new GameObject("DependencyFreeFixture");
            target.transform.position = new Vector3(1, 2, 3);
            target.AddComponent<BoxCollider>();
            target.AddComponent<BridgeFieldFixture>();
            CheckUnityEvents(target);
            CheckLiveCache(target);
            // A script-only project may never start import workers on its own.
            EditorSettings.refreshImportMode = AssetDatabase.RefreshImportMode.OutOfProcessPerQueue;
            AssetDatabase.RefreshSettings();
            AssetDatabase.DesiredWorkerCount = 1;
            AssetDatabase.ForceToDesiredWorkerCount();
            clientDeadline = DateTime.UtcNow.AddSeconds(300);
            EditorApplication.update += AwaitClient;
        } catch (Exception e) { Debug.LogException(e); EditorApplication.Exit(1); }
    }
}

public sealed class BridgeEventFixture : ScriptableObject {
    public UnityEngine.Events.UnityEvent clicked = new UnityEngine.Events.UnityEvent();
}

// Runs in Unity's real background import processes, independently of the main
// Editor client test. A worker must not publish its PID or attach bridge work.
[InitializeOnLoad]
public static class ImportWorkerBridgeCheck {
    [Serializable] private sealed class ReadyIdentity { public int editorProcessId; }
    static ImportWorkerBridgeCheck() {
        var method = typeof(AssetDatabase).GetMethod("IsAssetImportWorkerProcess", BindingFlags.Public | BindingFlags.Static);
        if (method == null || !(bool)method.Invoke(null, null)) return;
        try {
            string project = Directory.GetParent(Application.dataPath).FullName;
            string ready = Path.Combine(project, "Library/AgentContext/exporter-ready.json");
            Type exporter = typeof(AgentSceneSnapshotExporter);
            AgentSceneSnapshotExporter.RepairBridgeFromMenu();
            exporter.GetMethod("RefreshBridgeHealth", BindingFlags.NonPublic | BindingFlags.Static).Invoke(null, new object[] { true });
            exporter.GetMethod("WatchForAgentContextRequests", BindingFlags.NonPublic | BindingFlags.Static).Invoke(null, null);
            int pid = System.Diagnostics.Process.GetCurrentProcess().Id;
            if (File.Exists(ready) && JsonUtility.FromJson<ReadyIdentity>(File.ReadAllText(ready)).editorProcessId == pid)
                throw new Exception("Import worker published exporter readiness");
            string directory = Path.Combine(project, "Library/WorkerBridgeChecks");
            Directory.CreateDirectory(directory);
            File.WriteAllText(Path.Combine(directory, pid + ".passed"), "Worker initialization, repair, health and polling left main Editor readiness intact");
        } catch (Exception e) { Debug.LogException(e); }
    }
}
