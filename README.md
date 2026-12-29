<p align="center"><img src="docs/images/logo.png" width="112" alt=""></p>

<h1 align="center">Peebify</h1>

<p align="center">A FLAC player for iPhone that streams from your <a href="https://www.navidrome.org">Navidrome</a> server<br>and has <a href="https://www.slsknet.org">Soulseek</a> built in.</p>

<p align="center"><b><a href="../../releases/latest">Download</a></b> · <a href="#install">Install</a> · <a href="docs/using.md">Guide</a> · <a href="docs/development.md">Development</a></p>

<p align="center"><img src="docs/images/hero.png" width="820" alt="The home screen, the player and synced lyrics"></p>

## Soulseek on the phone

Plenty of apps play music from Navidrome. This one can also search Soulseek and download from it, straight from your iPhone, with nothing extra to run on a server.

- The best quality comes first, grouped by folder.
- Songs you already have are marked, and so are copies better than yours.
- Downloads land in your library and are checked for fakes.
- You can open a folder, or everything a person shares.

Signing in with a new username creates your account. [Read this before you use it](docs/soulseek.md): your password travels unencrypted, and people you connect to can see your IP address. Only download and share music you have the right to.

## See when a song is downsampled

The player shows the format, bit depth and sample rate of the file. Tap it, and an arrow appears if your phone plays the song at a lower rate than its own. Here a 96 kHz song goes to a speaker that runs at 48 kHz.

<p align="center"><img src="docs/images/quality.png" width="720" alt="The quality label before and after a tap: 96 kHz, then 96 to 48 kHz"></p>

Peebify streams your files without transcoding them.

## Find fake lossless files

A FLAC made from an MP3 sounds no better than the MP3. Peebify looks at the sound itself for the hard cutoff that lossy formats leave behind, and for files saved at a higher rate or depth than they really have.

<p align="center"><img src="docs/images/check.png" width="400" alt="A warning: Likely made from a lossy file, stops at 17 kHz"></p>

The check can be wrong, and it can miss fakes, 320 kbps MP3s above all.

## Play offline

Download songs, albums, playlists, or everything by an artist, or import your own files. When the server is off, the library dims what can't play.

You can still change playlists and favorites, and your plays are still counted. Peebify sends it all once the server is back. If a playlist was changed in both places, Peebify puts the changes together and asks you when they clash. If the connection drops during a song, it goes on from the same spot.

## The rest

<p align="center"><img src="docs/images/screens.png" width="820" alt="Albums, an album, a playlist, and the menu you get by holding a song"></p>

- Synced lyrics from the file, your server or [LRCLIB](https://lrclib.net). Tap a line to jump to it. Words light up as they're sung if the file has their times, or if you add a [Paxsenix](https://api.paxsenix.org) key. **Paxsenix is unofficial and could stop working at any time.** Japanese, Korean, Chinese and most other scripts are also shown in Latin letters.
- Artist photos and biographies from your server or [TheAudioDB](https://www.theaudiodb.com), and photos from [fanart.tv](https://fanart.tv) if you add a key.
- Mixes of what you play most, haven't played in months, or never played.
- Filters by quality, genre, date added and what's on the phone.
- A queue you can reorder, with undo, that's still there after a restart.
- Details of imported songs you can correct by hand or from [MusicBrainz](https://musicbrainz.org), saved in a FLAC file's own tags.
- Siri, AirPlay and lock screen controls.

The [guide](docs/using.md) explains each of these.

## Install

You need iOS 26.1 or later, and a Navidrome server unless you only play files on the phone. Peebify isn't on the App Store.

- With a Mac: open `ios/Peebify.xcodeproj` in Xcode, pick your team under Signing & Capabilities, and run it on your phone.
- Without one: download `Peebify.ipa` from the [latest release](../../releases/latest) and install it with Sideloadly, AltStore or SideStore. They sign it with your Apple ID.

On a free Apple account, the app stops opening after 7 days unless you refresh it.

## Connect your server

I recommend [Navidrome](https://www.navidrome.org). It's what I use, and what Peebify is developed and [tested](docs/development.md#test) with. Set it up with [their guide](https://www.navidrome.org/docs/installation/), then enter its address and your account in the app.

Use HTTPS, because iOS blocks plain HTTP to most addresses. If your server is on Tailscale, [`tailscale serve`](https://tailscale.com/docs/reference/tailscale-cli/serve) gives you an HTTPS address, and the phone has to be connected to Tailscale to reach it.

Playlist covers need Navidrome 0.61 or newer, and an HTTPS address to change them.

Other Subsonic servers may work, but aren't tested with each release. In a one-time test, [gonic](https://github.com/sentriz/gonic) 0.23 mostly worked, but it doesn't tell the bit depth or sample rate, doesn't list AIFF files, and can't take playlist covers.

## Limits

- There is no CarPlay app, and no iPad or Mac version.
- This is a personal project. I use it on my iPhone with about 250 songs. Browsing and searching 20,000 songs was quick in the iOS simulator on a Mac, but I haven't tried that on a phone.
- iOS doesn't tell apps the bit depth of the output, or how Bluetooth compresses the sound, so Peebify can't show either.

## License

[MIT](LICENSE). JetBrains Mono comes with its own [SIL Open Font License](ios/Peebify/Fonts/JetBrainsMono-OFL.txt).

The ideas and decisions are mine. Claude wrote all the code under my direction, and I haven't read every line of it.
