cask "mac-eq" do
  version "0.2.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://apps.firstversion.in/mac-eq/download/#{version}"
  name "mac-eq"
  desc "Writes EQ to USB-C DSP cables"
  homepage "https://github.com/spashii/mac-eq"

  auto_updates true
  depends_on macos: :sonoma

  app "mac-eq.app"

  uninstall quit: "io.github.spashii.mac-eq"

  zap trash: [
    "~/Library/Application Support/mac-eq",
    "~/Library/Preferences/io.github.spashii.mac-eq.plist",
  ]
end
