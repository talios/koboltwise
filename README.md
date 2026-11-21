# koboltwise

Sends highlights made in the [Kobalt](https://github.com/nicoverbruggen/kobalt)
reader on a Kobo eReader to [Readwise](https://readwise.io).

## Build

Uses [mise](https://mise.jdx.dev) to pin the Odin toolchain, plus the system
`libcurl` and `libsqlite3` (both ship with macOS). Entering the directory runs
`mise run install`.

```sh
mise run build-local   # builds dist/darwin-arm64/koboltwise
mise run test
mise run install       # tests, builds and copies to ~/.local/bin
mise run watch         # rebuild and test on changes
mise run update        # pin the latest Odin release in mise.toml
```

## Files

| What        | Default location                              | Override                              |
|-------------|-----------------------------------------------|---------------------------------------|
| Config      | `~/.config/koboltwise/config.ini`             | `-c <path>`, or `$XDG_CONFIG_HOME`    |
| Sent record | `~/.local/share/koboltwise/state.sqlite`      | `[state] path`, or `$XDG_DATA_HOME`   |
| Token       | `[readwise] token` in the config              | `$READWISE_TOKEN`                     |

## Setup

```sh
koboltwise init     # writes ~/.config/koboltwise/config.ini (mode 0600)
```

Edit the file to set your token from <https://readwise.io/access_token>, or
export `READWISE_TOKEN` instead. Then check it works:

```sh
koboltwise auth
```

## Use

```sh
koboltwise status            # highlights on the device not yet sent
koboltwise status --all      # include ones already sent
koboltwise sync --dry-run    # show what would be sent
koboltwise sync              # send new highlights
koboltwise forget            # clear the local record of sent highlights
```

## How it works

- Reads `<mount>/.adds/kobalt/kobalt.sqlite`, opened with SQLite's
  `immutable=1`, so nothing is ever written to the eReader.
- Highlights are rows in `entries` with `kind = 1`. The title comes from
  `library_books`/`books`, and the author from `library_books` or
  `reading_sessions`, falling back to the ` - Author` suffix of the file name.
- Each highlight is posted with its text, note, title, author, creation time
  and its order within the book, with `category=books` and
  `source_type=koboltwise`.
- Sent highlights are recorded in `~/.local/share/koboltwise/state.sqlite`,
  keyed by Kobalt's per-highlight UUID. A batch is recorded only after
  Readwise accepts it.

### Duplicates

Readwise de-duplicates on title, author, text and source URL, so re-sending an
identical highlight does nothing. The local record still prevents duplicates
when a book's title or author metadata changes between syncs, and saves API
calls. Note that editing a note on a highlight that was already sent is not
pushed to Readwise.

Kobalt colours are not sent: the create endpoint has no colour field.
