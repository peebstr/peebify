# Development

Open `ios/Peebify.xcodeproj`. I build it with Xcode 27.3.

The app loads the library with an empty `search3` query, so other Subsonic servers have to support that.

## Build an IPA

```sh
ios/build-ipa.sh
```

The result is `ios/build/Peebify.ipa`. To read a crash report, you also need `Peebify-symbols.zip` from the same build. Each release has both.

## Build the Navidrome plugin

The plugin for [osu! songs](osu.md) is in `plugin/`. The built file, `peebify-osu.ndp`, is in the repo, and releases include it as it is. After changing the plugin, raise the version in `manifest.json` and run `plugin/build.sh`. It works on a Mac with Apple silicon and on x86-64 Linux, and downloads the exact versions of Go, TinyGo and Binaryen it needs, about 240 MB on a Mac and 380 MB on Linux. They're deleted afterwards.

Every release first builds the plugin again from the source and compares it to the file in the repo. If they differ, nothing is published. [You can check it yourself](osu.md#check-the-plugin) too.

Pushing a change in `ios/` to `main` runs the tests, builds the IPA and publishes it as a release. If a test fails, nothing is published. Put `[skip ci]` in the last commit message to push without a release.

The last number of the version goes up by one each time. To pick the version yourself, end a commit message with a line of its own:

```
Version: 0.4.0
```

You can also run the workflow by hand and type a version. It has to be 0.x.x and newer than the last one.

## Test

```sh
ios/test.sh <simulator name> -only-testing:PeebifyTests
```

The script needs a Mac with Apple silicon. It downloads Navidrome and runs two temporary servers for the tests that need one, with a proxy that can slow one down or cut it off. All of it is deleted afterwards. Seven tests that wait on slow or lost connections are skipped, here and in releases, because they take too long. They're listed in the script, and deleting a line turns that test back on. If you run the tests in Xcode, those tests are skipped.

The UI tests need a real server. They are skipped unless you set `TEST_RUNNER_PEEBIFY_SERVER`, `TEST_RUNNER_PEEBIFY_USER` and `TEST_RUNNER_PEEBIFY_PASSWORD`.
