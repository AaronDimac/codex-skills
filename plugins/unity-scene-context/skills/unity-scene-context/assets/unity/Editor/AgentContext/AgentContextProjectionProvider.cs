#if UNITY_EDITOR
using System;
using System.Collections.Generic;
using System.Linq;
using UnityEditor;
using UnityEngine;

namespace AgentContext.Editor
{
    /// <summary>Extension point for package-specific, deterministic component projections.</summary>
    public interface IAgentContextProjectionProvider
    {
        string Name { get; }
        string Version { get; }
        string Category { get; }
        IEnumerable<Type> SupportedComponentTypes { get; }
        AgentContextProjectionResult Project(AgentContextProjectionContext context);
    }

    public sealed class AgentContextProjectionContext
    {
        public Component Component { get; private set; }
        public GameObject GameObject { get { return Component == null ? null : Component.gameObject; } }
        public string ContainerPath { get; private set; }
        public string ProjectionName { get; private set; }

        internal AgentContextProjectionContext(Component component, string containerPath, string projectionName)
        {
            Component = component;
            ContainerPath = containerPath ?? string.Empty;
            ProjectionName = projectionName;
        }
    }

    [Serializable]
    public sealed class AgentContextProjectionValue
    {
        public string key;
        public string value;

        public AgentContextProjectionValue() { }
        public AgentContextProjectionValue(string key, string value) { this.key = key; this.value = value; }
    }

    [Serializable]
    public sealed class AgentContextProjectionResult
    {
        public AgentContextProjectionValue[] values = new AgentContextProjectionValue[0];
        public string[] warnings = new string[0];
        public bool partial;
    }

    internal sealed class AgentContextProjectionRegistration
    {
        internal IAgentContextProjectionProvider Provider;
        internal string Name;
        internal string Version;
        internal string Category;
        internal Type[] SupportedTypes;
    }

    internal static class AgentContextProjectionRegistry
    {
        private static List<AgentContextProjectionRegistration> registrations;
        private static List<string> warnings;

        internal static IList<AgentContextProjectionRegistration> Registrations { get { EnsureDiscovered(); return registrations; } }
        internal static string[] Warnings { get { EnsureDiscovered(); return warnings.ToArray(); } }

        private static void EnsureDiscovered()
        {
            if (registrations != null) return;
            registrations = new List<AgentContextProjectionRegistration>();
            warnings = new List<string>();
            var candidates = new List<AgentContextProjectionRegistration>();
            foreach (Type type in TypeCache.GetTypesDerivedFrom<IAgentContextProjectionProvider>().OrderBy(item => item.FullName, StringComparer.Ordinal))
            {
                if (type.IsAbstract || type.IsInterface || type.GetConstructor(Type.EmptyTypes) == null) continue;
                try
                {
                    var provider = (IAgentContextProjectionProvider)Activator.CreateInstance(type);
                    string name = (provider.Name ?? string.Empty).Trim();
                    if (!IsValidName(name))
                    {
                        warnings.Add("Projection provider " + type.FullName + " was disabled: names must be namespaced lower-case identifiers (for example xri.interactable).");
                        continue;
                    }
                    Type[] supported = (provider.SupportedComponentTypes ?? Enumerable.Empty<Type>()).Where(item => item != null && (item.IsInterface || typeof(Component).IsAssignableFrom(item))).Distinct().OrderBy(item => item.FullName, StringComparer.Ordinal).ToArray();
                    if (supported.Length == 0)
                    {
                        warnings.Add("Projection provider " + name + " was disabled: it declares no Component types.");
                        continue;
                    }
                    candidates.Add(new AgentContextProjectionRegistration { Provider = provider, Name = name, Version = provider.Version ?? string.Empty, Category = provider.Category ?? "adapter", SupportedTypes = supported });
                }
                catch (Exception exception)
                {
                    warnings.Add("Projection provider " + type.FullName + " was disabled: " + exception.GetType().Name + ": " + exception.Message);
                }
            }
            foreach (var group in candidates.GroupBy(item => item.Name, StringComparer.OrdinalIgnoreCase))
            {
                if (group.Count() > 1)
                {
                    warnings.Add("Projection providers named " + group.Key + " were disabled because names must be unique (case-insensitive).");
                    continue;
                }
                registrations.Add(group.Single());
            }
        }

        private static bool IsValidName(string value)
        {
            if (string.IsNullOrEmpty(value) || value.IndexOf('.') <= 0 || value.EndsWith(".", StringComparison.Ordinal)) return false;
            foreach (char c in value)
            {
                if (!(c == '.' || c == '-' || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))) return false;
            }
            return true;
        }
    }
}
#endif
