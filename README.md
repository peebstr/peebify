<img src="logo.svg" width="96" alt="Peebuz logo">

# Peebuz

An iPhone music player for FLAC files on your own [Navidrome](https://www.navidrome.org) server. It also plays files stored on the phone, for when the server is off.

I wanted to see what I was listening to, so the player shows the format, bit depth and sample rate under the seek bar (`FLAC · 24-bit · 48 kHz`). If the phone converts the song to another rate for your headphones or speaker, that shows below it.

Files are streamed as they are and never transcoded. If the connection drops, Peebuz picks the song up from the same spot when the server answers again. You can download songs, albums, playlists, or everything by an artist, or import your own files from the Files app. Downloads from your server wait for Wi-Fi unless you allow mobile data, and Peebuz asks the first time. The queue, shuffle, repeat, AirPlay and lock screen controls are there too, and Peebuz remembers the queue and your place in it.

Favorites sync with Navidrome. Songs you play for half their length, or four minutes, are added to your play counts there and to the history next to the queue. Anything you play or favorite while the server is off is sent later.

Playlists sync with Navidrome too, and you can change them while the server is off. A playlist can include songs that are only on the phone, but Navidrome gets the rest without them. If the same playlist was changed in both places, you get both versions. Playlists can have a description and a cover from your photos, which sync as well. Covers need Navidrome 0.61 or newer.

Home has what you played and added last, your favorites, and three mixes that fill themselves: most played, forgotten and never played. They use Navidrome's play counts, so plays from other apps count too. Filters narrow the library by quality, genre, date added, and whether a song is on the phone.

Swipe a song right to queue it. Hold a song, album, artist or playlist for more. To change several songs at once, tap "..." above a list, then Select songs. The phone button in the library shows only what plays without the server. In the player, swipe the cover to change songs, and tap the artist or album name to open it.

Tap the cover to see lyrics. They come from the file's tags, then your server, then [LRCLIB](https://lrclib.net), a free community database. LRCLIB gets the title, artist, album and length of a song you open the lyrics for or download. You can turn it off in Settings. If the lyrics are wrong or not synced, the player's menu can look them up again.

An artist's page lists their albums by year and the songs they appear on. The photo and biography come from [TheAudioDB](https://www.theaudiodb.com), which gets the artist's name when you open the page. It finds artists by name only, so it doesn't know everyone and can mix up two with the same name. You can turn this off in Settings too.

You can correct an imported song's title, artist, album or cover, by hand, from your photos or from [MusicBrainz](https://musicbrainz.org). Looking one up sends its title, artist, album, track number and length there. FLAC files tagged with Picard are looked up by the MusicBrainz ids in them. You can correct a whole album at once too. In FLAC files the corrections are written to the tags. The sound stays the same, and you can go back to the original details. For other formats they stay in Peebuz, and the file isn't changed. Song info, in the menu when you hold a song, has this, the file's format and size, a quality check, and buttons to share or delete the file. Checking a song that's only on the server downloads it, then deletes the copy. Storage, in Settings, lists the songs on the phone by size. If you have the same song twice, the library shows the better copy and Storage marks the other.

Say "play music in Peebuz" and Siri resumes the last song, or shuffles the library if nothing was playing. On iOS 27 you can also ask for a song, album or artist, or your favorites.

The Soulseek tab searches the [Soulseek](https://www.slsknet.org) network and puts the best quality first, grouped by folder. Downloads go into your library. Tap a folder to open it, or hold it to see everything that person shares.

Results you already own are marked, and so are copies better than yours. After a lossless download, Peebuz looks at the sound and tells you if the file was probably made from an MP3 or a lower sample rate. It's a hint: it can miss fakes, 320 kbps MP3s above all, and it can be wrong.

A few things to know about it:

- Soulseek sends your password unencrypted, so use one you don't use anywhere else. People you connect to can see your IP address.
- Sharing is off until you turn it on. It then shares every song stored on the phone while Peebuz is running. Others can browse and download them, but their searches won't find them yet.
- Downloads ask iOS to keep running when you leave the app, and show their progress on the lock screen. iOS can still stop them. They fail if both sides are behind a router that blocks incoming connections.
- On mobile data, others can't connect to you, so you only get results from people you can connect to. If searches or downloads fail, the connection log in Settings, Soulseek shows why.
- Only download and share music you have the right to.

There is no CarPlay app. This is a personal project, and it has had little testing outside the iOS simulator, and only with a small library.

## Install

You need iOS 26.1 or later.

If you have a Mac, open `ios/Peebuz.xcodeproj` in Xcode, pick your team under Signing & Capabilities and run it on your phone. I build it with Xcode 27.3.

Otherwise, download `Peebuz.ipa` from the [latest release](../../releases/latest) and install it with Sideloadly, AltStore or SideStore. The IPA is unsigned, so those tools sign it with your Apple ID. On a free Apple account it stops opening after 7 days unless you refresh it.

## Server

Set up Navidrome with [their guide](https://www.navidrome.org/docs/installation/), then enter its address and your account in the app.

Use HTTPS, because iOS blocks plain HTTP to most addresses. If your server is on Tailscale, [`tailscale serve`](https://tailscale.com/docs/reference/tailscale-cli/serve) gives you an HTTPS address, and the phone has to be connected to Tailscale to reach it.

Other Subsonic servers might work, but I haven't tried any. The app loads the library with an empty `search3` query, so the server has to support that.

## Build an IPA

```sh
ios/build-ipa.sh
```

The result is `ios/build/Peebuz.ipa`.

Pushing a change in `ios/` to `main` builds the IPA and publishes it as a release. The last number of the version goes up by one each time. To pick the version yourself, end a commit message with a line of its own:

```
Version: 0.4.0
```

You can also run the workflow by hand and type a version. It has to be 0.x.x and newer than the last one.

## Test

```sh
ios/test.sh <simulator name> -only-testing:PeebuzTests
```

The script downloads Navidrome, runs two temporary servers on this Mac for the playlist tests, and deletes them afterwards. It needs a Mac with Apple silicon. If you run the tests in Xcode, the playlist sync tests are skipped.

The UI tests need a real server. They are skipped unless you set `TEST_RUNNER_PEEBUZ_SERVER`, `TEST_RUNNER_PEEBUZ_USER` and `TEST_RUNNER_PEEBUZ_PASSWORD`.

## License

[MIT](LICENSE). JetBrains Mono comes with its own [SIL Open Font License](ios/Peebuz/Fonts/JetBrainsMono-OFL.txt).
