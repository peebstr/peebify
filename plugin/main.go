//go:build wasip1

package main

import (
	"cmp"
	"fmt"

	"github.com/extism/go-pdk"
)

type request struct {
	Track struct {
		LibraryID int    `json:"libraryId"`
		Path      string `json:"path"`
	} `json:"track"`
}

type lyrics struct {
	Text string `json:"text"`
}

type response struct {
	Lyrics []lyrics `json:"lyrics"`
}

// Lyrics are the only thing a plugin can say about a single song, and they have fields for its artist and title.
//
//go:wasmexport nd_lyrics_get_lyrics
func getLyrics() int32 {
	var in request
	if err := pdk.InputJSON(&in); err != nil {
		pdk.SetError(err)
		return 1
	}
	out := response{Lyrics: []lyrics{}}
	if in.Track.Path != "" {
		if artist, title, source, tags := names(fmt.Sprintf("/libraries/%d/%s", in.Track.LibraryID, in.Track.Path)); title != "" {
			// Navidrome drops lyrics without a line, so there is an empty one.
			reply := func(artist, title string) {
				out.Lyrics = append(out.Lyrics, lyrics{fmt.Sprintf("[ar:%s]\n[ti:%s]\n[00:00.00]\n", artist, title)})
			}
			reply(artist, title)
			// Navidrome fills an empty title with the file's own.
			reply("source", cmp.Or(source, "-"))
			reply("tags", cmp.Or(tags, "-"))
		}
	}
	if err := pdk.OutputJSON(out); err != nil {
		pdk.SetError(err)
		return 1
	}
	return 0
}

func main() {}
