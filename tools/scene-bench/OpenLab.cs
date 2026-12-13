using UnityEditor.SceneManagement;
using UnityEngine;

public static class OpenLab
{
    public static void Inspect()
    {
        var scene = EditorSceneManager.OpenScene("Assets/Trial.unity");
        GameObject.Find("Gate").GetComponent<Panel>().limit = 83;
        EditorSceneManager.MarkSceneDirty(scene);
    }
}
