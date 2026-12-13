"""List the official Unity MCP surface without invoking Editor operations."""
import json
from pathlib import Path
import subprocess
import sys
from isolate import READ_TOOLS

def validate_inventory(server):
    missing = set(READ_TOOLS).difference(server["tools"])
    if missing:
        raise ValueError(f"Unity MCP is missing inspection tools: {sorted(missing)}")

def inventory(unity,project):
    with subprocess.Popen([unity,"mcp","--project-path",project],stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE,encoding="utf8",text=True) as proc:
        def send(method,params,number=None):
            message = dict(jsonrpc="2.0",method=method,params=params)
            if number is not None:
                message["id"] = number
            print(json.dumps(message),file=proc.stdin,flush=True)
            if number is not None:
                for line in proc.stdout:
                    reply = json.loads(line)
                    if reply.get("id")==number:
                        return reply["result"]
                raise ValueError("Unexpected end of MCP stream")
        try:
            hello = send("initialize",dict(protocolVersion="2025-06-18",capabilities={},
                                           clientInfo=dict(name="inventory",version="1")),1)
            send("notifications/initialized",{})
            names = []
            params = {}
            while True:
                page = send("tools/list",params,len(names)+2)
                names.extend(t["name"] for t in page["tools"])
                if not page.get("nextCursor"):
                    break
                params = dict(cursor=page["nextCursor"])
            return dict(server=hello["serverInfo"],tools=sorted(names))
        finally:
            proc.terminate()

if __name__=="__main__":
    server = inventory(*map(Path,sys.argv[1:]))
    validate_inventory(server)
    print(json.dumps(server,indent=2))
