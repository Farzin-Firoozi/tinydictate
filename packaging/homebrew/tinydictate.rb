cask "tinydictate" do
  version "0.0.0"
  # Written by scripts/release.sh.
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/Farzin-Firoozi/tinydictate/releases/download/v#{version}/TinyDictate-#{version}.zip"
  name "TinyDictate"
  desc "Hold a key and speak to type, with on-device speech recognition"
  homepage "https://github.com/Farzin-Firoozi/tinydictate"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :ventura

  app "TinyDictate.app"
  binary "#{appdir}/TinyDictate.app/Contents/MacOS/TinyDictate", target: "tinydictate"

  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/TinyDictate.app"]
  end

  uninstall quit: "io.github.farzin-firoozi.TinyDictate"

  zap trash: [
    "~/Library/Application Support/TinyDictate",
    "~/Library/Logs/TinyDictate.log",
    "~/Library/Preferences/io.github.farzin-firoozi.TinyDictate.plist",
  ]

  caveats <<~EOS
    TinyDictate is ad-hoc signed and not notarized (no Apple Developer ID).
    This cask clears the quarantine flag so that it opens normally.
    After an upgrade, allow Accessibility access again. If the switch in
    System Settings is already on, remove TinyDictate from the list first.
  EOS
end
