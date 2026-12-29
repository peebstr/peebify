package main

import (
	"os"
	"testing"
)

func TestNames(t *testing.T) {
	folder := t.TempDir() + "/"
	write := func(name, text string) {
		if err := os.WriteFile(folder+name, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write("a.osu", "\ufeffosu file format v14\r\n\r\n[General]\r\nAudioFilename: Audio.MP3\r\n\r\n[Metadata]\r\nTitle:HIKARI: Light\r\nTitleUnicode:光: HIKARI\r\nArtist:ViViD\r\nArtistUnicode:\r\nSource:Anime: 2\r\n\r\n[Events]\r\nTitle:no\r\n")
	write("b.OSU", "[General]\nAudioFilename:other.mp3\n[Metadata]\nTitle:Old\nArtist:Someone\n")
	for file, want := range map[string][3]string{"audio.mp3": {"ViViD", "光: HIKARI", "Anime: 2"}, "other.mp3": {"Someone", "Old", ""}, "hit.mp3": {}} {
		if artist, title, source := names(folder + file); [3]string{artist, title, source} != want {
			t.Errorf("%s: %q, %q, %q", file, artist, title, source)
		}
	}
}
