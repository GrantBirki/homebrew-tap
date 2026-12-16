# Brewfile for GrantBirki's bootstrap tap
# Use this with `brew bundle --file=Brewfile`

# Ensure the tap is available locally so tap-specific formulae and casks can be installed
tap "grantbirki/tap"

# Refuse casks without a pinned checksum. Trust is granted per tap item below,
# not to every formula and cask the tap may contain in the future.
cask_args require_sha: true

# Shell
brew "grantbirki/tap/bash", trusted: true

### Personal Tools I Maintain ###

# CLI tool for macOS to uninstall an app from your system
brew "grantbirki/tap/uninstall", trusted: true

### Pinned CLI Tools ###

# YAML parser library
brew "grantbirki/tap/libyaml", trusted: true
# Local language model inference and browser chat UI
brew "grantbirki/tap/llama.cpp", trusted: true
# Display directories as trees
brew "grantbirki/tap/tree", trusted: true
# Infrastructure automation
brew "grantbirki/tap/ansible", trusted: true
# Display file contents with syntax highlighting
brew "grantbirki/tap/bat", trusted: true
# Device firmware update utility
brew "grantbirki/tap/dfu-programmer", trusted: true
# Modern, maintained replacement for ls
brew "grantbirki/tap/eza", trusted: true
# Git extension for large files
brew "grantbirki/tap/git-lfs", trusted: true
# GitHub command-line tool
brew "grantbirki/tap/gh", trusted: true
# Audio/video processing toolkit
brew "grantbirki/tap/ffmpeg", trusted: true
# Image manipulation toolkit
brew "grantbirki/tap/imagemagick", trusted: true
# GNU Pretty Good Privacy package
brew "grantbirki/tap/gnupg", trusted: true
# Static site generator
brew "grantbirki/tap/hugo", trusted: true
# Vulnerability scanner backed by OSV
brew "grantbirki/tap/osv-scanner", trusted: true
# Pinentry for GPG on Mac
brew "grantbirki/tap/pinentry-mac", trusted: true
# Embedded development tools
brew "grantbirki/tap/platformio", trusted: true
# Python 3.14
brew "grantbirki/tap/python@3.14", trusted: true
# Fast recursive search
brew "grantbirki/tap/ripgrep", trusted: true
# Rust toolchain installer
brew "grantbirki/tap/rustup", trusted: true
# Swift formatter
brew "grantbirki/tap/swiftformat", trusted: true
# Swift linter
brew "grantbirki/tap/swiftlint", trusted: true
# macOS and Linux virtual machines on Apple hardware
brew "grantbirki/tap/tart", trusted: true
# Terraform version manager
brew "grantbirki/tap/tfenv", trusted: true
# Observability data pipeline (ARM macOS only)
if OS.mac? && RbConfig::CONFIG["host_cpu"] == "arm64"
  brew "grantbirki/tap/vector", trusted: true
end
# Xcode project generator
brew "grantbirki/tap/xcodegen", trusted: true
# YAML processor
brew "grantbirki/tap/yq", trusted: true

### Version Managers ###

# Go version management
brew "grantbirki/tap/goenv", trusted: true
# Node.js version manager
brew "grantbirki/tap/nodenv", trusted: true
# Python version management
brew "grantbirki/tap/pyenv", trusted: true
# Ruby version manager
brew "grantbirki/tap/rbenv", trusted: true

### Casks ###

# Release automation
cask "grantbirki/tap/goreleaser", trusted: true

# GPU-accelerated terminal emulator
cask "grantbirki/tap/alacritty", trusted: true
# 3D creation suite (Apple Silicon only)
if OS.mac? && RbConfig::CONFIG["host_cpu"] == "arm64"
  cask "grantbirki/tap/blender", trusted: true
end
# Persistence monitor
cask "grantbirki/tap/blockblock", trusted: true
# Container development
cask "grantbirki/tap/docker-desktop", trusted: true
# Endpoint instrumentation and scheduled host queries
cask "grantbirki/tap/osquery", trusted: true
# Pinned keyboard customiser from this tap
cask "grantbirki/tap/karabiner-elements", trusted: true
# Password manager app
cask "grantbirki/tap/keepassxc", trusted: true
# Image compression GUI
cask "grantbirki/tap/imageoptim", trusted: true
# Raspberry Pi image writer
cask "grantbirki/tap/raspberry-pi-imager", trusted: true
# Pinned KnockKnock version from this tap
cask "grantbirki/tap/knockknock", trusted: true
# Secure Enclave SSH agent
cask "grantbirki/tap/secretive", trusted: true
# Pinned Santa version from this tap
cask "grantbirki/tap/santa", trusted: true
# Code editor
cask "grantbirki/tap/visual-studio-code", trusted: true
