extends Node
## Sound effects and music. Every file in assets/audio is an ElevenLabs take picked by
## ear and installed by tools/sfx-install.py, with its provenance in tools/sfx-provenance/;
## replace one through that pipeline instead of editing the audio by hand.
##
## Music is Suno tracks served by the site (web/music, listed in data/music.json by
## tools/encode-music.py), fetched one at a time so the .pck stays small and a player
## downloads only what they hear. Each set plays its tracks in turn from a random
## start: "run" (synthwave) during waves and the cash-out choice, "lounge"
## (vaporwave) on the menu and results. Fever speeds up whatever is playing.
##
## On the web each track streams from the site through an <audio> element (WebMusic), so
## none sits whole in memory. Where that can't play Ogg (iOS before 18.4), the track is
## fetched whole as above and played with stream playback, not the web's default sample,
## which would decode it into memory and keep it there.
##
## Only one-shot effects are packed (assets/audio), because a tap has to sound the
## moment it lands. Anything long (music, ambience beds, room tone, loop layers) is served
## by the site and fetched when it is about to play, never packed into the .pck every
## player downloads before the game starts; `make test` fails on packed audio over 6 s.
##
## Ambience is sets of beds (seamless 20 to 30 s loops, web/ambient/<name>.<hash>.ogg,
## listed per set in data/ambient.json) on its own "Ambient" bus, AMBIENT_DB under the
## effects. ambient(set) plays a set's beds back to back in shuffled order, each
## crossfading into the next over 5 to 7 s and never into itself; ambient("") fades it
## out. Each bed is fetched (HTTPRequest, a few hundred KB) while the one before it plays
## and kept once fetched; a fetch that fails leaves the ambience quiet and is tried again
## AMBIENT_RETRY seconds on. It follows the Sound switch, does nothing while the index is
## empty, and never touches the network in headless runs (the tests). To add a set:
##   1. encode each bed as Ogg Vorbis and copy it to web/ambient/<name>.<first 10 hex of
##      its sha256>.ogg (a new name for new bytes, since the site serves them as immutable);
##   2. list the file names under the set's name in data/ambient.json, e.g.
##      {"lobby": ["lobby_1.0123456789.ogg", "lobby_2.abcdef0123.ogg"]};
##   3. call Sfx.ambient(&"lobby") where that ambience should start.

const NAMES := [
	"pin", "fire", "dry", "zap", "clash", "dent", "kill", "hit", "shield", "saucer",
	"jackpot", "start", "pocket", "catch", "tulip", "drop", "spin", "reel", "reach",
	"prize", "fever", "clear", "bust", "cashout", "select",
]
const VOICES := 16
## With tracks at -18 LUFS (tools/encode-music.py) the music plays at about -24 LUFS.
const MUSIC_DB := -6.0
const MUSIC_INDEX := "res://data/music.json"
## Where the tracks live off the web build (the editor, desktop runs).
const SITE := "https://pachinko.twinspear.com"
const SILENT_DB := -60.0
const FADE_IN := 2.0
const FADE_OUT := 1.2
## Each ambience set's bed files, served under <site>/ambient/.
const AMBIENT_INDEX := "res://data/ambient.json"
## The ambience bus sits this far under the effects.
const AMBIENT_DB := -18.0
## Seconds a set takes to fade in or out when it starts or stops.
const AMBIENT_FADE := 2.5
## Each bed crossfades into the next over a random time in this range (seconds).
const AMBIENT_XFADE := Vector2(5.0, 7.0)
## A bed that couldn't be fetched is tried again after this many seconds.
const AMBIENT_RETRY := 30.0

var _streams := {}  # effect name -> AudioStream
var _players: Array[AudioStreamPlayer] = []
var _next := 0
var _music: AudioStreamPlayer
var _fade: Tween
var _base := ""
var _sets := {}  # set name -> Array of file names, in play order
var _set := &"lounge"
var _turn := {}  # set name -> index of the next track
var _want := ""  # the track that should be playing (or downloading)
var _tracks := {}  # file name -> AudioStreamOggVorbis, kept once fetched
var _fetching := {}  # file name -> true while its request is out
var _web: WebMusic  # the browser's player, or null off the web and where it can't play Ogg
var _retired: WebMusic  # kept after a failure so its callbacks outlive events still coming
var _web_on := false  # a track is playing on _web (or waiting there for the first tap)
var _deck := 0  # the _web deck in use
var _switch := 0  # bumped on every change of set, so a stale switch does nothing
var _ambient_index := {}  # set name -> Array of bed file names (data/ambient.json)
var _ambient_want := ""  # the set the game asked for, playing or not
var _ambient_set := ""  # the set playing, or "" for none
var _ambient: AudioStreamPlayer  # the bed playing (or fading in)
var _ambient_bag: Array[String] = []  # beds left in this shuffle
var _ambient_gen := 0  # bumped on every change of set, so a stale crossfade or fetch does nothing
var _bed_streams := {}  # file name -> AudioStreamOggVorbis, kept once fetched
var _bed_fetching := {}  # file name -> Array of callbacks waiting for it


func _ready() -> void:
	for n: String in NAMES:
		_streams[StringName(n)] = load("res://assets/audio/%s.wav" % n)
	for i in VOICES:
		var p := AudioStreamPlayer.new()
		add_child(p)
		_players.append(p)
	_music = AudioStreamPlayer.new()
	_music.volume_db = MUSIC_DB
	_music.finished.connect(_next_track)
	add_child(_music)
	var bus := AudioServer.bus_count
	AudioServer.add_bus(bus)
	AudioServer.set_bus_name(bus, "Ambient")
	AudioServer.set_bus_volume_db(bus, AMBIENT_DB)
	# Headless runs are the tests; they never need the network.
	if DisplayServer.get_name() == "headless":
		return
	_base = str(JavaScriptBridge.eval("location.origin", true)) if OS.has_feature("web") else SITE
	if OS.has_feature("web"):
		_music.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	_web = WebMusic.open()
	if _web:
		_web.ended.connect(func(deck: int) -> void:
			if _web and _web_on and deck == _deck:
				_web_on = false
				_next_track())
		_web.failed.connect(_web_failed)
	var index: Variant = JSON.parse_string(FileAccess.get_file_as_string(MUSIC_INDEX))
	if index is Dictionary:
		_sets = index
	var beds: Variant = JSON.parse_string(FileAccess.get_file_as_string(AMBIENT_INDEX))
	if beds is Dictionary:
		_ambient_index = beds
	Profile.changed.connect(_sync_music)
	Profile.changed.connect(_sync_ambient)
	_sync_music()
	_sync_ambient()


func play(name: StringName, pitch := 1.0, volume_db := 0.0) -> void:
	if not Profile.sound:
		return
	var p := _players[_next]
	_next = (_next + 1) % VOICES
	p.stream = _streams[name]
	p.pitch_scale = pitch
	p.volume_db = volume_db
	p.play()


## Fever speeds the music up a touch.
func set_fever(on: bool) -> void:
	_music.pitch_scale = 1.12 if on else 1.0
	if _web:
		_web.set_speed(_deck, _music.pitch_scale)


## Switch to a music set ("run" or "lounge"): the current track fades out and the
## set's next one fades in. Nothing happens when that set is already playing.
func music_for(set_name: StringName) -> void:
	if set_name == _set:
		return
	_set = set_name
	if not Profile.music or _base == "":
		return
	_switch += 1
	if _web_on:
		_stop_web(FADE_OUT)
		var id := _switch
		get_tree().create_timer(FADE_OUT).timeout.connect(func() -> void:
			if id == _switch:
				_next_track())
	elif _music.playing:
		_tween_volume(SILENT_DB, FADE_OUT).finished.connect(func() -> void:
			_music.stop()
			_next_track())
	else:
		_next_track()


func _sync_music() -> void:
	if not Profile.music:
		if _fade:
			_fade.kill()
		_music.stop()
		_stop_web(0.2)
		_want = ""
	elif not _playing() and _want == "":
		_next_track()


func _next_track() -> void:
	var files: Array = _sets.get(String(_set), [])
	if not Profile.music or files.is_empty():
		return
	var i: int = _turn.get(_set, randi() % files.size())
	_turn[_set] = (i + 1) % files.size()
	_want = files[i]
	_fetch(_want)


func _fetch(file: String) -> void:
	if _web or _tracks.has(file):
		_arrived(file)
		return
	if _fetching.has(file):
		return
	_fetching[file] = true
	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(func(result: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
		req.queue_free()
		_fetching.erase(file)
		var stream: AudioStreamOggVorbis = null
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			stream = AudioStreamOggVorbis.load_from_buffer(body)
		if stream == null:
			push_warning("music: could not load %s (result %d, HTTP %d)" % [file, result, code])
			if file == _want:
				_want = ""
			return
		_tracks[file] = stream
		_arrived(file))
	if req.request("%s/music/%s" % [_base, file]) != OK:
		push_warning("music: request for %s failed to start" % file)
		req.queue_free()
		_fetching.erase(file)
		if file == _want:
			_want = ""


## A track is in memory: start it if it is the one wanted, then fetch the set's next
## one in the background so the change between tracks has no gap.
func _arrived(file: String) -> void:
	if file != _want or not Profile.music or _playing():
		return
	if _web:
		_deck = 1 - _deck
		_web_on = true
		_web.play(_deck, "%s/music/%s" % [_base, file], MUSIC_DB, FADE_IN, _music.pitch_scale)
		return
	_music.stream = _tracks[file]
	_music.volume_db = SILENT_DB
	_music.play()
	_tween_volume(MUSIC_DB, FADE_IN)
	var files: Array = _sets.get(String(_set), [])
	var upcoming: String = files[_turn.get(_set, 0)]
	if not _tracks.has(upcoming):
		_fetch(upcoming)


func _tween_volume(db: float, seconds: float) -> Tween:
	if _fade:
		_fade.kill()
	_fade = create_tween()
	_fade.tween_property(_music, "volume_db", db, seconds)
	return _fade


## Whether a track is playing, on the browser's player or Godot's.
func _playing() -> bool:
	return _web_on if _web else _music.playing


func _stop_web(fade: float) -> void:
	if _web and _web_on:
		_web_on = false
		_web.fade_out(_deck, fade)


## The browser's player couldn't play a track: download and play music through Godot from
## now on, starting with the track that should be playing.
func _web_failed(_failed_deck: int) -> void:
	if not _web:
		return
	push_warning("music: the browser could not stream it; downloading instead")
	_stop_web(FADE_OUT)
	_retired = _web
	_web = null
	_web_on = false
	if _want != "":
		_fetch(_want)


## Play an ambience set from data/ambient.json (its beds crossfading in shuffled order),
## or stop the ambience with "". A set already playing carries on; an unknown or empty
## set is silence.
func ambient(set_name: String) -> void:
	_ambient_want = set_name
	_sync_ambient()


## Start, swap or stop the beds to match the set asked for and the Sound switch.
func _sync_ambient() -> void:
	var want := _ambient_want
	if not Profile.sound or _base == "" or _beds(want).is_empty():
		want = ""
	if want == _ambient_set:
		return
	_ambient_set = want
	_ambient_gen += 1
	_ambient_bag.clear()
	if _ambient:
		_fade_bed(_ambient, SILENT_DB, AMBIENT_FADE * 0.6, true)
		_ambient = null
	if want != "":
		_refill_bag("")
		_next_bed(AMBIENT_FADE, true)


func _beds(set_name: String) -> Array:
	var files: Variant = _ambient_index.get(set_name, [])
	return files if files is Array else []


## A new shuffle of the set, which never starts with `last`, so no bed crossfades into
## itself across the end of a shuffle.
func _refill_bag(last: String) -> void:
	_ambient_bag.assign(_beds(_ambient_set))
	_ambient_bag.shuffle()
	if _ambient_bag.size() > 1 and _ambient_bag.back() == last:
		_ambient_bag.reverse()


## Fade the next bed of the shuffle in over `fade_in` seconds once it has arrived (the
## one playing fades out over the same time), then fetch the bed after it and plan the
## crossfade into it.
func _next_bed(fade_in: float, first := false) -> void:
	var file: String = _ambient_bag.pop_back()
	if _ambient_bag.is_empty():
		_refill_bag(file)
	var gen := _ambient_gen
	_fetch_bed(file, func(stream: AudioStreamOggVorbis) -> void:
		if gen != _ambient_gen:
			return
		if stream == null:  # offline or a failed fetch: the bed playing runs out, try again later
			get_tree().create_timer(AMBIENT_RETRY).timeout.connect(func() -> void:
				if gen == _ambient_gen:
					_next_bed(AMBIENT_FADE, first))
			return
		_start_bed(stream, fade_in, first)
		_fetch_bed(_ambient_bag.back(), func(_s: AudioStreamOggVorbis) -> void: pass))


func _start_bed(stream: AudioStreamOggVorbis, fade_in: float, first: bool) -> void:
	stream.loop = false
	var length := stream.get_length()
	var xfade := randf_range(AMBIENT_XFADE.x, AMBIENT_XFADE.y)
	# the first bed starts somewhere inside, so a set doesn't always open the same way
	var from := randf() * maxf(0.0, length - 3.0 * xfade) if first else 0.0
	var p := AudioStreamPlayer.new()
	p.bus = &"Ambient"
	p.stream = stream
	if OS.has_feature("web"):
		p.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	p.volume_db = SILENT_DB
	add_child(p)
	p.play(from)
	_fade_bed(p, 0.0, fade_in, false)
	if _ambient:
		_fade_bed(_ambient, SILENT_DB, fade_in, true)
	_ambient = p
	var gen := _ambient_gen
	get_tree().create_timer(maxf(1.0, length - from - xfade)).timeout.connect(func() -> void:
		if gen == _ambient_gen:
			_next_bed(xfade))


## Hand `done` the bed's stream once it is in memory (null if it can't be had).
func _fetch_bed(file: String, done: Callable) -> void:
	if _bed_streams.has(file):
		done.call(_bed_streams[file])
		return
	if _bed_fetching.has(file):
		_bed_fetching[file].append(done)
		return
	_bed_fetching[file] = [done]
	var req := HTTPRequest.new()
	add_child(req)
	var finish := func(stream: AudioStreamOggVorbis) -> void:
		if stream:
			_bed_streams[file] = stream
		var waiting: Array = _bed_fetching[file]
		_bed_fetching.erase(file)
		for cb: Callable in waiting:
			cb.call(stream)
	req.request_completed.connect(func(result: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
		req.queue_free()
		var stream: AudioStreamOggVorbis = null
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			stream = AudioStreamOggVorbis.load_from_buffer(body)
		if stream == null:
			push_warning("ambience: could not load %s (result %d, HTTP %d)" % [file, result, code])
		finish.call(stream))
	if req.request("%s/ambient/%s" % [_base, file]) != OK:
		push_warning("ambience: request for %s failed to start" % file)
		req.queue_free()
		finish.call(null)


func _fade_bed(p: AudioStreamPlayer, db: float, seconds: float, free_after: bool) -> void:
	var tw := create_tween()
	tw.tween_property(p, "volume_db", db, seconds)
	if free_after:
		tw.finished.connect(p.queue_free)
