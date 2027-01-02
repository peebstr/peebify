# Guide

## Playing

Shuffle, repeat, AirPlay and the lock screen controls all work. Peebify remembers the queue and your place in it.

If the connection drops, the song goes on from the same spot once the server answers. Some mobile networks only let tiny replies through, so the server seems to be there but nothing loads. Peebify says so, and goes on by itself once you're on a network that works. Peebify keeps trying for 30 minutes, unless you pause, unplug your headphones or get a call. iOS freezes apps that are silent in the background, so with the phone locked the song goes on when you open Peebify.

iOS can't jump accurately in a FLAC, Opus or MP3 file it streams. On Wi-Fi, Peebify downloads such a song while it plays, then the next one. A jump waits until the whole file is there. The file is deleted when another song takes over. On mobile data, or with less than 1 GB free, a song is only downloaded when you jump in it. You can turn on "Load whole songs on mobile data" in Settings.

In the player, swipe the cover to change songs, and tap the artist to open it. If a song has several, you can pick one. The top shows the playlist, album, artist, mix or genre you're playing from, and tapping it takes you there. While a song you added to the queue from somewhere else plays, it says Queue and opens the queue. It's empty when you play from Songs or Search, with Shuffle all, or with Siri.

Tap the quality under the seek bar to see the bit rate. If the song plays at a lower sample rate than its own, that shows too, such as `96 → 48 kHz`. A higher rate loses nothing, so it only shows if you turn on "Show all rate changes" in Settings.

On iOS 27, say "play music in Peebify", and Siri resumes the last song, or shuffles the library if there is none. You can also ask for a song, album or artist, or your favorites. On iOS 26, say "start music in Peebify".

## Library

Home starts with how many artists, albums and songs you have, on your server and this iPhone together, then your favorites and playlists. Below them are the albums you played and added last, a button that shuffles everything, and three mixes: most played, forgotten and never played. The mixes use Navidrome's play counts, so plays from other apps count too.

Search shows your biggest genres before you type, and finds genres by name. Different spellings of a genre, like "Hip-Hop" and "hip hop", count as one.

Filters narrow the library by quality, genre, date added, and whether a song is on the phone. The phone button in the library shows only what plays without the server.

Swipe a song right to play it next or add it to the queue. Hold a song, album, artist or playlist for more. To change several songs at once, tap "..." above a list, then Select songs.

An artist's page lists their songs, their albums by year, and the songs they appear on, also as a guest. The Artists list leaves out people who are only guests, but Search finds them. It ignores "The", and sorts names in other scripts by the Latin sort name in your files' tags, or by how your iPhone reads them. If a photo or biography is found, it shows them and says where they're from:

1. Your server is asked first. Navidrome looks artists up on Deezer and other services, unless you turned that off there.
2. If you added a [fanart.tv](https://fanart.tv) key in Settings, a missing photo comes from there. fanart.tv gets the key and the artist's MusicBrainz id.
3. Whatever is still missing comes from [TheAudioDB](https://www.theaudiodb.com). It gets the MusicBrainz id, or the name if there's no id or nothing is found with it. By name it can mix up two artists.

If your server only has a line or so of text, a longer biography from TheAudioDB is used. Saved artists are looked up again after 30 days.

You can turn fanart.tv and TheAudioDB off in Settings.

## Favorites and playlists

Favorites sync with Navidrome. Songs you play for half their length, or four minutes, are added to your play counts there and to the history next to the queue. Anything you play or favorite while the server is off is sent later. If the server refuses one three times, Peebify gives up on it and tells you.

Playlists sync with Navidrome, and you can change them while the server is off. They can have a description and a cover from your photos. Covers need Navidrome 0.61 or newer. Changing one on the server also needs an https address, because Navidrome wants your password for it. Otherwise the new cover stays on the phone. A playlist can include songs that are only on the phone, but Navidrome gets the rest without them.

If a playlist was changed on the phone and on the server, Peebify puts the changes together. When they clash, for example because songs were moved in both places or it got two different names, Peebify asks which version to keep. Both stay as they are until you choose.

If your server gets a new address, tap Server in Settings, then Change server. Peebify asks if it's the same server. If it is, changes that haven't been sent yet are kept, but synced playlists the server doesn't have are removed.

## Downloads and storage

You can download songs, albums, playlists, or everything by an artist, or import your own files from the Files app. Downloads from your server wait for Wi-Fi unless you allow mobile data, and Peebify asks the first time.

Storage and export, in Settings, lists the songs on the phone by size. If you have the same song twice, the library shows the better copy and Storage marks the other. If you imported a song and also downloaded it from your server, the better one plays.

You can also export from there. You get a folder with the songs that are only on the phone, playlists as `.m3u8`, and `Peebify.json` with your playlists, history, play counts, favorites and corrections. Passwords, the server's address and Soulseek messages are left out.

To import it, tap Import an export there and pick the same folder. Peebify adds what's missing and removes nothing, so you can do it twice. Connect your server first, because songs on the server are only named in the export. Songs that aren't found are skipped, and Peebify tells you how many.

## Search

You can type Latin letters to find songs, albums, artists and playlists in other scripts: "haruka kanata" finds 遥か彼方. Spaces, accents and long vowels don't matter. Your iPhone works out titles like the romanized lyrics below, so an unusual reading can be missed. Artists are also found by the Latin sort name in your files' tags, if your server is Navidrome and its address starts with https.

## Lyrics

Tap the cover to see lyrics. They come from the file's tags, then your server, then [LRCLIB](https://lrclib.net), a free community database. LRCLIB gets the title, artist, album and length of a song you open the lyrics for or download. You can turn it off in Settings. If LRCLIB only has them for a version of another length, Peebify says so and lets you use them anyway. If the lyrics are wrong or not synced, the player's menu can look them up again.

The words light up as they're sung if the lyrics have a time for each word. To add your own, put enhanced LRC in the file's `LYRICS` tag. A space ends a word, so syllables have none between them:

```
[00:03.15]<00:03.15>Hel<00:03.40>lo <00:03.82>world<00:04.50>
[bg:<00:04.20>hello <00:04.90>world<00:06.10>]
```

A `[bg:…]` row holds the background vocals of the line above it. They fade in smaller, on the right under the current line, when they're sung. They light up at their own times, and stay under the current line if the song moves on before they end. The last time says when they end. Without it, Peebify guesses. If Peebify saved a song's lyrics before it could do this and a line ends in brackets, it looks them up again when you open them.

Streamed songs need a server that passes these times on, such as Navidrome 0.63 or later. If Peebify already saved other lyrics for the song, look them up again in the player's menu.

When nobody sings for more than 10 seconds, three dots fill up until the next line. If the lyrics don't say when a line ends, Peebify guesses.

For songs without word times, add a free [Paxsenix](https://api.paxsenix.org/dashboard) key in Settings: Peebify then finds the song on Apple Music and gets its lyrics through Paxsenix. Apple gets the title and artist, and Paxsenix gets the key and the song's Apple Music id. Many songs only have a time for each line. Lyrics are saved on the phone, so a song that had no word times isn't asked about again until you look its lyrics up again.

**Paxsenix is unofficial and could stop working at any time.** Lyrics already saved would stay, and other songs would be highlighted line by line.

Lyrics in another script, such as Japanese, Korean, Chinese, Russian, Greek or Hindi, have the same line in Latin letters underneath. It lights up word by word too when the lyrics do. Your iPhone works it out by itself, so it's there for every song, but a word with several readings can come out wrong. If the lyrics give a reading after the kanji, as in `運命《さだめ》` or `未来(あす)`, Peebify hides it and uses it for the Latin letters. Chinese is always read as Mandarin. Arabic and Hebrew are left out, because they don't write most vowels. You can turn it off in the player's menu.

## osu! songs

Peebify can also play the songs of your osu!stable maps. [Here is how to set it up](osu.md).

## Song details

You can correct an imported song's title, artist, album or cover, by hand, from your photos or from [MusicBrainz](https://musicbrainz.org). You can also correct a whole album at once.

In FLAC files the corrections are written to the tags. The sound stays the same, and you can go back to the original details. For other formats the corrections stay in Peebify, and the file isn't changed.

Looking a song up sends its title, artist, album, track number, number of tracks and length to MusicBrainz. FLAC files tagged with Picard are looked up by the MusicBrainz ids in them. The cover comes from the [Cover Art Archive](https://coverartarchive.org). If that release has none there, Peebify tries another edition of the album, then [TheAudioDB](https://www.theaudiodb.com). Both get the album's id.

Hold a song and tap Song info for its format, size and quality check. If the file is on the phone because you imported it, you can also edit, share or delete it there. Checking a song that's only on the server downloads it, then deletes the copy.

The quality check tells you if a file was probably made from an MP3 or a lower sample rate. It can be wrong, and it can miss fakes, 320 kbps MP3s above all.
