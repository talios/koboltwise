package koboltwise

// Local ledger of highlights already sent to Readwise.
//
// Readwise de-duplicates on (title, author, text, source_url), so posting the
// same highlight twice is harmless. The ledger still matters: it avoids
// needless API calls, it keeps a renamed book or corrected author from
// creating duplicates, and it lets `status` report what is pending.

import "core:fmt"
import "core:time"
import "sqlite"

State :: struct {
	db:     ^sqlite.DB,
	lookup: ^sqlite.Stmt,
	insert: ^sqlite.Stmt,
}

STATE_SCHEMA :: `
CREATE TABLE IF NOT EXISTS submitted (
    book         TEXT NOT NULL,
    entry_id     TEXT NOT NULL,
    title        TEXT NOT NULL,
    author       TEXT NOT NULL,
    text         TEXT NOT NULL,
    note         TEXT NOT NULL,
    submitted_at INTEGER NOT NULL,
    PRIMARY KEY (book, entry_id)
);
`

state_open :: proc(path: string) -> (s: State, ok: bool) {
	if !ensure_parent_dir(path) {
		return s, false
	}
	db, err := sqlite.open(sqlite.uri(path), {.Read_Write, .Create})
	if err != "" {
		fmt.eprintfln("error: could not open state database %s: %s", path, err)
		return s, false
	}
	s.db = db
	if e := sqlite.exec(db, STATE_SCHEMA); e != "" {
		fmt.eprintfln("error: could not initialise state database: %s", e)
		state_close(&s)
		return s, false
	}
	e: string
	if s.lookup, e = sqlite.prepare(db, "SELECT 1 FROM submitted WHERE book = ? AND entry_id = ?"); e != "" {
		fmt.eprintfln("error: %s", e)
		state_close(&s)
		return s, false
	}
	if s.insert, e = sqlite.prepare(db,
		`INSERT OR REPLACE INTO submitted (book, entry_id, title, author, text, note, submitted_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?)`); e != "" {
		fmt.eprintfln("error: %s", e)
		state_close(&s)
		return s, false
	}
	return s, true
}

state_close :: proc(s: ^State) {
	if s.lookup != nil do sqlite.finalize(s.lookup)
	if s.insert != nil do sqlite.finalize(s.insert)
	if s.db != nil do sqlite.close(s.db)
	s^ = {}
}

state_is_submitted :: proc(s: ^State, h: Highlight) -> bool {
	sqlite.reset(s.lookup)
	sqlite.bind_text(s.lookup, 1, h.book)
	sqlite.bind_text(s.lookup, 2, h.id)
	return sqlite.step(s.lookup) == .Row
}

// Records a batch inside one transaction, so a crash can't half-record it.
state_mark_submitted :: proc(s: ^State, batch: []Highlight) -> bool {
	sqlite.exec(s.db, "BEGIN")
	now := time.time_to_unix(time.now())
	for h in batch {
		sqlite.reset(s.insert)
		sqlite.bind_text(s.insert, 1, h.book)
		sqlite.bind_text(s.insert, 2, h.id)
		sqlite.bind_text(s.insert, 3, h.title)
		sqlite.bind_text(s.insert, 4, h.author)
		sqlite.bind_text(s.insert, 5, h.text)
		sqlite.bind_text(s.insert, 6, h.note)
		sqlite.bind_i64(s.insert, 7, now)
		if sqlite.step(s.insert) != .Done {
			fmt.eprintfln("error: could not record highlight %s: %s", h.id, sqlite.errmsg(s.db))
			sqlite.exec(s.db, "ROLLBACK")
			return false
		}
	}
	if e := sqlite.exec(s.db, "COMMIT"); e != "" {
		fmt.eprintfln("error: could not commit state: %s", e)
		return false
	}
	return true
}

state_forget_all :: proc(s: ^State) -> bool {
	if e := sqlite.exec(s.db, "DELETE FROM submitted"); e != "" {
		fmt.eprintfln("error: %s", e)
		return false
	}
	return true
}
