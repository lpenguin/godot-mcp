@tool
extends EditorPlugin

const MCP_PORT := 9080
const MCP_PATH := "/mcp"
const PROTOCOL_VERSION := "2025-03-26"
const SERVER_NAME := "godot-mcp"
const SERVER_VERSION := "2.0.0"

var _server: TCPServer
var _clients: Array = []
var _uid_cache: Dictionary = {}


class ClientState:
	var peer: StreamPeerTCP
	var _buf: PackedByteArray = PackedByteArray()

	func _init(p: StreamPeerTCP) -> void:
		peer = p

	func is_alive() -> bool:
		var s := peer.get_status()
		return s != StreamPeerTCP.STATUS_NONE and s != StreamPeerTCP.STATUS_ERROR

	func read_available() -> void:
		var n := peer.get_available_bytes()
		if n > 0:
			var r := peer.get_partial_data(n)
			if r[0] == OK:
				_buf.append_array(r[1])

	# Returns {} if request not yet complete, or parsed request dict when ready.
	func try_parse_http() -> Dictionary:
		var sep := -1
		var limit := _buf.size() - 3
		for i in range(limit):
			if _buf[i] == 13 and _buf[i + 1] == 10 and _buf[i + 2] == 13 and _buf[i + 3] == 10:
				sep = i
				break
		if sep == -1:
			return {}

		var header_str := _buf.slice(0, sep).get_string_from_utf8()
		var lines := header_str.split("\r\n")
		if lines.is_empty():
			return {}

		var req_parts := lines[0].split(" ")
		if req_parts.size() < 2:
			return {}

		var headers: Dictionary = {}
		for i in range(1, lines.size()):
			var c := lines[i].find(":")
			if c > 0:
				headers[lines[i].substr(0, c).strip_edges().to_lower()] = lines[i].substr(c + 1).strip_edges()

		var content_length := int(headers.get("content-length", "0"))
		var body_start := sep + 4

		if _buf.size() - body_start < content_length:
			return {}  # Body not fully received yet

		var body := _buf.slice(body_start, body_start + content_length).get_string_from_utf8()
		_buf = _buf.slice(body_start + content_length)
		return {
			"http_method": req_parts[0].to_upper(),
			"path": req_parts[1].split("?")[0],
			"headers": headers,
			"body": body
		}

	func send_response(status: int, body: String) -> void:
		var status_texts := {
			200: "OK", 202: "Accepted", 400: "Bad Request",
			404: "Not Found", 405: "Method Not Allowed"
		}
		var body_bytes := body.to_utf8_buffer()
		var header_str := (
			"HTTP/1.1 %d %s\r\n" % [status, status_texts.get(status, "Error")]
			+ "Content-Type: application/json\r\n"
			+ "Content-Length: %d\r\n" % body_bytes.size()
			+ "Access-Control-Allow-Origin: *\r\n"
			+ "Access-Control-Allow-Methods: POST, OPTIONS\r\n"
			+ "Access-Control-Allow-Headers: Content-Type, Accept\r\n"
			+ "Connection: keep-alive\r\n\r\n"
		)
		var out := PackedByteArray()
		out.append_array(header_str.to_utf8_buffer())
		out.append_array(body_bytes)
		peer.put_data(out)


func _enter_tree() -> void:
	_server = TCPServer.new()
	var err := _server.listen(MCP_PORT)
	if err == OK:
		print("[godot-mcp] Listening on http://localhost:%d%s" % [MCP_PORT, MCP_PATH])
	else:
		push_error("[godot-mcp] Failed to listen on port %d: %s" % [MCP_PORT, error_string(err)])


func _exit_tree() -> void:
	for c in _clients:
		if (c as ClientState).peer.get_status() != StreamPeerTCP.STATUS_NONE:
			(c as ClientState).peer.disconnect_from_host()
	_clients.clear()
	if _server:
		_server.stop()
	print("[godot-mcp] Stopped")


func _process(_delta: float) -> void:
	if not _server or not _server.is_listening():
		return

	while _server.is_connection_available():
		_clients.append(ClientState.new(_server.take_connection()))

	var i := 0
	while i < _clients.size():
		var client: ClientState = _clients[i]
		if not client.is_alive():
			_clients.remove_at(i)
			continue
		if client.peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			client.read_available()
			var req := client.try_parse_http()
			while not req.is_empty():
				_dispatch_http(client, req)
				req = client.try_parse_http()
		i += 1


func _dispatch_http(client: ClientState, req: Dictionary) -> void:
	var method: String = req["http_method"]
	var path: String = req["path"]

	if method == "OPTIONS":
		client.send_response(200, "")
		return

	if path != MCP_PATH:
		client.send_response(404, JSON.stringify({"error": "Not found"}))
		return

	if method != "POST":
		client.send_response(405, JSON.stringify({"error": "Method not allowed"}))
		return

	var json := JSON.new()
	if json.parse(req["body"]) != OK:
		client.send_response(400, JSON.stringify({"error": "Parse error"}))
		return

	var data = json.get_data()

	if typeof(data) == TYPE_ARRAY:
		# JSON-RPC batch request
		var results := []
		var any_result := false
		for msg in data:
			if typeof(msg) == TYPE_DICTIONARY:
				var r = _process_jsonrpc(msg)
				if r != null:
					results.append(r)
					any_result = true
		if any_result:
			client.send_response(200, JSON.stringify(results))
		else:
			client.send_response(202, "")
	elif typeof(data) == TYPE_DICTIONARY:
		var r = _process_jsonrpc(data)
		if r != null:
			client.send_response(200, JSON.stringify(r))
		else:
			client.send_response(202, "")
	else:
		client.send_response(400, JSON.stringify({"error": "Expected JSON object or array"}))


# Returns a JSON-RPC response dict, or null for notifications (no id field).
func _process_jsonrpc(msg: Dictionary):
	if not msg.has("id"):
		return null

	var id = msg["id"]
	var rpc_method: String = msg.get("method", "")
	var params = msg.get("params", {})
	if typeof(params) != TYPE_DICTIONARY:
		params = {}

	match rpc_method:
		"initialize":
			return {
				"jsonrpc": "2.0", "id": id,
				"result": {
					"protocolVersion": PROTOCOL_VERSION,
					"capabilities": {"tools": {}},
					"serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION}
				}
			}
		"ping":
			return {"jsonrpc": "2.0", "id": id, "result": {}}
		"tools/list":
			return {"jsonrpc": "2.0", "id": id, "result": {"tools": _list_tools()}}
		"tools/call":
			return _rpc_tools_call(id, params)
		_:
			return {
				"jsonrpc": "2.0", "id": id,
				"error": {"code": -32601, "message": "Method not found: %s" % rpc_method}
			}


func _list_tools() -> Array:
	return [
		{
			"name": "get_uid",
			"description": "Get or generate a stable Godot ResourceUID (uid:// string) for a resource path.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"path": {"type": "string", "description": "Resource path, e.g. res://scenes/player.tscn"}
				},
				"required": ["path"]
			}
		},
		{
			"name": "rescan_filesystem",
			"description": "Trigger a filesystem rescan in the Godot Editor to detect new, modified, or deleted files.",
			"inputSchema": {"type": "object", "properties": {}}
		},
		{
			"name": "move_resource",
			"description": "Move a Godot resource file, automatically handling .import and .uid sidecar files.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"from_path": {"type": "string", "description": "Source path, e.g. res://old/player.tscn"},
					"to_path": {"type": "string", "description": "Destination path, e.g. res://new/player.tscn"}
				},
				"required": ["from_path", "to_path"]
			}
		},
		{
			"name": "list_project_files",
			"description": "List files and directories inside the Godot project.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"path": {"type": "string", "description": "Directory path, e.g. res:// or res://scenes/"},
					"recursive": {"type": "boolean", "description": "List recursively (default: false)"}
				},
				"required": ["path"]
			}
		},
		{
			"name": "read_file",
			"description": "Read the text contents of a file in the Godot project.",
			"inputSchema": {
				"type": "object",
				"properties": {
					"path": {"type": "string", "description": "File path, e.g. res://scripts/player.gd"}
				},
				"required": ["path"]
			}
		},
		{
			"name": "write_file",
			"description": "Write text content to a file in the Godot project (creates or overwrites).",
			"inputSchema": {
				"type": "object",
				"properties": {
					"path": {"type": "string", "description": "File path, e.g. res://scripts/player.gd"},
					"content": {"type": "string", "description": "Text content to write"}
				},
				"required": ["path", "content"]
			}
		}
	]


func _rpc_tools_call(id, params: Dictionary) -> Dictionary:
	var tool_name: String = params.get("name", "")
	var args = params.get("arguments", {})
	if typeof(args) != TYPE_DICTIONARY:
		args = {}

	var result := _run_tool(tool_name, args)
	return {
		"jsonrpc": "2.0", "id": id,
		"result": {
			"content": [{"type": "text", "text": result["text"]}],
			"isError": result["is_error"]
		}
	}


func _run_tool(name: String, args: Dictionary) -> Dictionary:
	match name:
		"get_uid":            return _tool_get_uid(args)
		"rescan_filesystem":  return _tool_rescan()
		"move_resource":      return _tool_move_resource(args)
		"list_project_files": return _tool_list_files(args)
		"read_file":          return _tool_read_file(args)
		"write_file":         return _tool_write_file(args)
	return _err("Unknown tool: %s" % name)


func _ok(text: String) -> Dictionary:
	return {"text": text, "is_error": false}


func _err(text: String) -> Dictionary:
	return {"text": text, "is_error": true}


func _tool_get_uid(args: Dictionary) -> Dictionary:
	var path = args.get("path")
	if typeof(path) != TYPE_STRING or path.is_empty():
		return _err("Missing required argument: path")

	if _uid_cache.has(path):
		return _ok(_uid_cache[path])

	var existing := ResourceUID.path_to_uid(path)
	var uid: String
	if existing != path:
		uid = existing
	else:
		var new_id := ResourceUID.create_id()
		uid = ResourceUID.id_to_text(new_id)
		ResourceUID.add_id(new_id, path)
	_uid_cache[path] = uid
	return _ok(uid)


func _tool_rescan() -> Dictionary:
	EditorInterface.get_resource_filesystem().scan()
	return _ok("Filesystem rescan initiated")


func _tool_move_resource(args: Dictionary) -> Dictionary:
	var from_path = args.get("from_path")
	var to_path = args.get("to_path")

	if typeof(from_path) != TYPE_STRING or from_path.is_empty():
		return _err("Missing required argument: from_path")
	if typeof(to_path) != TYPE_STRING or to_path.is_empty():
		return _err("Missing required argument: to_path")
	if from_path == to_path:
		return _err("Source and destination are the same")
	if not FileAccess.file_exists(from_path):
		return _err("Source file does not exist: " + from_path)

	var dir := DirAccess.open("res://")
	if dir == null:
		return _err("Failed to open project directory")

	var dest_dir := to_path.get_base_dir()
	if not dir.dir_exists(dest_dir):
		dir.make_dir_recursive(dest_dir)

	var res := ResourceLoader.load(from_path)
	if res == null:
		return _err("Failed to load resource: " + from_path)

	res.take_over_path(to_path)

	var err := dir.rename(from_path, to_path)
	if err != OK:
		return _err("Failed to move file: %s" % error_string(err))

	for ext in [".import", ".uid"]:
		if FileAccess.file_exists(from_path + ext):
			dir.rename(from_path + ext, to_path + ext)

	EditorInterface.get_resource_filesystem().scan()
	return _ok("Moved: %s -> %s" % [from_path, to_path])


func _tool_list_files(args: Dictionary) -> Dictionary:
	var path = args.get("path")
	if typeof(path) != TYPE_STRING or path.is_empty():
		return _err("Missing required argument: path")

	var recursive: bool = args.get("recursive", false)
	var files: Array[String] = []
	_collect_files(path, files, recursive)

	if files.is_empty():
		return _ok("(empty directory)")
	return _ok("\n".join(files))


func _collect_files(path: String, result: Array[String], recursive: bool) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if not entry.begins_with("."):
			var full_path := path.path_join(entry)
			if dir.current_is_dir():
				result.append(full_path + "/")
				if recursive:
					_collect_files(full_path, result, true)
			else:
				result.append(full_path)
		entry = dir.get_next()
	dir.list_dir_end()


func _tool_read_file(args: Dictionary) -> Dictionary:
	var path = args.get("path")
	if typeof(path) != TYPE_STRING or path.is_empty():
		return _err("Missing required argument: path")
	if not FileAccess.file_exists(path):
		return _err("File does not exist: " + path)
	return _ok(FileAccess.get_file_as_string(path))


func _tool_write_file(args: Dictionary) -> Dictionary:
	var path = args.get("path")
	var content = args.get("content")
	if typeof(path) != TYPE_STRING or path.is_empty():
		return _err("Missing required argument: path")
	if typeof(content) != TYPE_STRING:
		return _err("Missing required argument: content")

	var dest_dir := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(dest_dir):
		DirAccess.make_dir_recursive_absolute(dest_dir)

	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return _err("Failed to open file for writing: " + path)

	file.store_string(content)
	file.close()
	EditorInterface.get_resource_filesystem().scan()
	return _ok("Written: " + path)
