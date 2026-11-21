package koboltwise

import "core:encoding/json"
import "core:testing"

@(test)
test_readwise_payload :: proc(t: ^testing.T) {
	h := Highlight {
		book    = "file-abc",
		id      = "edd51d70",
		ordinal = 0,
		text    = "projects end, while areas continue indefinitely.",
		created = "2026-11-15T10:49:17Z",
		title   = "The PARA Method",
		author  = "Tiago Forte",
	}
	data, err := json.marshal(Readwise_Request{highlights = {to_readwise(h)}}, allocator = context.temp_allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(data),
		`{"highlights":[{"text":"projects end, while areas continue indefinitely.","title":"The PARA Method",` +
		`"author":"Tiago Forte","source_type":"koboltwise","category":"books","location":1,` +
		`"location_type":"order","highlighted_at":"2026-11-15T10:49:17Z"}]}`)
}

@(test)
test_identity_fallbacks :: proc(t: ^testing.T) {
	id := "file:///mnt/onboard/Forte, Tiago/The PARA Method - Tiago Forte.kepub.epub"
	author := author_from_identity(id)
	defer delete(author)
	title := title_from_identity(id)
	defer delete(title)
	authors := normalise_author("Alok Pota\nJawahar Puvvala\n")
	defer delete(authors)

	testing.expect_value(t, author, "Tiago Forte")
	testing.expect_value(t, title, "The PARA Method")
	testing.expect_value(t, authors, "Alok Pota, Jawahar Puvvala")
}

// Regression: an empty note was bound as NULL and broke the NOT NULL column.
@(test)
test_state_records_empty_note :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	s, ok := state_open(":memory:")
	testing.expect(t, ok)
	defer state_close(&s)

	h := Highlight{book = "file-abc", id = "edd51d70", text = "some text", note = ""}
	testing.expect(t, !state_is_submitted(&s, h))
	testing.expect(t, state_mark_submitted(&s, {h}))
	testing.expect(t, state_is_submitted(&s, h))
}

@(test)
test_truncate_respects_utf8 :: proc(t: ^testing.T) {
	testing.expect_value(t, truncate("héllo", 2), "h") // é is 2 bytes
	testing.expect_value(t, truncate("abc", 10), "abc")
}
