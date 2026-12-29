# osu! songs

Peebify can play the songs of your osu!stable maps, with the names and pictures from the maps. Nothing is copied or changed. It doesn't work with osu!lazer, which stores its files without names.

You need Navidrome 0.66 (the version this was tested with) on a machine that can read osu!'s `Songs` folder.

## Navidrome

1. Put a file called `.ndignore` in the `Songs` folder, so hit sounds aren't listed as songs:

   ```
   *.wav
   normal-*
   soft-*
   drum-*
   ```

2. Maps keep their picture under any name, so let Navidrome use any. Your albums still use their usual covers first. In `navidrome.toml`:

   ```toml
   CoverArtPriority = "cover.*, folder.*, front.*, embedded, *.jpg, *.jpeg, *.png, external"
   ```

   Restart Navidrome.

3. In Navidrome's web interface, add a library with the path of the `Songs` folder. Set Album grouping to "Folder (one album per folder)". Give your user access to it, then scan it.
4. Open Players, then Peebify, and turn on Report Real Path. The names come from the folders, and Navidrome doesn't send those otherwise. Peebify is only in the list after it has connected once.

## Peebify

In Settings, open osu! maps and choose the library. The songs get a playlist of their own, called osu!, and stay out of your albums, artists and mixes. Search finds them too. The numbers at the top of Home include them unless you turn off "Count them on Home". To mix them with your other music, turn off "Keep in their own playlist".

If two maps have the same artist and title, Peebify shows the longer song.

Maps by "Various Artists", such as practice maps, have different songs in one folder. Those keep the names in their files. If one of the files has its own cover, the others in that folder have none, because Navidrome would give them all that one.

## Original names

Folder names are in Latin letters. To see 光 instead of HIKARI, add the plugin `peebify-osu.ndp` from the [latest release](../../../releases/latest). It reads the `.osu` files next to a song, and has no access to the network.

1. Copy it to the `plugins` folder in Navidrome's data folder. Navidrome's user has to be able to read it.
2. Add it to the end of the lyrics sources in `navidrome.toml`, then restart Navidrome:

   ```toml
   LyricsPriority = ".ttml,.yaml,.yml,.elrc,.lrc,.srt,.txt,embedded,peebify-osu"
   ```

3. In the web interface, open Plugins, then Peebify osu! names. Select your osu! library and enable the plugin. It doesn't need write access.
4. Pull down on Home in Peebify. It asks about each song once and remembers it.

To update the plugin, replace the file, restart Navidrome and enable it again. Navidrome turns a plugin off when its file changes.

It's a lyrics plugin because that's the only kind Navidrome asks about a single song. It sends the names with an empty line of lyrics, which Peebify doesn't show. Other apps may show an empty lyrics page for these songs.

The plugin also says which anime or game a song is from, if the map does. Song info shows it, and Search finds it: "naruto" lists the songs from ナルト. It also looks in the map's tags, which often have the English name, and lists those songs last.

Search finds a song by both names. To go back to Latin letters, turn off "Original names" under osu! maps in Settings. Peebify then stops asking the plugin.

## Check the plugin

The [source](../plugin) is two short Go files, `main.go` and `names.go`. To check that the plugin you downloaded was built from it, get the source of the same release and run the check on your file:

```sh
git clone --branch v0.10.0 https://github.com/peebstr/peebify
peebify/plugin/build.sh --check ~/Downloads/peebify-osu.ndp
```

Use the version you downloaded in place of `v0.10.0`. The script builds the plugin from the source and compares the result to your file, byte for byte. At the end it says whether they match. It needs a Mac with Apple silicon, or x86-64 Linux with `curl`, `shasum` and `unzip`. It downloads the compilers from their official sites, checks them against the checksums in the script, and deletes them afterwards.

GitHub does the same check before each release. You can see it in the `plugin` job of the [release runs](https://github.com/peebstr/peebify/actions/workflows/ipa.yml).
