cask "storage-saver-studio-app" do
  # The formula owns the verified binary. This cask owns only the Finder shortcut.
  version "1.2.0"
  sha256 "bf757fdc89a623c3040e67a1e3ecb9626cebc006e83d1322abed9f27f42e46b3"

  url "https://github.com/guerrerocarlos/storage-saver-studio/releases/download/v#{version}/SHA256SUMS.txt"
  name "Storage Saver Studio"
  desc "Install Storage Saver Studio and add its icon to the user's Applications folder"
  homepage "https://github.com/guerrerocarlos/storage-saver-studio"

  depends_on formula: "guerrerocarlos/storage-saver-studio/storage-saver-studio"
  depends_on macos: :sequoia
  depends_on arch: :arm64

  postflight_steps do
    # Check for a separate standalone copy before creating the default shortcut.
    if_path_exists "Applications/Storage Saver Studio.app", base: :home do
      unless_path_exists "Applications/Storage Saver Studio (Homebrew).app", base: :home do
        symlink "opt/storage-saver-studio/Storage Saver Studio.app", "Applications/Storage Saver Studio (Homebrew).app",
                source_base: :homebrew_prefix, target_base: :home, remove_on_uninstall: true
      end
    end
    unless_path_exists "Applications/Storage Saver Studio.app", base: :home do
      symlink "opt/storage-saver-studio/Storage Saver Studio.app", "Applications/Storage Saver Studio.app",
              source_base: :homebrew_prefix, target_base: :home, remove_on_uninstall: true
    end
  end

  caveats <<~EOS
    Open Storage Saver Studio in ~/Applications or run storage-saver-studio.
    If another copy is present, look for Storage Saver Studio (Homebrew).
    Existing apps are never replaced.
  EOS
end
