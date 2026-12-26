cask "fuji-keep" do
  version "1.3.0"
  sha256 "52d51bb7f3597a2b1cf64c0b7759c448b0154a9e209fac2e105242f586d9e967"

  url "https://github.com/BSoDium/Fuji-import/releases/download/v#{version}/Fuji-Keep-#{version}.zip",
      verified: "github.com/BSoDium/Fuji-import/"
  name "Fuji Keep"
  desc "Cull RAW+JPEG photos after an import: keep, edit or trash"
  homepage "https://github.com/BSoDium/Fuji-import"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "Fuji Keep.app"

  # Fuji Keep is signed ad hoc (no paid Apple Developer ID), so Gatekeeper blocks it while it carries the
  # download quarantine flag. This removes that flag from the installed app, and nothing else.
  postflight_steps do
    run "/usr/bin/xattr",
        args:         ["-dr", "com.apple.quarantine", "{{appdir}}/Fuji Keep.app"],
        must_succeed: false
  end

  zap trash: "~/Library/Preferences/local.fuji-cull.plist"
  # Your marks stay in ~/Library/Application Support/FujiCull on purpose: zap does not delete them.
end
