cask "fuji-import" do
  version "1.3.0"
  sha256 "a65a7677e2e67ffa26a8ce7b4490637e7b4936c6e356f8ef76d5c6a9396395a4"

  url "https://github.com/BSoDium/Fuji-import/releases/download/v#{version}/Fuji-Import-#{version}.zip",
      verified: "github.com/BSoDium/Fuji-import/"
  name "Fuji Import"
  desc "Copies photos from a camera card to your cloud drive and says when it is safe to format"
  homepage "https://github.com/BSoDium/Fuji-import"

  livecheck do
    url :url
    strategy :github_latest
  end

  # Fuji Import is not an app to copy into Applications: its installer builds it on your Mac (with Apple's
  # Command Line Tools), asks for your photo folder, and sets up the background check. This puts the installer
  # on your PATH as `fuji-import-setup`. Run it once after installing, and again after each `brew upgrade`.
  binary "Fuji Import/Install Fuji Import.command", target: "fuji-import-setup"
  binary "Fuji Import/Uninstall Fuji Import.command", target: "fuji-import-remove"

  caveats <<~EOS
    Now run this once, in Terminal, to choose your photo folder and finish setting up:

      fuji-import-setup

    Run it again after `brew upgrade` to update the installed app (your settings are kept).
    To remove Fuji Import from this Mac (your photos and settings backup stay): `fuji-import-remove`.
  EOS
end
