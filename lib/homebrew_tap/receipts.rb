# frozen_string_literal: true

require "json"

module HomebrewTap
  ReceiptStatus = Struct.new(:entry, :state, :source_tap, :installed_version, :path, :error, :pinned, :app_version, keyword_init: true) do
    def tap
      source_tap
    end

    def wrong_tap?
      state == :wrong_tap
    end

    def matches_version?(version)
      installed_version == version && (app_version.nil? || app_version == version)
    end
  end

  class ReceiptScanner
    attr_reader :prefix

    def initialize(prefix:, runner: Runner.new)
      @prefix = prefix
      @runner = runner
    end

    def classify(entry)
      path = receipt_path(entry)
      return ReceiptStatus.new(entry: entry, state: :missing) unless path

      data = JSON.parse(File.read(path))
      return unknown(entry, path, "receipt root is not an object") unless data.is_a?(Hash)

      source = data["source"]
      return unknown(entry, path, "receipt source is not an object") unless source.is_a?(Hash)

      tap = source["tap"]
      return unknown(entry, path, "receipt source.tap is missing") unless present_string?(tap)

      version = installed_version(entry, source, path)
      return unknown(entry, path, "receipt source version is missing") unless present_string?(version)
      return unknown(entry, path, "invalid receipt version") if version.include?("/") || %w[. ..].include?(version)

      pin = File.join(prefix, "var/homebrew", entry.type == :brew ? "pinned" : "pinned_casks", entry.token)
      target = File.join(prefix, entry.type == :brew ? "Cellar" : "Caskroom", entry.token, version)
      if File.symlink?(pin) && !File.identical?(pin, target)
        return unknown(entry, path, "Homebrew pin does not match the installed version")
      end

      ReceiptStatus.new(
        entry: entry,
        state: receipt_state(tap),
        source_tap: tap,
        installed_version: version,
        app_version: (linked_app_version(target, entry.token) if entry.type == :cask && tap == TAP_NAME),
        pinned: File.symlink?(pin),
        path: path
      )
    rescue JSON::ParserError, Errno::ENOENT => e
      ReceiptStatus.new(entry: entry, state: :unknown_receipt, path: path, error: e.message)
    end

    private

    def linked_app_version(target, token)
      app = Dir.glob("*.app", base: target).find { |name| File.symlink?(File.join(target, name)) }
      return unless app

      plist = File.join(target, app, "Contents/Info.plist")
      version = @runner.capture("/usr/bin/plutil", "-extract", "CFBundleShortVersionString", "raw", "-o", "-", plist).strip
      case token
      when "docker-desktop"
        build = @runner.capture("/usr/bin/plutil", "-extract", "CFBundleVersion", "raw", "-o", "-", plist).strip
        "#{version},#{build}"
      when "raspberry-pi-imager"
        version.delete_prefix("v")
      else
        version
      end
    end

    def receipt_path(entry)
      case entry.type
      when :brew
        paths = Dir[File.join(prefix, "Cellar", entry.token, "*", "INSTALL_RECEIPT.json")]
        opt = File.join(prefix, "opt", entry.token)
        if File.symlink?(opt)
          active = paths.find { |path| File.identical?(opt, File.dirname(path)) }
          raise Error, "No active receipt for #{entry.full_name}" unless active

          return active
        end

        raise Error, "Ambiguous installed versions for #{entry.full_name}" if paths.length > 1

        paths.first
      when :cask
        cask_receipts(entry).max_by { |path| [File.mtime(path), path] }
      end
    end

    def receipt_state(tap)
      tap == TAP_NAME ? :tap_managed : :wrong_tap
    end

    def installed_version(entry, source, path)
      version = entry.type == :brew ? version_from_path(entry, path) : source["version"]
      return version if present_string?(version)

      version_from_path(entry, path)
    end

    def version_from_path(entry, path)
      return File.basename(File.dirname(path)) if entry.type == :brew

      match = path.match(%r{/\.metadata/([^/]+)/})
      match&.[](1)
    end

    def present_string?(value)
      value.is_a?(String) && !value.empty?
    end

    def unknown(entry, path, error)
      ReceiptStatus.new(entry: entry, state: :unknown_receipt, path: path, error: error)
    end

    def cask_receipts(entry)
      metadata = File.join(prefix, "Caskroom", entry.token, ".metadata")
      direct = File.join(metadata, "INSTALL_RECEIPT.json")
      nested = File.join(metadata, "*", "*", "INSTALL_RECEIPT.json")
      ([direct] + Dir[nested]).select { |path| File.file?(path) }
    end
  end
end
