package koboltwise

import "core:fmt"
import "core:os"
import "core:strings"

BATCH_SIZE :: 100

USAGE :: `koboltwise - send Kobalt highlights from a Kobo eReader to Readwise

Usage:
  koboltwise [options] <command>

Commands:
  init       Write a sample config file
  auth       Check that the Readwise token is valid
  status     List highlights on the eReader and whether they were sent
  sync       Send highlights that have not been sent yet
  forget     Clear the local record of sent highlights

Options:
  -c, --config <path>   Config file (default: ~/.config/koboltwise/config.ini)
  -n, --dry-run         With sync: show what would be sent without sending
  -a, --all             With status: also list highlights already sent
  -h, --help            Show this help
`

Options :: struct {
	command:     string,
	config_path: string,
	dry_run:     bool,
	all:         bool,
}

parse_args :: proc(args: []string) -> (opts: Options, ok: bool) {
	opts.config_path = default_config_path()
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		switch a {
		case "-h", "--help", "help":
			fmt.print(USAGE)
			os.exit(0)
		case "-c", "--config":
			if i + 1 >= len(args) {
				fmt.eprintln("error: --config needs a path")
				return opts, false
			}
			i += 1
			opts.config_path = expand_home(args[i])
		case "-n", "--dry-run":
			opts.dry_run = true
		case "-a", "--all":
			opts.all = true
		case:
			if strings.has_prefix(a, "-") {
				fmt.eprintfln("error: unknown option %s", a)
				return opts, false
			}
			if opts.command != "" {
				fmt.eprintfln("error: unexpected argument %s", a)
				return opts, false
			}
			opts.command = a
		}
	}
	if opts.command == "" {
		fmt.print(USAGE)
		return opts, false
	}
	return opts, true
}

main :: proc() {
	opts, ok := parse_args(os.args[1:])
	if !ok {
		os.exit(2)
	}

	if opts.command == "init" {
		os.exit(0 if write_sample_config(opts.config_path) else 1)
	}

	cfg, cfg_ok := load_config(opts.config_path)
	if !cfg_ok {
		os.exit(1)
	}

	success: bool
	switch opts.command {
	case "auth":
		success = cmd_auth(cfg)
	case "status":
		success = cmd_status(cfg, opts.all)
	case "sync":
		success = cmd_sync(cfg, opts.dry_run)
	case "forget":
		success = cmd_forget(cfg)
	case:
		fmt.eprintfln("error: unknown command %s\n", opts.command)
		fmt.eprint(USAGE)
		os.exit(2)
	}
	os.exit(0 if success else 1)
}

require_token :: proc(cfg: Config) -> bool {
	if cfg.token == "" {
		fmt.eprintfln("error: no Readwise token; set [readwise] token in %s or READWISE_TOKEN", cfg.config_path)
		return false
	}
	return true
}

cmd_auth :: proc(cfg: Config) -> bool {
	if !require_token(cfg) do return false
	http_init()
	valid, err := readwise_check_token(cfg.token)
	if err != "" {
		fmt.eprintfln("error: %s", err)
		return false
	}
	if !valid {
		fmt.eprintln("Readwise token is invalid")
		return false
	}
	fmt.println("Readwise token is valid")
	return true
}

cmd_status :: proc(cfg: Config, show_all: bool) -> bool {
	highlights := read_highlights(cfg) or_return
	state := state_open(cfg.state_path) or_return
	defer state_close(&state)

	pending, sent: int
	last_book := ""
	for h in highlights {
		done := state_is_submitted(&state, h)
		if done do sent += 1
		else do pending += 1
		if done && !show_all do continue

		if h.book != last_book {
			fmt.printfln("\n%s — %s", h.title, h.author if h.author != "" else "unknown author")
			last_book = h.book
		}
		mark := "sent" if done else "new "
		fmt.printfln("  [%s] %s", mark, preview(h.text, 90))
		if h.note != "" {
			fmt.printfln("         note: %s", preview(h.note, 80))
		}
	}
	fmt.printfln("\n%d highlight(s) on device: %d new, %d already sent", len(highlights), pending, sent)
	return true
}

cmd_sync :: proc(cfg: Config, dry_run: bool) -> bool {
	if !dry_run && !require_token(cfg) do return false

	highlights := read_highlights(cfg) or_return
	state := state_open(cfg.state_path) or_return
	defer state_close(&state)

	pending := make([dynamic]Highlight)
	for h in highlights {
		if !state_is_submitted(&state, h) {
			append(&pending, h)
		}
	}
	if len(pending) == 0 {
		fmt.println("Nothing new to send.")
		return true
	}

	if dry_run {
		for h in pending {
			fmt.printfln("would send: %s — %s", h.title, preview(h.text, 70))
		}
		fmt.printfln("%d highlight(s) would be sent", len(pending))
		return true
	}

	http_init()
	sent := 0
	for start := 0; start < len(pending); start += BATCH_SIZE {
		batch := pending[start:min(start + BATCH_SIZE, len(pending))]
		if err := readwise_post_highlights(cfg.token, batch); err != "" {
			fmt.eprintfln("error: %s", err)
			fmt.eprintfln("sent %d of %d highlight(s) before stopping", sent, len(pending))
			return false
		}
		if !state_mark_submitted(&state, batch) {
			// Readwise de-duplicates, so a later re-send is harmless.
			fmt.eprintln("warning: highlights were sent but not recorded; they will be re-sent next time")
			return false
		}
		sent += len(batch)
		free_all(context.temp_allocator)
	}
	fmt.printfln("Sent %d highlight(s) to Readwise.", sent)
	return true
}

cmd_forget :: proc(cfg: Config) -> bool {
	state := state_open(cfg.state_path) or_return
	defer state_close(&state)
	state_forget_all(&state) or_return
	fmt.println("Cleared the record of sent highlights. Readwise ignores exact duplicates, so re-syncing is safe.")
	return true
}

// Single-line preview, cut at a rune boundary.
preview :: proc(s: string, max_runes: int) -> string {
	flat, _ := strings.replace_all(s, "\n", " ", context.temp_allocator)
	n := 0
	for _, i in flat {
		if n == max_runes {
			return fmt.tprintf("%s…", flat[:i])
		}
		n += 1
	}
	return flat
}
