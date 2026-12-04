cask "karabiner-elements" do
  version "17.0.0"
  sha256 "97730c7d4dc831cf2fb5b5ee534ed19f885b205bf8470bf6b201f932046a53aa"

  url "https://github.com/pqrs-org/Karabiner-Elements/releases/download/v#{version}/Karabiner-Elements-#{version}.dmg"
  name "Karabiner Elements"
  desc "Keyboard customiser"
  homepage "https://karabiner-elements.pqrs.org/"

  livecheck do
    url "https://appcast.pqrs.org/karabiner-elements-appcast.xml"
    strategy :sparkle
  end

  auto_updates true
  depends_on macos: :ventura

  pkg "Karabiner-Elements.pkg"
  binary "/Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli"

  uninstall early_script: {
              executable: "/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/scripts/uninstall/remove_files.sh",
              sudo:       true,
            },
            launchctl:    [
              "org.pqrs.karabiner.agent.karabiner_grabber",
              "org.pqrs.karabiner.agent.karabiner_observer",
              "org.pqrs.karabiner.karabiner_console_user_server",
              "org.pqrs.karabiner.karabiner_grabber",
              "org.pqrs.karabiner.karabiner_observer",
              "org.pqrs.karabiner.karabiner_session_monitor",
              "org.pqrs.karabiner.NotificationWindow",
              "org.pqrs.service.agent.Karabiner-Console-User-Server-v3",
              "org.pqrs.service.agent.Karabiner-Core-Service-v3",
            ],
            quit:         "org.pqrs.Karabiner-Elements.Settings",
            signal:       [
              ["TERM", "org.pqrs.Karabiner-Menu"],
              ["TERM", "org.pqrs.Karabiner-NotificationWindow"],
            ],
            script:       {
              executable: "/Applications/Karabiner-Elements.app/Contents/Resources/uninstall_core.sh",
              sudo:       true,
            },
            pkgutil:      [
              "org.pqrs.Karabiner-DriverKit-VirtualHIDDevice",
              "org.pqrs.Karabiner-Elements",
            ],
            delete:       "/Library/Application Support/org.pqrs"

  # The system extension 'org.pqrs.Karabiner-DriverKit-VirtualHIDDevice*' should not be uninstalled by Cask.

  zap trash: [
    "~/.config/karabiner",
    "~/.local/share/karabiner",
    "~/Library/Application Scripts/org.pqrs.Karabiner-VirtualHIDDevice-Manager",
    "~/Library/Application Support/Karabiner-Elements",
    "~/Library/Caches/org.pqrs.Karabiner-Elements.Updater",
    "~/Library/Containers/org.pqrs.Karabiner-VirtualHIDDevice-Manager",
    "~/Library/HTTPStorages/org.pqrs.Karabiner-Elements.Settings",
    "~/Library/Preferences/org.pqrs.Karabiner-Elements.Updater.plist",
  ]
end
