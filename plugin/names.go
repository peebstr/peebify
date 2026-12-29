package main

import (
	"io"
	"os"
	"path"
	"strings"
)

// names finds the map in the song's folder that plays this file.
func names(song string) (artist, title, source, tags string) {
	folder, file := path.Split(song)
	entries, _ := os.ReadDir(folder)
	for _, entry := range entries {
		if !strings.HasSuffix(strings.ToLower(entry.Name()), ".osu") {
			continue
		}
		audio, artist, title, source, tags := read(folder + entry.Name())
		// Maps made on Windows often get the case wrong.
		if title != "" && strings.EqualFold(audio, file) {
			return artist, title, source, tags
		}
	}
	return "", "", "", ""
}

func read(name string) (audio, artist, title, source, tags string) {
	file, err := os.Open(name)
	if err != nil {
		return
	}
	defer file.Close()
	// The names come before the notes, which are most of the file.
	head, _ := io.ReadAll(io.LimitReader(file, 16<<10))
	fields := map[string]string{}
	for _, line := range strings.Split(string(head), "\n") {
		key, value, found := strings.Cut(line, ":")
		if _, seen := fields[key]; found && !seen {
			fields[key] = strings.TrimSpace(value)
		}
	}
	either := func(original, latin string) string {
		if fields[original] != "" {
			return fields[original]
		}
		return fields[latin]
	}
	return fields["AudioFilename"], either("ArtistUnicode", "Artist"), either("TitleUnicode", "Title"), fields["Source"], fields["Tags"]
}
