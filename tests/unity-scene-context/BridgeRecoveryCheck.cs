using System;
using System.IO;
using System.Reflection;
using AgentContext.Editor;
using UnityEditor;
using UnityEngine;
public static class BridgeRecoveryCheck {
    static int checks;
    static readonly Type Exporter = typeof(AgentSceneSnapshotExporter);
    static void Check(bool ok, string message) { if (!ok) throw new Exception(message); checks++; }
    static void Poll() { Exporter.GetField("nextHealthWriteTime", BindingFlags.NonPublic | BindingFlags.Static).SetValue(null, 0d); Exporter.GetMethod("WatchForAgentContextRequests", BindingFlags.NonPublic | BindingFlags.Static).Invoke(null, null); }
    public static void Run() {
        try {
            string context = Path.Combine(Directory.GetParent(Application.dataPath).FullName, "Library/AgentContext");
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
            File.WriteAllText(Path.Combine(context, "bridge-check-result.txt"), "Passed " + checks + " Unity Editor recovery assertions");
            Debug.Log("Passed " + checks + " Unity Editor recovery assertions");
            EditorApplication.Exit(0);
        } catch (Exception e) { Debug.LogException(e); EditorApplication.Exit(1); }
    }
}
