# 🎙️ TinyDictate

A Mac menu bar app for dictation in the languages of TinyASR, including English and Persian. Hold a key, speak, and the text is typed where your cursor is. Speech recognition runs on your Mac with [TinyASR](https://github.com/dkaraush/tinyasr), so your audio never leaves it. Only the language packs are downloaded, from TinyASR's GitHub repository.

🧪 **Early test version.** Live typing is still being tested, mainly in T3 Code.

![A bubble beside the cursor shows words as they are recognised, while the confirmed sentence is already typed](docs/dictation.png)

## 📦 Install

```bash
brew install --cask farzin-firoozi/tap/tinydictate
```

Needs an Apple Silicon Mac with macOS 13 or later. The app is signed ad hoc and **not notarized** by Apple, because that needs a paid developer account. The Homebrew cask clears the quarantine flag for you.

On first launch, a setup window helps you download languages (about 30–40 MB each), allow Microphone and Accessibility access, and choose your key. After an update, you need to allow Accessibility again.

![Setup: downloading languages and choosing the key to hold](docs/setup.png)

## 🛠️ Build

Needs Xcode and [Rust](https://rustup.rs).

```bash
git clone --depth 1 https://github.com/dkaraush/tinyasr.git ~/tinyasr   # about 1.4 GB
git clone https://github.com/Farzin-Firoozi/tinydictate.git
cd tinydictate
./build.sh
cp -R build/TinyDictate.app /Applications/
open /Applications/TinyDictate.app
```

## ✨ Use

- 🗣️ **Dictate:** hold **Right Option (⌥)** or the key you chose, speak, then release. A bubble shows the words as they are recognised, and each sentence is typed once it is confirmed.
- ⚙️ **Settings:** click the menu bar icon, then the gear. The key can be Option, Command, Control or fn alone, a function key, or a combination with ⌃ or ⌥, such as ⌃Space.
- ✋ **Cancel:** press Esc. Text that is already typed stays.
- 🌍 **Language:** follows your keyboard layout, or choose a downloaded language in the panel.
- 🎬 **Audio and video files:** choose **Transcribe Audio or Video…** in the panel. The text is saved next to the file.
- 💻 **Terminal:** see [Use it in the terminal](#-use-it-in-the-terminal).

![The menu bar panel and the Settings window](docs/settings.png)

💬 TinyDictate never presses Return, so it won't send a message for you.

## 💻 Use it in the terminal

Homebrew also installs the `tinydictate` command, which turns audio and video files into text. Download your languages in the app first.

```bash
tinydictate video.mp4                 # print the text
tinydictate --lang fa video.mp4       # choose the language
tinydictate --save one.mp4 two.mp4    # write a .txt next to each file
tinydictate video.mp4 | pbcopy        # copy the text
tinydictate --languages               # list your downloaded languages
```

- Without `--lang`, it detects which of your downloaded languages is spoken, once per file.
- `--save` never overwrites: if `video.txt` exists, it writes `video 2.txt`.
- It reads the formats macOS can open, such as MP4, MOV, M4A, MP3 and WAV. Convert others first: `ffmpeg -i video.mkv audio.wav`.
- Errors go to stderr, and the exit code is 0 only if every file worked.

If you built the app yourself, link the command first:

```bash
sudo mkdir -p /usr/local/bin
sudo ln -s /Applications/TinyDictate.app/Contents/MacOS/TinyDictate /usr/local/bin/tinydictate
```

## 🚧 Known limits

- English words inside Persian sentences are often misrecognised.
- Text is confirmed at the end of a sentence, so long speech without a pause is typed all at once.
- Only English and Persian have been tested.

## 📝 Log and licence

`~/Library/Logs/TinyDictate.log` records events for troubleshooting, never your words.

TinyASR and its models are licensed under Apache 2.0. TinyDictate is not affiliated with Telegram.
