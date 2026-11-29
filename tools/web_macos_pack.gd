extends RefCounted

const APP := "HoMM1.app/Contents/"
const PACK := APP + "Resources/HoMM1.pck"
const EXECUTABLE := APP + "MacOS/HoMM1"
const SEAL := APP + "_CodeSignature/CodeResources"
const EmbeddedPack := preload("res://tools/embedded_desktop_pack.gd")

## Re-seal the changed resource in each slice of the Godot ad-hoc runtime.
## Executable pages, entitlements and the size of each signature stay intact.
static func build(source_path: String, output_path: String, data: PackedByteArray) -> Error:
	var reader := ZIPReader.new()
	var error := reader.open(source_path)
	if error != OK:
		return error
	var original := reader.read_file(PACK)
	var merged := EmbeddedPack.merge(original, data)
	var seal := reader.read_file(SEAL)
	var executable := reader.read_file(EXECUTABLE)
	if merged.is_empty() or seal.is_empty():
		return ERR_FILE_CORRUPT
	var updated := seal.get_string_from_utf8()
	for algorithm in [HashingContext.HASH_SHA1, HashingContext.HASH_SHA256]:
		var old_hash := Marshalls.raw_to_base64(_hash(algorithm, original))
		if updated.count(old_hash) != 1:
			return ERR_FILE_CORRUPT
		updated = updated.replace(old_hash, Marshalls.raw_to_base64(_hash(algorithm, merged)))
	var updated_seal := updated.to_utf8_buffer()
	if not _reseal(executable, seal, updated_seal):
		return ERR_FILE_CORRUPT
	var replacements := {PACK: merged, SEAL: updated_seal, EXECUTABLE: executable}
	var zip := ZIPPacker.new()
	error = zip.open(output_path)
	if error != OK:
		return error
	for path in reader.get_files():
		if path.ends_with("/"):
			continue
		error = zip.start_file(path, 0x1ed if path == EXECUTABLE else 0x1a4) # 0755 or 0644
		if error != OK:
			break
		var bytes: PackedByteArray = replacements[path] if replacements.has(path) else reader.read_file(path)
		var write_error := zip.write_file(bytes)
		var close_error := zip.close_file()
		error = write_error if write_error != OK else close_error
		if error != OK:
			break
	reader.close()
	var close_error := zip.close()
	return error if error != OK else close_error

static func _reseal(executable: PackedByteArray, old_seal: PackedByteArray, new_seal: PackedByteArray) -> bool:
	if _be32(executable, 0) != 0xcafebabe:
		return false
	var slices := _be32(executable, 4)
	if slices < 1 or slices > 8:
		return false
	for index in slices:
		var slice := _be32(executable, 8 + index * 20 + 8)
		if slice < 0 or slice + 32 > executable.size() or executable.decode_u32(slice) != 0xfeedfacf:
			return false
		var command := slice + 32
		var commands_end := command + executable.decode_u32(slice + 20)
		if commands_end > executable.size():
			return false
		var signed_slice := false
		while command + 16 <= commands_end:
			var command_size := executable.decode_u32(command + 4)
			if command_size < 8 or command + command_size > commands_end:
				return false
			if executable.decode_u32(command) == 0x1d: # LC_CODE_SIGNATURE
				var signature := slice + executable.decode_u32(command + 8)
				if not _reseal_signature(executable, signature, old_seal, new_seal):
					return false
				signed_slice = true
				break
			command += command_size
		if not signed_slice:
			return false
	return true

static func _reseal_signature(binary: PackedByteArray, signature: int, old_seal: PackedByteArray, new_seal: PackedByteArray) -> bool:
	if _be32(binary, signature) != 0xfade0cc0:
		return false
	var end := signature + _be32(binary, signature + 4)
	var count := _be32(binary, signature + 8)
	if end > binary.size() or count < 1 or signature + 12 + count * 8 > end:
		return false
	var patched := false
	for index in count:
		var entry := signature + 12 + index * 8
		var kind := _be32(binary, entry)
		if kind == 0x10000: # A CMS-backed signature cannot be updated ad hoc.
			if _be32(binary, signature + _be32(binary, entry + 4) + 4) != 8:
				return false
		if kind != 0 and (kind < 0x1000 or kind >= 0x1005):
			continue
		var directory := signature + _be32(binary, entry + 4)
		if directory < signature or directory + 40 > end or _be32(binary, directory) != 0xfade0c02:
			return false
		if (_be32(binary, directory + 12) & 2) == 0 or _be32(binary, directory + 24) < 3:
			return false
		var hash_size := int(binary[directory + 36])
		var hash_type := int(binary[directory + 37])
		if hash_type not in [1, 2, 3] or hash_size != (32 if hash_type == 2 else 20):
			return false
		var algorithm := HashingContext.HASH_SHA1 if hash_type == 1 else HashingContext.HASH_SHA256
		var slot := directory + _be32(binary, directory + 16) - 3 * hash_size
		if slot < directory + 40 or slot + hash_size > end:
			return false
		if binary.slice(slot, slot + hash_size) != _hash(algorithm, old_seal).slice(0, hash_size):
			return false
		var digest := _hash(algorithm, new_seal)
		for byte in hash_size:
			binary[slot + byte] = digest[byte]
		patched = true
	return patched

static func _be32(bytes: PackedByteArray, offset: int) -> int:
	if offset < 0 or offset + 4 > bytes.size():
		return -1
	return (bytes[offset] << 24) | (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3]

static func _hash(algorithm: int, bytes: PackedByteArray) -> PackedByteArray:
	var context := HashingContext.new()
	context.start(algorithm)
	context.update(bytes)
	return context.finish()
