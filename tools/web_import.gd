extends Control

const PackBuilder := preload("res://tools/web_pack.gd")
const EmbeddedPack := preload("res://tools/embedded_desktop_pack.gd")
const MacPack := preload("res://tools/web_macos_pack.gd")
const PACK := "user://browser-game-data-v1.pck"
const DOWNLOADS := {
	"macOS app": "OpenHeroes1-macOS.zip",
	"Windows EXE": "OpenHeroes1-Windows.zip",
	"Linux ZIP": "OpenHeroes1-Linux.zip",
	"Android APK": "OpenHeroes1-Android.apk",
}

var _status: Label
var _progress: ProgressBar
var _has_game_data := false
var _choose: Button
var _receive_files: JavaScriptObject
var _begin_read: JavaScriptObject
var _receive_runtime: JavaScriptObject
var _receive_android: JavaScriptObject
var _picker: JavaScriptObject
var _play: Button
var _remove: Button
var _install: Button
var _targets: Array[Button] = []
var _background: ColorRect
var _center: CenterContainer
var _window: Window
var _previous_aspect: Window.ContentScaleAspect

func _ready() -> void:
	set_as_top_level(true)
	_background = ColorRect.new()
	_background.color = Color("#101722")
	_background.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(_background)

	_center = CenterContainer.new()
	add_child(_center)
	_window = get_window()
	_previous_aspect = _window.content_scale_aspect
	_window.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	get_viewport().size_changed.connect(_fit_viewport)
	_fit_viewport()
	var card := PanelContainer.new()
	card.custom_minimum_size.x = 506
	card.add_theme_stylebox_override("panel", _surface("#192332", "#34455b", 16, 22))
	_center.add_child(card)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	card.add_child(column)
	var heading := Label.new()
	heading.text = "OpenHeroes1 Converter"
	heading.add_theme_font_size_override("font_size", 32)
	heading.add_theme_color_override("font_color", Color("#f4e4c4"))
	column.add_child(heading)
	var privacy := Label.new()
	privacy.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	privacy.text = "Import your Heroes of Might and Magic I installation to play in your browser or create a standalone build."
	privacy.add_theme_color_override("font_color", Color("#c4d0e0"))
	column.add_child(privacy)
	var status_panel := PanelContainer.new()
	status_panel.custom_minimum_size.y = 58
	status_panel.add_theme_stylebox_override("panel", _surface("#111a26", "#34455b", 8, 10))
	column.add_child(status_panel)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.text = "Choose the installation folder containing HEROES.AGG."
	status_panel.add_child(_status)
	_progress = ProgressBar.new()
	_progress.custom_minimum_size.y = 8
	_progress.show_percentage = false
	_progress.indeterminate = true
	_progress.add_theme_stylebox_override("background", _surface("#111a26", "#34455b", 4, 0))
	_progress.add_theme_stylebox_override("fill", _surface("#e7ba70", "#e7ba70", 4, 0))
	column.add_child(_progress)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 8)
	column.add_child(actions)
	_choose = _action_button("Choose HOMM1 folder", true)
	actions.add_child(_choose)
	_choose.pressed.connect(_pick_files)
	_play = _action_button("Play in browser")
	_play.pressed.connect(_open_game)
	actions.add_child(_play)
	column.add_child(HSeparator.new())
	var download_heading := Label.new()
	download_heading.text = "Download a build"
	download_heading.add_theme_color_override("font_color", Color("#f4e4c4"))
	column.add_child(download_heading)
	var targets := GridContainer.new()
	targets.columns = 2
	targets.add_theme_constant_override("h_separation", 8)
	targets.add_theme_constant_override("v_separation", 8)
	column.add_child(targets)
	for label: String in DOWNLOADS:
		var download := _action_button(label)
		download.pressed.connect(_download_runtime.bind(DOWNLOADS[label]))
		targets.add_child(download)
		_targets.append(download)
	column.add_child(HSeparator.new())
	var footer := HBoxContainer.new()
	footer.add_theme_constant_override("separation", 8)
	column.add_child(footer)
	_install = _action_button("Install web app")
	_install.visible = not JavaScriptBridge.eval("matchMedia('(display-mode: standalone)').matches || navigator.standalone === true", true)
	_install.pressed.connect(_install_web_app)
	footer.add_child(_install)
	_remove = _action_button("Remove local game data")
	footer.add_child(_remove)
	var local_note := Label.new()
	local_note.text = "Your game files stay on this device."
	local_note.add_theme_font_size_override("font_size", 14)
	local_note.add_theme_color_override("font_color", Color("#aebed2"))
	column.add_child(local_note)
	var confirm := ConfirmationDialog.new()
	confirm.title = "Remove local game data?"
	confirm.dialog_text = "Remove the imported data from this browser?\nYour original files and saved games will stay."
	confirm.ok_button_text = "Remove"
	add_child(confirm)
	confirm.confirmed.connect(_remove_local_data)
	_remove.pressed.connect(func(): confirm.popup_centered())
	_receive_files = JavaScriptBridge.create_callback(_on_files)
	_begin_read = JavaScriptBridge.create_callback(_on_read_started)
	_receive_runtime = JavaScriptBridge.create_callback(_on_runtime)
	_receive_android = JavaScriptBridge.create_callback(_on_android_signed)
	JavaScriptBridge.eval("""window.openHeroesFilePicker = {
		signAndroid(apk, encodedData, callback) {
			const keyName = 'openheroes1-local-android-signing-key-v1';
			let worker;
			try {
				const credentials = JSON.parse(localStorage.getItem(keyName));
				worker = new Worker('android-signer/sign.js');
				worker.onmessage = ({data}) => {
					worker.terminate();
					if (data.error) {
						callback(null, data.error);
						return;
					}
					try {
						localStorage.setItem(keyName, JSON.stringify(data.credentials));
						callback(data.apk, '');
					} catch (error) {
						callback(null, 'Could not save the local Android signing key: ' + error.message);
					}
				};
				worker.onerror = () => {
					worker.terminate();
					callback(null, 'Could not start the Android package signer.');
				};
				worker.postMessage({apk, encodedData, credentials}, [apk.buffer]);
			} catch (error) {
				worker?.terminate();
				callback(null, error.message);
			}
		},
		async fetchRuntime(filename, callback) {
			try {
				const response = await fetch('native/' + filename);
				if (!response.ok) throw new Error('This runtime could not be downloaded.');
				const bytes = new Uint8Array(await response.arrayBuffer());
				if (bytes[0] !== 0x50 || bytes[1] !== 0x4b) throw new Error('The host returned an invalid runtime file.');
				callback(filename, bytes, '');
			} catch (error) {
				callback(filename, null, error.message);
			}
		},
		pick(callback, beginRead) {
			const input = document.createElement('input');
			input.type = 'file';
			input.webkitdirectory = true;
			input.onchange = async () => {
				try {
					const selected = Array.from(input.files);
					const archives = selected.filter(file => file.name.toLowerCase() === 'heroes.agg');
					const dataArchives = archives.filter(file => file.webkitRelativePath.toLowerCase().endsWith('/data/heroes.agg'));
					const candidates = dataArchives.length ? dataArchives : archives;
					if (candidates.length !== 1)
						throw new Error('Choose one HOMM1 installation folder containing HEROES.AGG.');
					const archive = candidates[0];
					let root = archive.webkitRelativePath.slice(0, -archive.name.length);
					if (root.toLowerCase().endsWith('/data/')) root = root.slice(0, -5);
					const scenarios = selected.filter(file =>
						file.webkitRelativePath.startsWith(root) && ['map', 'cmp'].includes(file.name.toLowerCase().split('.').pop()));
					const mapsPath = root.toLowerCase() + 'maps/';
					const inMaps = scenarios.filter(file => file.webkitRelativePath.toLowerCase().startsWith(mapsPath));
					const files = [archive, ...(inMaps.length ? inMaps : scenarios)];
					if (files.reduce((sum, file) => sum + file.size, 0) > 100 * 1024 * 1024)
						throw new Error('Choose up to 100 MB of game files.');
					beginRead();
					const items = await Promise.all(files.map(async file => ({
						name: file.name, data: new Uint8Array(await file.arrayBuffer())
					})));
					callback(items, '');
				} catch (error) {
					callback(null, error.message);
				}
			};
			input.click();
		}
	}""", true)
	_picker = JavaScriptBridge.get_interface("openHeroesFilePicker")
	_update_buttons()

func _exit_tree() -> void:
	if is_instance_valid(_window):
		_window.size_changed.disconnect(_fit_viewport)
		_window.content_scale_aspect = _previous_aspect

func _fit_viewport() -> void:
	var bounds := get_viewport().get_visible_rect()
	position = bounds.position
	size = bounds.size
	_background.size = bounds.size
	_center.size = bounds.size

static func _surface(fill: String, border: String, radius: int, padding: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(fill)
	style.border_color = Color(border)
	style.set_border_width_all(1)
	style.set_corner_radius_all(radius)
	for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		style.set_content_margin(side, padding)
	return style

static func _action_button(label: String, primary: bool = false) -> Button:
	var button := Button.new()
	button.text = label
	button.size_flags_horizontal = SIZE_EXPAND_FILL
	button.custom_minimum_size.y = 34
	button.mouse_default_cursor_shape = CURSOR_POINTING_HAND
	button.add_theme_stylebox_override("normal", _surface("#e7ba70" if primary else "#26364a", "#9d7742" if primary else "#435671", 7, 5))
	button.add_theme_stylebox_override("hover", _surface("#f7d393" if primary else "#334862", "#b58c50" if primary else "#7088a8", 7, 5))
	button.add_theme_stylebox_override("pressed", _surface("#cba05b" if primary else "#1d2e42", "#9d7742" if primary else "#7088a8", 7, 5))
	button.add_theme_stylebox_override("disabled", _surface("#1a2635", "#354357", 7, 5))
	var focus := _surface("#00000000", "#f8d289", 7, 0)
	focus.set_border_width_all(2)
	button.add_theme_stylebox_override("focus", focus)
	var ink := Color("#21180e" if primary else "#edf3fc")
	for role in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		button.add_theme_color_override(role, ink)
	button.add_theme_color_override("font_disabled_color", Color("#a3afc0"))
	return button

func _update_buttons() -> void:
	_has_game_data = FileAccess.file_exists(PACK)
	_set_busy(false)
	if _has_game_data:
		_status.text = "Your game data is ready. Play in browser or download a build."

func _set_busy(busy: bool) -> void:
	_progress.visible = busy
	_choose.visible = not _has_game_data
	_choose.disabled = busy
	_install.disabled = busy or not _has_game_data
	_play.disabled = busy or not _has_game_data
	_remove.disabled = busy or not FileAccess.file_exists(PACK)
	for target in _targets:
		target.disabled = busy or not _has_game_data

func _remove_local_data() -> void:
	if FileAccess.file_exists(PACK) and DirAccess.remove_absolute(PACK) != OK:
		_status.text = "Could not remove the imported game data. Try again."
		return
	JavaScriptBridge.force_fs_sync()
	_update_buttons()
	_status.text = "Local game data removed. Choose your HOMM1 folder to import it again."

func _install_web_app() -> void:
	var result: String = JavaScriptBridge.eval("""(() => {
		const prompt = window.openHeroesInstallPrompt;
		if (prompt) {
			window.openHeroesInstallPrompt = null;
			prompt.prompt();
			return 'prompt';
		}
		const appleMobile = /iPhone|iPad|iPod/.test(navigator.userAgent)
			|| (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
		return appleMobile ? 'ios' : 'menu';
	})()""", true)
	if result == "ios":
		_status.text = "In Safari, open Share and choose Add to Home Screen."
	elif result == "menu":
		_status.text = "Open your browser menu and choose Install app, Add to Home Screen, or Add to Dock."

func _download_runtime(filename: String) -> void:
	if not FileAccess.file_exists(PACK):
		_update_buttons()
		_status.text = "Import your game files before downloading a build."
		return
	_set_busy(true)
	_status.text = "Downloading the runtime…"
	_picker.fetchRuntime(filename, _receive_runtime)

func _on_runtime(args: Array) -> void:
	if args[2] != "":
		_update_buttons()
		_status.text = str(args[2])
		return
	var filename := str(args[0])
	_status.text = "Creating the download bundle locally…"
	await RenderingServer.frame_post_draw
	await get_tree().process_frame
	var game_data := FileAccess.get_file_as_bytes(PACK)
	if game_data.is_empty():
		_update_buttons()
		_status.text = "Could not read the imported game data. Choose your HOMM1 folder again."
		return
	if filename == "OpenHeroes1-Android.apk":
		_status.text = "Embedding game data and signing the Android APK locally…"
		_picker.signAndroid(args[1], Marshalls.raw_to_base64(game_data), _receive_android)
		return
	var runtime := JavaScriptBridge.js_buffer_to_packed_byte_array(args[1])
	if filename == "OpenHeroes1-macOS.zip":
		var error := _download_macos(runtime, game_data)
		_update_buttons()
		_status.text = "Download started." if error == OK else "Could not build and seal the macOS app."
		return
	if filename in ["OpenHeroes1-Windows.zip", "OpenHeroes1-Linux.zip"]:
		var error := _download_desktop(filename, runtime, game_data)
		_update_buttons()
		if error != OK:
			_status.text = "Could not embed game data in the desktop runtime."
		else:
			_status.text = "Download started."
		return
	_update_buttons()
	_status.text = "Unknown download target."

func _on_android_signed(args: Array) -> void:
	_update_buttons()
	if args[1] != "":
		_status.text = str(args[1])
		return
	var apk := JavaScriptBridge.js_buffer_to_packed_byte_array(args[0])
	if apk.is_empty():
		_status.text = "The Android signer returned an empty APK."
		return
	JavaScriptBridge.download_buffer(apk, "OpenHeroes1-Android-with-data.apk", "application/vnd.android.package-archive")
	_status.text = "Download started."

func _download_macos(runtime: PackedByteArray, game_data: PackedByteArray) -> Error:
	var stage := OS.get_temp_dir().path_join("openheroes1-macos-%d" % Time.get_ticks_usec())
	var source := stage + ".zip"
	var output := stage + "-with-data.zip"
	var file := FileAccess.open(source, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	var stored := file.store_buffer(runtime)
	file.close()
	var result := MacPack.build(source, output, game_data) if stored else ERR_FILE_CANT_WRITE
	DirAccess.remove_absolute(source)
	if result == OK:
		var bytes := FileAccess.get_file_as_bytes(output)
		if bytes.is_empty():
			result = ERR_FILE_CANT_READ
		else:
			JavaScriptBridge.download_buffer(bytes, "OpenHeroes1-macOS-with-data.zip")
	if FileAccess.file_exists(output):
		DirAccess.remove_absolute(output)
	return result

func _download_desktop(filename: String, runtime: PackedByteArray, game_data: PackedByteArray) -> Error:
	var linux := filename == "OpenHeroes1-Linux.zip"
	var executable_name := "OpenHeroes1.x86_64" if linux else "OpenHeroes1.exe"
	var stage := OS.get_temp_dir().path_join("openheroes1-desktop-%d" % Time.get_ticks_usec())
	var runtime_path := stage + ".zip"
	var source := FileAccess.open(runtime_path, FileAccess.WRITE)
	if source == null:
		return FileAccess.get_open_error()
	var stored := source.store_buffer(runtime)
	source.close()
	var reader := ZIPReader.new()
	var result := reader.open(runtime_path) if stored else ERR_FILE_CANT_WRITE
	var executable := PackedByteArray()
	if result == OK:
		var pack := EmbeddedPack.merge(reader.read_file("OpenHeroes1.pck"), game_data)
		executable = EmbeddedPack.append_to_executable(reader.read_file(executable_name), pack)
		reader.close()
	DirAccess.remove_absolute(runtime_path)
	if executable.is_empty():
		return ERR_FILE_CORRUPT
	if not linux:
		JavaScriptBridge.download_buffer(executable, executable_name)
		return OK
	# Browsers cannot set the executable bit on a raw download. Preserve it in
	# the ZIP so extracting it yields only the ready-to-run Linux executable.
	var zip := ZIPPacker.new()
	var output := stage + "-with-data.zip"
	result = zip.open(output)
	if result == OK:
		result = _zip_entry(zip, executable_name, executable, 0x1ed) # 0755
		var close_error := zip.close()
		if result == OK:
			result = close_error
	if result == OK:
		var bytes := FileAccess.get_file_as_bytes(output)
		if bytes.is_empty():
			result = ERR_FILE_CANT_READ
		else:
			JavaScriptBridge.download_buffer(bytes, "OpenHeroes1-Linux-with-data.zip")
	DirAccess.remove_absolute(output)
	return result

static func _zip_entry(zip: ZIPPacker, filename: String, data: PackedByteArray, permissions: int = 0x1a4) -> Error:
	var error := zip.start_file(filename, permissions)
	if error != OK:
		return error
	error = zip.write_file(data)
	var close_error := zip.close_file()
	return close_error if error == OK else error

func _pick_files() -> void:
	_picker.pick(_receive_files, _begin_read)

func _on_read_started(_args: Array) -> void:
	_set_busy(true)
	_status.text = "Reading game files…"

func _on_files(args: Array) -> void:
	if args[1] != "":
		_update_buttons()
		_status.text = str(args[1])
		return
	var files: JavaScriptObject = args[0]
	var inputs := {}
	for i in int(files.length):
		var item: JavaScriptObject = files.at(i)
		var name := str(item.name).to_lower()
		if name != name.get_file() or not (name == "heroes.agg" or name.get_extension() in ["map", "cmp"]):
			continue
		if inputs.has(name):
			_update_buttons()
			_status.text = "Choose only one copy of each game file."
			return
		inputs[name] = JavaScriptBridge.js_buffer_to_packed_byte_array(item.data)
	if not inputs.has("heroes.agg") or inputs.size() < 2:
		_update_buttons()
		_status.text = "The folder needs HEROES.AGG and at least one .MAP or .CMP file."
		return
	_set_busy(true)
	_status.text = "Preparing game data locally. This may take a moment."
	await RenderingServer.frame_post_draw
	await get_tree().process_frame
	var error := PackBuilder.build(inputs, PACK)
	_update_buttons()
	if error != "":
		_status.text = error

func _open_game() -> void:
	if not ProjectSettings.load_resource_pack(PACK) or not ResourceLoader.exists("res://assets/art/heroes.png"):
		_status.text = "The saved game data could not be loaded. Select your files again."
		_has_game_data = false
		_set_busy(false)
		return
	get_node("/root/Game").setup_game_art()
	get_tree().reload_current_scene()
