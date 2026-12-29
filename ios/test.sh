#!/usr/bin/env bash
# Runs the unit tests with two throwaway Navidrome servers, one of which refuses cover uploads.
# Usage: ios/test.sh <simulator name> [more xcodebuild options]
set -euo pipefail
cd "$(dirname "$0")"
device=${1:?Which simulator?}; shift
version=0.66.0
case $(uname -m) in
  arm64) arch=arm64 sum=9b33af9570ada5767eb4f020f6bb1fec7bbda3c0c4970cc568463de0b558b304 ;;
  *) echo "Add the checksum for $(uname -m) first." >&2; exit 1 ;;
esac

work=$(mktemp -d)
servers=()
trap 'kill "${servers[@]}" 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$work"' EXIT

curl -sSfL -o "$work/navidrome.tar.gz" \
  "https://github.com/navidrome/navidrome/releases/download/v$version/navidrome_${version}_darwin_$arch.tar.gz"
echo "$sum  $work/navidrome.tar.gz" | shasum -a 256 -c - >/dev/null
mkdir "$work/music" "$work/bin"
tar -xzf "$work/navidrome.tar.gz" -C "$work/bin"
cp /System/Library/Sounds/*.aiff "$work/music"
# Noise, because silence would be too small to need streaming.
python3 -c 'import os, sys, wave
for name, rate in ("long", 44100), ("hires", 192000):
    file = wave.open(sys.argv[1] + "/" + name + ".wav", "wb"); file.setparams((1, 2, rate, 0, "NONE", "")); file.writeframes(os.urandom(rate * 2 * 90))' "$work"
for name in long hires; do afconvert -f flac -d flac "$work/$name.wav" "$work/music/$name.flac"; done

start() { # port, whether covers can be uploaded
  local url="http://127.0.0.1:$1" token
  if curl -s -o /dev/null "$url"; then echo "Port $1 is taken." >&2; exit 1; fi
  ND_MUSICFOLDER="$work/music" ND_DATAFOLDER="$work/data$1" ND_ADDRESS=127.0.0.1 ND_PORT=$1 ND_ENABLEARTWORKUPLOAD=$2 \
    ND_AUTHREQUESTLIMIT=0 ND_ENABLEINSIGHTSCOLLECTOR=false ND_ENABLEEXTERNALSERVICES=false \
    "$work/bin/navidrome" >"$work/$1.log" 2>&1 &
  servers+=($!)
  curl -s -o /dev/null --retry 30 --retry-delay 1 --retry-connrefused "$url/ping"
  # The user in the tests is no admin, because admins may change everything.
  token=$(curl -sSf "$url/auth/createAdmin" -d '{"username":"owner","password":"p"}' | sed -E 's/.*"token":"([^"]+)".*/\1/')
  curl -sSf -o /dev/null "$url/api/user" -H "X-ND-Authorization: Bearer $token" -H 'Content-Type: application/json' \
    -d '{"userName":"me","name":"me","password":"p","isAdmin":false}'
  for _ in {1..30}; do
    if curl -s "$url/rest/search3.view?u=me&p=p&v=1.16.1&c=test&f=json&query=&songCount=10" | grep -q '"song"'; then return; fi
    sleep 1
  done
  echo "Navidrome found no songs." >&2; tail "$work/$1.log" >&2; exit 1
}
# Passes everything on to the first server. http://127.0.0.1:48544/<bytes a second> sets the speed, "off" hangs up, "tiny" loses all but tiny replies.
python3 - >"$work/slow.log" 2>&1 <<'PY' &
import re, socket, threading, time
speed, links = "0", set()
def pipe(source, target, limited):
    global speed
    lost = False
    try:
        while True:
            rate = int(speed) if limited and speed not in ("0", "off", "tiny") else 0
            data = source.recv(max(256, rate // 10) if rate else 65536)
            if not data: break
            size = re.search(rb"content-length: (\d+)", data[:4000].lower())
            lost = lost or limited and speed == "tiny" and (len(data) > 1180 or bool(size and int(size[1]) > 700))
            if lost: continue
            if rate: time.sleep(len(data) / rate)
            target.sendall(data)
    except OSError: pass
    for link in (source, target):
        try: link.shutdown(socket.SHUT_RDWR)
        except OSError: pass
def listen(port, serve):
    door = socket.create_server(("127.0.0.1", port), backlog=50)
    while True: threading.Thread(target=serve, args=(door.accept()[0],), daemon=True).start()
def forward(client):
    if speed == "off": return client.close()
    server = socket.create_connection(("127.0.0.1", 48541))
    links.update((client, server))
    threading.Thread(target=pipe, args=(client, server, False), daemon=True).start()
    pipe(server, client, True)
def control(client):
    global speed
    speed = client.recv(1000).split()[1].decode()[1:]
    if speed == "off":
        for link in list(links):
            try: link.shutdown(socket.SHUT_RDWR)
            except OSError: pass
    links.clear() if speed == "off" else None
    client.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); client.close()
threading.Thread(target=listen, args=(48544, control), daemon=True).start()
listen(48543, forward)
PY
servers+=($!)
start 48541 true
start 48542 false

# These wait on slow or lost connections, 10 to 45 seconds each. Delete a line to run that test again.
skipped=(
  testASlowStreamIsNotCutOff
  testAStreamedFLACIsDownloadedOnce
  testCoversSyncBothWays
  testGoesOnWhenMoreThanTinyRepliesGetThrough
  testGoesOnWhenTheServerIsBack
  testMobileDataOnlyDownloadsForAJump
  testPausingStopsReconnecting
  testStaysQuietIfHeadphonesLeaveWhileTheServerIsGone
)

TEST_RUNNER_NAVIDROME=http://127.0.0.1:48541 TEST_RUNNER_NAVIDROME_SLOW=http://127.0.0.1:48543 TEST_RUNNER_NAVIDROME_WITHOUT_COVERS=http://127.0.0.1:48542 \
  xcodebuild test -project Peebify.xcodeproj -scheme Peebify -destination "platform=iOS Simulator,name=$device" "${skipped[@]/#/-skip-testing:PeebifyTests/PlaylistTests/}" "$@"
