# Guide

## Playing

If the connection drops, Peebify picks the song up from the same spot when the server answers again. It keeps trying for 30 minutes, unless you pause, unplug your headphones or get a call. iOS stops apps that are silent in the background, so with the phone locked it goes on when you open Peebify. It also remembers the queue and your place in it. iOS can't jump accurately in a FLAC file it streams, so on Wi-Fi Peebify downloads the whole song while it plays, and the next one after that. A jump waits for the rest of the file to arrive, and the file is deleted when it's no longer needed. On mobile data a song is only downloaded when you jump, unless you turn on "Load whole songs on mobile data" in Settings. Shuffle, repeat, AirPlay and the lock screen controls all work.

In the player, swipe the cover to change songs, and tap the artist or album name to open it.

Tap the quality under the seek bar to see the bit rate. If the song plays at a lower sample rate than its own, that shows too, such as `96 → 48 kHz`. A higher rate loses nothing, so it only shows if you turn on "Show all rate changes" in Settings.

Say "play music in Peebify" and Siri resumes the last song, or shuffles the library if nothing was playing. On iOS 27 you can also ask for a song, album or artist, or your favorites.

## Library

Home starts with your favorites and playlists. Below them are what you played and added last, and three mixes that fill themselves: most played, forgotten and never played. They use Navidrome's play counts, so plays from other apps count too.

Filters narrow the library by quality, genre, date added, and whether a song is on the phone. The phone button in the library shows only what plays without the server.

Swipe a song right to queue it. Hold a song, album, artist or playlist for more. To change several songs at once, tap "..." above a list, then Select songs.

An artist's page lists their albums by year and the songs they appear on. The photo and biography come from your server. Navidrome looks them up on Deezer and other services, unless you turned that off there. What's missing comes from [TheAudioDB](https://www.theaudiodb.com), which gets the artist's MusicBrainz id, or the name if there's none. By name it can mix up two artists. If you add a [fanart.tv](https://fanart.tv) key in Settings, their photos are used before TheAudioDB's. They get the key and the artist's MusicBrainz id. You can turn both off in Settings. The page says where the text and the photo are from.

## Favorites and playlists

Favorites sync with Navidrome. Songs you play for half their length, or four minutes, are added to your play counts there and to the history next to the queue. Anything you play or favorite while the server is off is sent later.

Playlists sync with Navidrome, and you can change them while the server is off. A playlist can include songs that are only on the phone, but Navidrome gets the rest without them. If the same playlist was changed in both places, the changes are put together. If both moved songs, or gave it different names, Peebify asks which version to keep, and leaves both alone until you choose. Playlists can have a description and a cover from your photos, which sync as well. Covers need Navidrome 0.61 or newer.

## Downloads and storage

You can download songs, albums, playlists, or everything by an artist, or import your own files from the Files app. Downloads from your server wait for Wi-Fi unless you allow mobile data, and Peebify asks the first time.

Storage, in Settings, lists the songs on the phone by size. If you have the same song twice, the library shows the better copy and Storage marks the other. If you imported a song and also downloaded it from your server, the better one plays.

You can also export from there. You get a folder with the songs that are only on the phone, playlists as `.m3u8`, and `Peebify.json` with your playlists, history, play counts, favorites and corrections. Passwords, the server's address and Soulseek messages are left out. Peebify can import the songs again, but not the rest.

## Lyrics

Tap the cover to see lyrics. They come from the file's tags, then your server, then [LRCLIB](https://lrclib.net), a free community database. LRCLIB gets the title, artist, album and length of a song you open the lyrics for or download. You can turn it off in Settings. If the lyrics are wrong or not synced, the player's menu can look them up again.

## Song details

You can correct an imported song's title, artist, album or cover, by hand, from your photos or from [MusicBrainz](https://musicbrainz.org). Looking one up sends its title, artist, album, track number and length there. The cover is the one of that release in the [Cover Art Archive](https://coverartarchive.org), or else of another edition of the same album, or else from [TheAudioDB](https://www.theaudiodb.com). They get the album's id. FLAC files tagged with Picard are looked up by the MusicBrainz ids in them. You can correct a whole album at once too. In FLAC files the corrections are written to the tags. The sound stays the same, and you can go back to the original details. For other formats they stay in Peebify, and the file isn't changed.

Song info, in the menu when you hold a song, has this, the file's format and size, a quality check, and buttons to share or delete the file. Checking a song that's only on the server downloads it, then deletes the copy.

The quality check tells you if a file was probably made from an MP3 or a lower sample rate. It can be wrong, and it can miss fakes, 320 kbps MP3s above all.
