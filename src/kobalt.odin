package koboltwise

// Reads highlights from Kobalt's kobalt.sqlite database.
//
// Relevant schema (observed on device):
//   books(book TEXT PK, identity TEXT, fingerprint TEXT, title TEXT)
//   entries(book, kind INTEGER, id TEXT, ordinal INTEGER, start, end, text,
//           chapter, created TEXT (ISO 8601 UTC), color, style, note, ...)
//   library_books(key, folder, name, title, author, ...)
//   reading_sessions(book, identity, title, author, ...)
// entries.kind is 1 for highlights; 0 holds bookmarks.

import "core:fmt"
import "core:os"
import "core:strings"
import "sqlite"

ENTRY_KIND_HIGHLIGHT :: 1

Highlight :: struct {
	book:     string, // Kobalt book key, e.g. "file-<sha256>"
	id:       string, // Kobalt entry UUID, stable per highlight
	ordinal:  i64,
	text:     string,
	note:     string,
	chapter:  string,
	created:  string, // ISO 8601, e.g. 2026-11-15T10:49:17Z
	color:    string,
	title:    string,
	author:   string,
	identity: string, // file:///mnt/onboard/... path of the book on the device
}

// Picks a title and author for each book from whichever source has them.
// library_books may be empty, so reading_sessions is consulted too, and
// as a last resort the author is parsed from the file name.
HIGHLIGHT_QUERY :: `
SELECT e.book, e.id, e.ordinal, e.text, e.note, e.chapter, e.created, e.color,
       COALESCE(NULLIF(lb.title, ''), NULLIF(b.title, ''), NULLIF(rs.title, ''), '') AS title,
       COALESCE(NULLIF(lb.author, ''), NULLIF(rs.author, ''), '') AS author,
       b.identity
FROM entries e
JOIN books b ON b.book = e.book
LEFT JOIN library_books lb ON lb.key = b.identity
LEFT JOIN (
    SELECT book, title, author FROM reading_sessions
    WHERE author <> ''
    GROUP BY book HAVING started = MAX(started)
) rs ON rs.book = e.book
WHERE e.kind = 1 AND e.text <> ''
ORDER BY title, e.book, e.ordinal
`

read_highlights :: proc(cfg: Config) -> (out: [dynamic]Highlight, ok: bool) {
	path := kobalt_db_path(cfg)
	if !os.exists(path) {
		fmt.eprintfln("error: Kobalt database not found at %s", path)
		fmt.eprintfln("       is the eReader mounted at %s? (set [kobo] mount in %s)", cfg.mount, cfg.config_path)
		return out, false
	}

	// immutable=1 opens the file strictly read-only and stops SQLite from
	// creating journal or lock files on the eReader.
	db, err := sqlite.open(sqlite.uri(path, "immutable=1"), {.Read_Only})
	if err != "" {
		fmt.eprintfln("error: could not open %s: %s", path, err)
		return out, false
	}
	defer sqlite.close(db)

	stmt, perr := sqlite.prepare(db, HIGHLIGHT_QUERY)
	if perr != "" {
		fmt.eprintfln("error: unexpected Kobalt database schema: %s", perr)
		return out, false
	}
	defer sqlite.finalize(stmt)

	for sqlite.step(stmt) == .Row {
		h := Highlight {
			book     = sqlite.column_text(stmt, 0),
			id       = sqlite.column_text(stmt, 1),
			ordinal  = sqlite.column_i64(stmt, 2),
			text     = strings.trim_space(sqlite.column_text(stmt, 3)),
			note     = strings.trim_space(sqlite.column_text(stmt, 4)),
			chapter  = sqlite.column_text(stmt, 5),
			created  = sqlite.column_text(stmt, 6),
			color    = sqlite.column_text(stmt, 7),
			title    = sqlite.column_text(stmt, 8),
			author   = normalise_author(sqlite.column_text(stmt, 9)),
			identity = sqlite.column_text(stmt, 10),
		}
		if h.author == "" {
			h.author = author_from_identity(h.identity)
		}
		if h.title == "" {
			h.title = title_from_identity(h.identity)
		}
		append(&out, h)
	}
	return out, true
}

// Kobalt separates multiple authors with newlines.
normalise_author :: proc(author: string) -> string {
	parts := strings.split_lines(strings.trim_space(author), context.temp_allocator)
	kept := make([dynamic]string, context.temp_allocator)
	for p in parts {
		if t := strings.trim_space(p); t != "" {
			append(&kept, t)
		}
	}
	return strings.join(kept[:], ", ")
}

// "file:///mnt/onboard/Forte, Tiago/The PARA Method - Tiago Forte.kepub.epub"
// -> "The PARA Method - Tiago Forte"
book_file_stem :: proc(identity: string) -> string {
	name := identity
	if i := strings.last_index_byte(name, '/'); i >= 0 {
		name = name[i + 1:]
	}
	for ext in ([]string{".kepub.epub", ".epub", ".pdf", ".cbz", ".fb2", ".txt"}) {
		if strings.has_suffix(strings.to_lower(name, context.temp_allocator), ext) {
			return name[:len(name) - len(ext)]
		}
	}
	return name
}

// Calibre-style names end in " - Author Name".
author_from_identity :: proc(identity: string) -> string {
	stem := book_file_stem(identity)
	if i := strings.last_index(stem, " - "); i >= 0 {
		return strings.clone(strings.trim_space(stem[i + 3:]))
	}
	return ""
}

title_from_identity :: proc(identity: string) -> string {
	stem := book_file_stem(identity)
	if i := strings.last_index(stem, " - "); i >= 0 {
		return strings.clone(strings.trim_space(stem[:i]))
	}
	return strings.clone(stem)
}
