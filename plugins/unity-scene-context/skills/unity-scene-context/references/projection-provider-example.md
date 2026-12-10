# Minimal custom projection provider

Place a provider in an Editor assembly. Discovery is automatic through Unity `TypeCache`; no startup call or exporter-core edit is required.

```csharp
using System;
using System.Collections.Generic;
using AgentContext.Editor;
using UnityEngine;

public sealed class XriInteractableProjection : IAgentContextProjectionProvider
{
    public string Name { get { return "xri.interactable"; } }
    public string Version { get { return "1.0.0"; } }
    public string Category { get { return "interaction"; } }
    public IEnumerable<Type> SupportedComponentTypes { get { return new[] { typeof(MyInteractable) }; } }

    public AgentContextProjectionResult Project(AgentContextProjectionContext context)
    {
        var value = (MyInteractable)context.Component;
        return new AgentContextProjectionResult
        {
            values = new[] { new AgentContextProjectionValue("selectable", value.Selectable ? "true" : "false") }
        };
    }
}
```

Names must be unique case-insensitively, lower-case, and namespaced. Values are sorted by key before export. Invalid/duplicate providers are disabled and advertised as capability warnings. Exceptions produce a partial adapter projection while core context continues.
