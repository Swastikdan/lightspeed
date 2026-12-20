cask "lightspeed" do
  version "0.0.8"
  sha256 "0180c2857969886fc45e854c657d1df33126f79af27f6b7d28fab7866e203efe"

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
    Current builds are ad-hoc signed (not yet Apple-notarized).
    If macOS blocks the first launch, either run:
      xattr -dr com.apple.quarantine "/Applications/Lightspeed.app"
    or allow it in System Settings -> Privacy & Security -> Open Anyway.

    To enable the Finder Share menu extension, go to:
      Right-click any file -> Share -> Edit Extensions... -> Lightspeed
  EOS
end
