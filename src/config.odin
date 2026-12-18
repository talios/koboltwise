package koboltwise

import "core:encoding/ini"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

DEFAULT_MOUNT :: "/Volumes/KoBOeReader"

// Location of the Kobalt database relative to the eReader's mount point.
KOBALT_DB_RELATIVE :: ".adds/kobalt/kobalt.sqlite"

Config :: struct {
	config_path: string,
	mount:       string, // where the eReader is mounted
	token:       string, // Readwise access token
	state_path:  string, // local ledger of submitted highlights
}

SAMPLE_CONFIG :: `# koboltwise configuration

[kobo]
# Where the Kobo eReader is mounted.
mount = /Volumes/KoBOeReader

[readwise]
# Get your token from https://readwise.io/access_token
# The READWISE_TOKEN environment variable overrides this value.
token =

[state]
# Local database recording which highlights have been sent to Readwise.
# Defaults to ~/.local/share/koboltwise/state.sqlite
# path =
`

home_dir :: proc() -> string {
	home, err := os.user_home_dir(context.allocator)
	if err != nil {
		return "."
	}
	return home
}

expand_home :: proc(path: string) -> string {
	if path == "~" {
		return home_dir()
	}
	if strings.has_prefix(path, "~/") {
		return join({home_dir(), path[2:]})
	}
	return path
}

join :: proc(parts: []string) -> string {
	p, _ := filepath.join(parts, context.allocator)
	return p
}

default_config_path :: proc() -> string {
	if xdg, ok := os.lookup_env("XDG_CONFIG_HOME", context.allocator); ok && xdg != "" {
		return join({xdg, "koboltwise", "config.ini"})
	}
	return join({home_dir(), ".config", "koboltwise", "config.ini"})
}

default_state_path :: proc() -> string {
	if xdg, ok := os.lookup_env("XDG_DATA_HOME", context.allocator); ok && xdg != "" {
		return join({xdg, "koboltwise", "state.sqlite"})
	}
	return join({home_dir(), ".local", "share", "koboltwise", "state.sqlite"})
}

// Loads the config file. A missing file is not an error: defaults are used.
load_config :: proc(path: string) -> (cfg: Config, ok: bool) {
	cfg.config_path = path
	cfg.mount = DEFAULT_MOUNT
	cfg.state_path = default_state_path()

	if os.exists(path) {
		m, err := ini.load_map_from_path(path, context.allocator)
		if err != nil {
			fmt.eprintfln("error: could not read config file %s: %v", path, err)
			return cfg, false
		}
		if v := ini_get(m, "kobo", "mount"); v != "" {
			cfg.mount = expand_home(v)
		}
		if v := ini_get(m, "readwise", "token"); v != "" {
			cfg.token = v
		}
		if v := ini_get(m, "state", "path"); v != "" {
			cfg.state_path = expand_home(v)
		}
	}

	if env, found := os.lookup_env("READWISE_TOKEN", context.allocator); found && env != "" {
		cfg.token = env
	}
	return cfg, true
}

// Looks up section.key, returning "" when either is missing. Indexing a
// missing section directly (m["x"]["y"]) dereferences a nil map and crashes.
ini_get :: proc(m: ini.Map, section, key: string) -> string {
	sec, has_section := m[section]
	if !has_section {
		return ""
	}
	return strings.trim_space(sec[key] or_else "")
}

// Creates the directory that will hold `path`, if it has one and it's missing.
// A bare file name or ":memory:" has no directory part, so nothing is created.
ensure_parent_dir :: proc(path: string) -> bool {
	dir := filepath.dir(path)
	if dir == "" || dir == "." || os.is_dir(dir) {
		return true
	}
	if err := os.make_directory_all(dir); err != nil {
		fmt.eprintfln("error: could not create %s: %v", dir, err)
		return false
	}
	return true
}

kobalt_db_path :: proc(cfg: Config) -> string {
	return join({cfg.mount, KOBALT_DB_RELATIVE})
}

write_sample_config :: proc(path: string) -> bool {
	if os.exists(path) {
		fmt.eprintfln("config already exists at %s; not overwriting", path)
		return false
	}
	if !ensure_parent_dir(path) {
		return false
	}
	if err := os.write_entire_file(path, SAMPLE_CONFIG, os.Permissions{.Read_User, .Write_User}); err != nil {
		fmt.eprintfln("error: could not write %s: %v", path, err)
		return false
	}
	fmt.printfln("wrote %s", path)
	return true
}
