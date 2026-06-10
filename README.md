# godot-mcp

A Godot 4 Editor Plugin that runs a native MCP (Model Context Protocol) server.
Enable the plugin → the MCP server starts on `http://localhost:9080/mcp`.
No Node.js, no bridge scripts, no subprocess.

## How it works

The plugin implements the [MCP Streamable HTTP transport](https://modelcontextprotocol.io/specification/2025-03-26/basic/transports) directly in GDScript using Godot's `TCPServer`. Each JSON-RPC 2.0 request arrives as an HTTP POST and gets a JSON response — all handled inside the Godot Editor process.

```
Claude Desktop  ──[HTTP POST /mcp]──►  Godot Plugin (TCPServer on :9080)
                                                │
                                         Godot Editor APIs
```

## Installation

1. Copy `godot_plugin/addons/lpenguin-mcp-server/` into your Godot project's `addons/` directory
2. Open the project in Godot 4
3. Go to **Project → Project Settings → Plugins**
4. Enable **MCP Server**
5. The server starts automatically — you'll see `[godot-mcp] Listening on http://localhost:9080/mcp` in the output

## Claude Desktop configuration

Add to your Claude Desktop config (`claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "godot": {
      "url": "http://localhost:9080/mcp"
    }
  }
}
```

The `url` transport requires Claude Desktop 0.10 or newer.

## Tools

| Tool | Arguments | Description |
|------|-----------|-------------|
| `get_uid` | `path: string` | Get or generate a stable `uid://` ResourceUID for a resource path |
| `rescan_filesystem` | — | Trigger an editor filesystem rescan |
| `move_resource` | `from_path, to_path: string` | Move a resource file, handling `.import` and `.uid` sidecars |
| `list_project_files` | `path: string`, `recursive?: bool` | List files and directories in the project |
| `read_file` | `path: string` | Read the text contents of a file |
| `write_file` | `path: string`, `content: string` | Write text content to a file (creates or overwrites) |

## Testing

Manually test with `curl` while Godot is open with the plugin enabled:

```bash
# Initialize
curl -s -X POST http://localhost:9080/mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}'

# List tools
curl -s -X POST http://localhost:9080/mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'

# Generate a UID
curl -s -X POST http://localhost:9080/mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_uid","arguments":{"path":"res://scenes/player.tscn"}}}'
```

## Changing the port

Edit `mcp_server.gd`:

```gdscript
const MCP_PORT := 9080  # change this value
```

## Requirements

- Godot 4.x
- Claude Desktop 0.10+ (for HTTP MCP transport support)

## License

MIT
