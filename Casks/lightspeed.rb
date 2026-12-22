cask "lightspeed" do
  version "0.0.19"
  sha256 "200c67b4e3491d615274c6641ab227bb03e9e57ac6c1f2b1c6d35756f66282a0"

  url "https://github.com/Swastikdan/lightspeed/releases/download/v#{version}/Lightspeed-macOS.zip"
  name "Lightspeed"
  desc "AirDrop-style local file sharing with Android over Wi-Fi and USB+Wi-Fi"
  homepage "https://lightspeedapp.vercel.app/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Lightspeed.app"

  zap trash: [
    "~/Library/Application Support/Lightspeed",
    "~/Library/Caches/local.lightspeed.app",
    "~/Library/Preferences/local.lightspeed.app.plist",
  ]

  caveats <<~EOS
    Mac releases are self-signed and lack Apple notarization.
    If macOS blocks the first launch, either run:
      xattr -dr com.apple.quarantine "/Applications/Lightspeed.app"
    or allow it in System Settings -> Privacy & Security -> Open Anyway.

    To enable the Finder Share menu extension, go to:
      Right-click any file -> Share -> Edit Extensions... -> Lightspeed
  EOS
end
