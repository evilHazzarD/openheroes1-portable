extends RefCounted

const MAGIC := 0x43504447 # GDPC
const HEADER_SIZE := 104
const ENTRY_METADATA_SIZE := 36

## Merge the asset-free Godot 4.7 pack and the generated data pack. Both are
## unencrypted PCK v4 files. File hashes and directory names are copied intact.
static func merge(base: PackedByteArray, data: PackedByteArray) -> PackedByteArray:
	var first := _read_pack(base)
	var second := _read_pack(data)
	if first.is_empty() or second.is_empty():
		return PackedByteArray()
	for path: String in second.names:
		if first.names.has(path):
			return PackedByteArray()

	var payload := base.slice(first.files, first.directory)
	var asset_payload := data.slice(second.files, second.directory)
	var pad := (16 - payload.size() % 16) % 16
	payload.resize(payload.size() + pad)
	var asset_offset := payload.size()
	payload.append_array(asset_payload)

	var output := base.slice(0, first.files)
	output.encode_u64(32, output.size() + payload.size())
	output.append_array(payload)
	var count := PackedByteArray()
	count.resize(4)
	count.encode_u32(0, first.offsets.size() + second.offsets.size())
	output.append_array(count)
	output.append_array(base.slice(first.directory + 4, first.end))
	var entries := data.slice(second.directory + 4, second.end)
	for offset: int in second.offsets:
		var index: int = offset - second.directory - 4
		entries.encode_u64(index, entries.decode_u64(index) + asset_offset)
	output.append_array(entries)
	return output

static func append_to_executable(executable: PackedByteArray, pack: PackedByteArray) -> PackedByteArray:
	if executable.is_empty() or pack.is_empty():
		return PackedByteArray()
	executable.resize(executable.size() + (8 - executable.size() % 8) % 8)
	executable.append_array(pack)
	var padding := (8 - (executable.size() + 12) % 8) % 8
	executable.resize(executable.size() + padding + 12)
	executable.encode_u64(executable.size() - 12, pack.size() + padding)
	executable.encode_u32(executable.size() - 4, MAGIC)
	return executable

static func _read_pack(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() < HEADER_SIZE or bytes.decode_u32(0) != MAGIC \
			or bytes.decode_u32(4) != 4 or bytes.decode_u32(20) != 2:
		return {}
	var files := bytes.decode_u64(24)
	var directory := bytes.decode_u64(32)
	if files < HEADER_SIZE or directory < files or directory > bytes.size() - 4:
		return {}
	var count := bytes.decode_u32(directory)
	var cursor := directory + 4
	var offsets := PackedInt64Array()
	var names := {}
	if count > (bytes.size() - cursor) / (ENTRY_METADATA_SIZE + 4):
		return {}
	for i in count:
		if cursor > bytes.size() - 4:
			return {}
		var length := bytes.decode_u32(cursor)
		cursor += 4
		if length == 0 or length > bytes.size() - cursor - ENTRY_METADATA_SIZE:
			return {}
		var path := bytes.slice(cursor, cursor + length).get_string_from_utf8().trim_prefix("res://")
		if path.is_empty() or names.has(path):
			return {}
		names[path] = true
		cursor += length
		var offset := bytes.decode_u64(cursor)
		var size := bytes.decode_u64(cursor + 8)
		if offset < 0 or size < 0 or offset > directory - files or size > directory - files - offset \
				or bytes.decode_u32(cursor + 32) != 0:
			return {}
		offsets.append(cursor)
		cursor += ENTRY_METADATA_SIZE
	return {"files": files, "directory": directory, "offsets": offsets, "names": names, "end": cursor}
