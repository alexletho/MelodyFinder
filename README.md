# Melody Finder

A Mac app that finds the melody in a piece of music and shows you which notes to play.

Give it a YouTube link, an audio or video file, or hum into the microphone. It writes down the notes, compares them with a scale, plays them back with sampled instruments, and exports MIDI. Everything is recognized on your Mac. Nothing is uploaded.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="screenshots/melody-and-bass-dark.png">
  <img alt="The melody in blue and the bass in green on a piano roll, with a bar ruler on top and a piano at the left side" src="screenshots/melody-and-bass.png">
</picture>

## What it does

- **Finds the part you want.** Melody, singing, bass, melody and bass together, all notes, or a single instrument. Automatic picks for you.
- **Compares with a scale.** It detects the key, marks notes outside the scale in orange, and can correct doubtful ones.
- **Plays it back.** Hear the original, the recognized notes, or a mix, at 25 to 100% speed. Choose from 14 sounds, from piano to synth bass. They use sampled instruments if your Mac has them, and the simpler sounds of macOS if not.
- **Shows what to press.** A piano beside the notes, and a guitar neck if you want one.
- **Counts in bars.** The ruler shows bars and beats (5.2 is the second beat of bar 5) or the time.
- **Lets you correct it.** Move, add, copy, stretch, mute and delete notes, and line them up with the beat.
- **Exports.** A MIDI file with separate melody and bass tracks, for any music app.

![Edit mode, with the grid and Quantize](screenshots/edit-notes.png)

## Install

You need macOS 14 or later, a Mac with Apple silicon, and Xcode. The download is about 100 MB, because the network that separates the instruments is included.

```sh
git clone https://github.com/alexletho/MelodyFinder.git
cd MelodyFinder
./build.sh
```

This puts Melody Finder in the Applications folder inside your home folder. `./make-dmg.sh` makes a disk image instead.

## Tips

- For part of a video, fill in From and To, or paste the times with the link: `<link> 1:20-2:05`.
- Click a note to hear it. Right-click to mute it. Drag over the ruler to repeat a part.
- In edit mode, Command-click adds a note, Option-drag copies one, and dragging an end stretches it.
- Zoom with the slider, by pinching, or by scrolling with Option held down.
- The app hears the beat, but not where a bar starts. If the bar numbers look shifted, right-click the ruler at the right place and choose "Bar 1 Starts Here".

## How good is it?

Clear melodies work best, above all patterns that repeat exactly. Dense songs are hard: on real songs it wasn't trained with, it finds about half of the melody notes, and about half of the notes it shows are right. Expect to correct some by ear.

## How it works

1. [Demucs v4](https://github.com/facebookresearch/demucs) (Meta) separates voice, drums, bass and the other instruments.
2. [Basic Pitch](https://github.com/spotify/basic-pitch) (Spotify) hears the notes in each part.
3. The app's own rules pick the melody, find the key and the beat, and use all repeats of a pattern together.

Both networks run on your Mac with Core ML. YouTube links use [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [Deno](https://github.com/denoland/deno), which the app downloads the first time you use a link. Only use music you're allowed to.

## For developers

- `Sources/MelodyCore`: all the listening rules, with no Apple-only code. `MelodyTracker` follows a single instrument, `Arrangement` picks the melody out of a full band, `LoopMelody` listens to all repeats of a pattern together, `SourceSeparator` prepares sound for Demucs and puts it back together.
- `Sources/MelodyFinder`: the app. `Recognizer` runs the two networks, `Player` keeps the original and the melody in time.
- `Tests`: run them with `swift test`.
- `Resources`: the two networks. `tools/convert_demucs.py` converted Demucs. Its weights are stored in parts, and `build.sh` puts them together.
- `tools/train`: the scripts that trained `Arrangement`, kept as they were run. They used 83 short parts of real songs with melodies from the Hooktheory dataset, and 52 made-up band recordings. The recordings and the dataset are not included. The dataset is for non-commercial use, so the app is too: see [LICENSES.md](LICENSES.md).

<details>
<summary>Checks without a window</summary>

Start them with `open -n -W --stdout out.txt "build/Melody Finder.app" --args …`, because a Terminal may allow far more open files than Finder does.

- `--check song.mp3`: the notes, key and tempo as text
- `--check --playback song.wav`: do the original and the melody line up (silent)
- `--check --playback`: do both come back after every kind of pause and after a device change (about 3 minutes, shorter with `--repeat 3`)
- `--check --loading`: many quick changes of sound
- `--check --instruments`: loudness and octave of each sound

`Tour.swift` clicks through the window by itself while the app stays hidden. It's only compiled with `swift build -Xswiftc -DTOUR`. Start it with `--tour <folder for pictures>` and one of these:

- `--times <link>`: times with YouTube links
- `--open <file> --fresh <another file>`: the New Melody button
- `--open <song> --range <solo file> <singing file>`: the range of notes
- `--open <song> --choices <solo file>`: the "Listen for" bar
- `--open <song> --muting`: playing, muting and the piano
- `--open <song> --editing`: melody and bass, and edit mode
- `--open <song> --bars`: the bar ruler and zooming
- `--open <song> --menus`: the list of sounds

</details>

## Licenses

Basic Pitch is under the Apache License 2.0 and Demucs under the MIT License. See [LICENSES.md](LICENSES.md).
