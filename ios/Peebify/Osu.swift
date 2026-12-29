import Foundation

/// osu! keeps a song's name in its folder, "1053509 ViViD - HIKARI (TV Size) [no video]". The file is often just "audio.mp3", without tags.
enum Osu {
    static let genre = "osu!"

    static func tracks(_ songs: [Server.Reply.Song]) -> [Track] {
        var tracks: [Track] = [], places: [[String]: Int] = [:]
        for song in songs {
            guard let map = song.path?.firstMatch(of: /osu!\/Songs\/\d+ (.+?) - (.+?)(?: \[no video\])?\/[^\/]+$/) else { tracks.append(song.asTrack); continue }
            let (artist, title) = (String(map.1), String(map.2))
            var track = song.asTrack
            (track.album, track.albumArtist, track.genres) = (title, artist, [genre])
            // These maps have different songs in one folder.
            if artist == "Various Artists" {
                if track.artist == "[Unknown Artist]" { (track.artist, track.artists) = (artist, nil) }
                tracks.append(track)
                continue
            }
            (track.artist, track.title, track.artists) = (artist, title, nil)
            if let place = places[[artist, title]] {
                if track.duration > tracks[place].duration { tracks[place] = track }
            } else {
                places[[artist, title]] = tracks.count
                tracks.append(track)
            }
        }
        return tracks
    }
}
