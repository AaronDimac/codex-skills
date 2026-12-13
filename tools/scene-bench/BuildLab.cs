using UnityEngine;
using UnityEditor;
using UnityEditor.SceneManagement;

// Run only in a new empty project. Remove this generator before collecting evidence.
public static class BuildLab
{
    public static void Create()
    {
        var scene = EditorSceneManager.NewScene(NewSceneSetup.EmptyScene);
        var dock = new GameObject("Dock");
        var gate = new GameObject("Gate");
        gate.transform.SetParent(dock.transform);
        gate.AddComponent<BoxCollider>().enabled = false;
        var light = new GameObject("Lamp");
        light.AddComponent<Light>().intensity = 3;
        var bulb = PrefabUtility.SaveAsPrefabAsset(light, "Assets/Lamp.prefab");
        Object.DestroyImmediate(light);
        var unit = new GameObject("Module");
        var child = (GameObject)PrefabUtility.InstantiatePrefab(bulb);
        child.transform.SetParent(unit.transform);
        var module = PrefabUtility.SaveAsPrefabAsset(unit, "Assets/Module.prefab");
        Object.DestroyImmediate(unit);
        var instance = (GameObject)PrefabUtility.InstantiatePrefab(module);
        var lamp = instance.GetComponentInChildren<Light>();
        lamp.intensity = 7;
        PrefabUtility.RecordPrefabInstancePropertyModifications(lamp);
        var settings = gate.AddComponent<Panel>();
        settings.indicator = lamp;
        settings.limit = 27;
        var old = new GameObject("Archive");
        old.SetActive(false);
        for (int i = 0; i < 360; i++)
        {
            var rack = new GameObject("Rack" + i);
            rack.transform.SetParent(dock.transform);
            new GameObject("Slot").transform.SetParent(rack.transform);
        }
        EditorSceneManager.SaveScene(scene, "Assets/Base.unity");
        Object.DestroyImmediate(old);
        Object.DestroyImmediate(gate.GetComponent<BoxCollider>());
        gate.AddComponent<SphereCollider>();
        gate.transform.SetParent(new GameObject("West").transform);
        gate.transform.localPosition = new Vector3(2, 0, -5);
        settings.limit = 49;
        settings.indicator = null;
        lamp.intensity = 11;
        PrefabUtility.RecordPrefabInstancePropertyModifications(lamp);
        EditorSceneManager.SaveScene(scene, "Assets/Trial.unity");
    }
}
