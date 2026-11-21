package koboltwise

// Readwise API client (https://readwise.io/api_deets), built on libcurl.

import "base:runtime"
import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import curl "vendor:curl"

READWISE_AUTH_URL       :: "https://readwise.io/api/v2/auth/"
READWISE_HIGHLIGHTS_URL :: "https://readwise.io/api/v2/highlights/"
USER_AGENT              :: "koboltwise/0.1"
SOURCE_TYPE             :: "koboltwise"
MAX_TEXT_LEN            :: 8191
MAX_TITLE_LEN           :: 511
MAX_AUTHOR_LEN          :: 1024
MAX_RETRIES             :: 5

Readwise_Highlight :: struct {
	text:           string `json:"text"`,
	title:          string `json:"title,omitempty"`,
	author:         string `json:"author,omitempty"`,
	source_type:    string `json:"source_type"`,
	category:       string `json:"category"`,
	note:           string `json:"note,omitempty"`,
	location:       i64    `json:"location"`,
	location_type:  string `json:"location_type"`,
	highlighted_at: string `json:"highlighted_at,omitempty"`,
}

Readwise_Request :: struct {
	highlights: []Readwise_Highlight `json:"highlights"`,
}

Http_Response :: struct {
	status:      int,
	body:        string,
	retry_after: int, // seconds, from the Retry-After header; 0 if absent
}

// Collects data handed over by libcurl.
@(private = "file")
Sink :: struct {
	ctx:         runtime.Context,
	body:        strings.Builder,
	retry_after: int,
}

@(private = "file")
write_cb :: proc "c" (buffer: [^]byte, size: c.size_t, nitems: c.size_t, userdata: rawptr) -> c.size_t {
	sink := (^Sink)(userdata)
	context = sink.ctx
	n := int(size * nitems)
	strings.write_bytes(&sink.body, buffer[:n])
	return c.size_t(n)
}

@(private = "file")
header_cb :: proc "c" (buffer: [^]byte, size: c.size_t, nitems: c.size_t, userdata: rawptr) -> c.size_t {
	sink := (^Sink)(userdata)
	context = sink.ctx
	n := int(size * nitems)
	line := strings.trim_space(string(buffer[:n]))
	if colon := strings.index_byte(line, ':'); colon > 0 {
		name := strings.trim_space(line[:colon])
		if strings.equal_fold(name, "retry-after") {
			if v, ok := strconv.parse_int(strings.trim_space(line[colon + 1:])); ok {
				sink.retry_after = v
			}
		}
	}
	return c.size_t(n)
}

http_init :: proc() {
	curl.global_init(curl.GLOBAL_DEFAULT)
}

http_request :: proc(method, url, token: string, body: []byte = nil) -> (resp: Http_Response, err: string) {
	h := curl.easy_init()
	if h == nil {
		return resp, "could not initialise libcurl"
	}
	defer curl.easy_cleanup(h)

	sink := Sink{ctx = context, body = strings.builder_make()}

	headers: ^curl.slist
	headers = curl.slist_append(headers, fmt.ctprintf("Authorization: Token %s", token))
	headers = curl.slist_append(headers, "Content-Type: application/json")
	headers = curl.slist_append(headers, "Accept: application/json")
	defer curl.slist_free_all(headers)

	curl.easy_setopt(h, .URL, strings.clone_to_cstring(url, context.temp_allocator))
	curl.easy_setopt(h, .USERAGENT, cstring(USER_AGENT))
	curl.easy_setopt(h, .HTTPHEADER, headers)
	curl.easy_setopt(h, .WRITEFUNCTION, write_cb)
	curl.easy_setopt(h, .WRITEDATA, &sink)
	curl.easy_setopt(h, .HEADERFUNCTION, header_cb)
	curl.easy_setopt(h, .HEADERDATA, &sink)
	curl.easy_setopt(h, .CONNECTTIMEOUT, c.long(15))
	curl.easy_setopt(h, .TIMEOUT, c.long(60))
	curl.easy_setopt(h, .FOLLOWLOCATION, c.long(1))

	if method == "POST" {
		curl.easy_setopt(h, .POST, c.long(1))
		curl.easy_setopt(h, .POSTFIELDSIZE, c.long(len(body)))
		curl.easy_setopt(h, .POSTFIELDS, raw_data(body))
	}

	if rc := curl.easy_perform(h); rc != .E_OK {
		return resp, fmt.aprintf("request failed: %v", rc)
	}

	status: c.long
	curl.easy_getinfo(h, .RESPONSE_CODE, &status)
	resp.status = int(status)
	resp.body = strings.to_string(sink.body)
	resp.retry_after = sink.retry_after
	return resp, ""
}

// Returns true when the token is accepted (the API answers 204).
readwise_check_token :: proc(token: string) -> (valid: bool, err: string) {
	resp, e := http_request("GET", READWISE_AUTH_URL, token)
	if e != "" {
		return false, e
	}
	switch resp.status {
	case 204, 200:
		return true, ""
	case 401, 403:
		return false, ""
	}
	return false, fmt.aprintf("unexpected HTTP %d: %s", resp.status, resp.body)
}

to_readwise :: proc(h: Highlight) -> Readwise_Highlight {
	return Readwise_Highlight {
		text           = truncate(h.text, MAX_TEXT_LEN),
		title          = truncate(h.title, MAX_TITLE_LEN),
		author         = truncate(h.author, MAX_AUTHOR_LEN),
		source_type    = SOURCE_TYPE,
		category       = "books",
		note           = truncate(h.note, MAX_TEXT_LEN),
		location       = h.ordinal + 1,
		location_type  = "order",
		highlighted_at = h.created,
	}
}

// Posts one batch of highlights, waiting out rate limits (HTTP 429).
readwise_post_highlights :: proc(token: string, batch: []Highlight) -> (err: string) {
	items := make([]Readwise_Highlight, len(batch), context.temp_allocator)
	for h, i in batch {
		items[i] = to_readwise(h)
	}
	body, merr := json.marshal(Readwise_Request{highlights = items}, allocator = context.temp_allocator)
	if merr != nil {
		return fmt.aprintf("could not encode request: %v", merr)
	}

	for attempt in 1 ..= MAX_RETRIES {
		resp, e := http_request("POST", READWISE_HIGHLIGHTS_URL, token, body)
		if e != "" {
			return e
		}
		switch {
		case resp.status >= 200 && resp.status < 300:
			return ""
		case resp.status == 429 && attempt < MAX_RETRIES:
			wait := resp.retry_after if resp.retry_after > 0 else 30
			fmt.eprintfln("rate limited by Readwise; retrying in %ds", wait)
			time.sleep(time.Duration(wait) * time.Second)
		case resp.status == 401 || resp.status == 403:
			return "Readwise rejected the access token"
		case:
			return fmt.aprintf("Readwise returned HTTP %d: %s", resp.status, resp.body)
		}
	}
	return "gave up after repeated rate limiting"
}

// Truncates to at most n bytes without splitting a UTF-8 sequence.
truncate :: proc(s: string, n: int) -> string {
	if len(s) <= n {
		return s
	}
	end := n
	for end > 0 && (s[end] & 0xC0) == 0x80 {
		end -= 1
	}
	return s[:end]
}
