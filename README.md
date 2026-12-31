# TinyDictate

A Mac menu bar app for dictation in English and Persian. Hold a key, speak, and the text is typed where your cursor is. Speech recognition runs on your Mac with [TinyASR](https://github.com/dkaraush/tinyasr), so your audio never leaves it.

**Early test version.** Live typing is still being tested, mainly in T3 Code.

## Build

Needs an Apple Silicon Mac with macOS 13 or later, Xcode and [Rust](https://rustup.rs).

```bash
git clone --depth 1 https://github.com/dkaraush/tinyasr.git ~/tinyasr   # about 1.4 GB
git clone https://github.com/Farzin-Firoozi/tinydictate.git
cd tinydictate
./build.sh
cp -R build/TinyDictate.app /Applications/
open /Applications/TinyDictate.app
```

Allow Microphone and Accessibility access when asked. After a rebuild, you may need to allow Accessibility again.

## Use

- **Dictate:** hold **Right Option (⌥)**, speak, then release. A bubble shows the words as they are recognised, and each sentence is typed once it is confirmed.
- **Cancel:** press Esc. Text that is already typed stays.
- **Language:** follows your keyboard layout, or choose English or Persian in the menu.
- **Audio and video files:** choose **Transcribe Audio or Video…** in the menu. The text is saved next to the file.
- **Terminal:** `/Applications/TinyDictate.app/Contents/MacOS/TinyDictate --file video.mp4 [en|fa|auto]`

TinyDictate never presses Return, so it won't send a message for you.

## Known limits

- English words inside Persian sentences are often misrecognised.
- Text is confirmed at the end of a sentence, so long speech without a pause is typed all at once.
- The key can't be changed yet.

`~/Library/Logs/TinyDictate.log` records events for troubleshooting, never your words.

TinyASR and its models are licensed under Apache 2.0. TinyDictate is not affiliated with Telegram.
