// Package sqlite is a small client for the system SQLite library: open a
// database, run statements, bind parameters and read rows.
package sqlite

import "core:c"
import "core:fmt"
import "core:strings"

foreign import lib "system:sqlite3"

DB :: struct {}
Stmt :: struct {}

// Flags for `open`. Bit positions match SQLITE_OPEN_* in sqlite3.h.
Open_Flag :: enum c.int {
	Read_Only  = 0, // SQLITE_OPEN_READONLY  0x01
	Read_Write = 1, // SQLITE_OPEN_READWRITE 0x02
	Create     = 2, // SQLITE_OPEN_CREATE    0x04
	URI        = 6, // SQLITE_OPEN_URI       0x40
}
Open_Flags :: bit_set[Open_Flag; c.int]

Step_Result :: enum {
	Row,   // a row is ready to read
	Done,  // the statement has finished
	Error, // see `errmsg`
}

@(private) SQLITE_OK   :: 0
@(private) SQLITE_ROW  :: 100
@(private) SQLITE_DONE :: 101

// Tells SQLite to copy bound text, so callers may free it right away.
@(private) SQLITE_TRANSIENT :: rawptr(~uintptr(0))

@(private, default_calling_convention = "c")
foreign lib {
	sqlite3_open_v2      :: proc(filename: cstring, db: ^^DB, flags: Open_Flags, vfs: cstring) -> c.int ---
	sqlite3_close_v2     :: proc(db: ^DB) -> c.int ---
	sqlite3_errmsg       :: proc(db: ^DB) -> cstring ---
	sqlite3_exec         :: proc(db: ^DB, sql: cstring, cb: rawptr, arg: rawptr, errmsg: ^cstring) -> c.int ---
	sqlite3_prepare_v2   :: proc(db: ^DB, sql: cstring, n: c.int, stmt: ^^Stmt, tail: ^cstring) -> c.int ---
	sqlite3_step         :: proc(stmt: ^Stmt) -> c.int ---
	sqlite3_reset        :: proc(stmt: ^Stmt) -> c.int ---
	sqlite3_finalize     :: proc(stmt: ^Stmt) -> c.int ---
	sqlite3_bind_text    :: proc(stmt: ^Stmt, idx: c.int, text: [^]u8, n: c.int, destructor: rawptr) -> c.int ---
	sqlite3_bind_int64   :: proc(stmt: ^Stmt, idx: c.int, value: i64) -> c.int ---
	sqlite3_column_text  :: proc(stmt: ^Stmt, col: c.int) -> [^]u8 ---
	sqlite3_column_bytes :: proc(stmt: ^Stmt, col: c.int) -> c.int ---
	sqlite3_column_int64 :: proc(stmt: ^Stmt, col: c.int) -> i64 ---
	sqlite3_free         :: proc(ptr: rawptr) ---
}

// Opens a database. `name` may be a plain path or a `file:` URI (see `uri`).
// On failure `err` holds SQLite's message.
open :: proc(name: string, flags: Open_Flags) -> (db: ^DB, err: string) {
	cname := strings.clone_to_cstring(name, context.temp_allocator)
	if rc := sqlite3_open_v2(cname, &db, flags + {.URI}, nil); rc != SQLITE_OK {
		err = strings.clone_from_cstring(sqlite3_errmsg(db))
		sqlite3_close_v2(db)
		return nil, err
	}
	return db, ""
}

close :: proc(db: ^DB) {
	sqlite3_close_v2(db)
}

// The message for the most recent failure on this connection.
errmsg :: proc(db: ^DB) -> string {
	return strings.clone_from_cstring(sqlite3_errmsg(db))
}

// Runs one or more statements that return no rows.
exec :: proc(db: ^DB, sql: string) -> (err: string) {
	csql := strings.clone_to_cstring(sql, context.temp_allocator)
	msg: cstring
	if rc := sqlite3_exec(db, csql, nil, nil, &msg); rc != SQLITE_OK {
		err = strings.clone_from_cstring(msg)
		sqlite3_free(rawptr(msg))
	}
	return
}

prepare :: proc(db: ^DB, sql: string) -> (stmt: ^Stmt, err: string) {
	csql := strings.clone_to_cstring(sql, context.temp_allocator)
	if rc := sqlite3_prepare_v2(db, csql, -1, &stmt, nil); rc != SQLITE_OK {
		return nil, errmsg(db)
	}
	return stmt, ""
}

step :: proc(stmt: ^Stmt) -> Step_Result {
	switch sqlite3_step(stmt) {
	case SQLITE_ROW:  return .Row
	case SQLITE_DONE: return .Done
	}
	return .Error
}

// Readies a statement to run again. Bound values are kept until rebound.
reset :: proc(stmt: ^Stmt) {
	sqlite3_reset(stmt)
}

finalize :: proc(stmt: ^Stmt) {
	sqlite3_finalize(stmt)
}

// Parameter indexes start at 1. An empty string binds as '' rather than NULL.
bind_text :: proc(stmt: ^Stmt, idx: int, value: string) {
	// An empty Odin string may have a nil data pointer, which SQLite would
	// bind as NULL, so point at a static empty string instead.
	@(static) empty := [1]u8{0}
	data := raw_data(value)
	if data == nil {
		data = raw_data(empty[:])
	}
	sqlite3_bind_text(stmt, c.int(idx), data, c.int(len(value)), SQLITE_TRANSIENT)
}

bind_i64 :: proc(stmt: ^Stmt, idx: int, value: i64) {
	sqlite3_bind_int64(stmt, c.int(idx), value)
}

// Column indexes start at 0. Returns a copy made with `allocator`.
column_text :: proc(stmt: ^Stmt, col: int, allocator := context.allocator) -> string {
	p := sqlite3_column_text(stmt, c.int(col))
	n := sqlite3_column_bytes(stmt, c.int(col))
	if p == nil || n <= 0 {
		return ""
	}
	return strings.clone(string(p[:n]), allocator)
}

column_i64 :: proc(stmt: ^Stmt, col: int) -> i64 {
	return sqlite3_column_int64(stmt, c.int(col))
}

// Builds a `file:` URI for `path`, escaping the characters that are special
// in SQLite URIs, with an optional query such as "immutable=1".
uri :: proc(path: string, query := "", allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "file:")
	for ch in transmute([]u8)path {
		switch ch {
		case '?', '#', '%':
			fmt.sbprintf(&b, "%%%02X", ch)
		case:
			strings.write_byte(&b, ch)
		}
	}
	if query != "" {
		strings.write_byte(&b, '?')
		strings.write_string(&b, query)
	}
	return strings.to_string(b)
}
