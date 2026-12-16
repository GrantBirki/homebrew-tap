# frozen_string_literal: true

require "rbconfig"
require "rubygems/version"

module HomebrewTap
  class Installer
    USAGE = <<~USAGE
      Usage: script/install [options]

      Installs missing Brewfile packages and pins reviewed versions from grantbirki/tap.
      Also maintains optional recipes already installed from this tap.

      Options:
        --dry-run      Print planned actions without changing Homebrew state
        --no-repoint   Do not reinstall packages currently sourced from another tap
        --no-update    Skip brew update
        --help         Show this help

      Note: changing cask versions or taps uses brew reinstall and may trigger
      hooks, sudo prompts, or application restarts.
    USAGE

    HOMEBREW_ENV = { "HOMEBREW_REQUIRE_TAP_TRUST" => nil, "HOMEBREW_NO_REQUIRE_TAP_TRUST" => nil }.freeze
    UPDATE_ENV = HOMEBREW_ENV.merge("HOMEBREW_UPDATE_TO_TAG" => "1").freeze
    MIN_HOMEBREW_MAJOR = 6
    PRIVILEGED_CASKS = %w[blockblock docker-desktop karabiner-elements osquery santa].freeze
    STATUS_ORDER = %i[tap_managed wrong_tap missing unknown_receipt].freeze
    STATUS_LABELS = {
      tap_managed: "tap-managed",
      wrong_tap: "wrong-tap",
      missing: "missing",
      unknown_receipt: "unknown-receipt"
    }.freeze

    attr_reader :argv, :runner, :out, :err, :repo_root, :brewfile_path, :ui

    def initialize(argv:, runner: Runner.new, out: $stdout, err: $stderr, repo_root: ROOT, ui: nil)
      @argv = argv.dup
      @runner = runner
      @out = out
      @err = err
      @ui = ui || UI.new(out: out, err: err)
      @repo_root = repo_root
      @brewfile_path = File.join(repo_root, "Brewfile")
      @dry_run = false
      @repoint = true
      @update = true
      @status_counts = Hash.new(0)
      @target_versions = {}
    end

    def run
      parse_args!
      return help(0) if @help

      validate!
      ui.step("Using Brewfile: #{brewfile_path}")
      @scanner = ReceiptScanner.new(prefix: runner.capture("brew", "--prefix").strip, runner: runner)
      entries = managed_entries
      statuses = inspect_entries(entries)
      ensure_known_receipts!(statuses)
      if @repoint && (conflict = statuses.find { |status| status.wrong_tap? && status.pinned })
        raise Error, "#{entry_label(conflict.entry)} is pinned to another tap. Unpin it before repointing or use --no-repoint."
      end

      update!
      validate_homebrew_version!
      tap!
      TapCheckout.new(runner: runner, repo_root: repo_root, ui: ui).with_current_checkout(dry_run: dry_run?) do
        bundle_install!(statuses)
        statuses = scan(entries) unless dry_run?
        ensure_known_receipts!(statuses)
        reconcile!(statuses)
        statuses = scan(entries) unless dry_run?
        verify_final_receipts!(statuses)
        update_status_counts(statuses)
      end
      ui.success(dry_run? ? "Dry run complete" : "Install complete")
      ui.info("Repoint summary: #{summary}") unless @status_counts.empty?
      0
    rescue Error => e
      ui.error(e.message)
      1
    end

    private

    def dry_run?
      @dry_run
    end

    def parse_args!
      until argv.empty?
        case (arg = argv.shift)
        when "--dry-run" then @dry_run = true
        when "--no-repoint" then @repoint = false
        when "--no-update" then @update = false
        when "--help", "-h" then @help = true
        else
          err.puts "Unknown option: #{arg}"
          return help(2)
        end
      end
    end

    def help(status)
      out.puts USAGE
      raise SystemExit, status if status != 0

      status
    end

    def validate!
      raise Error, "Homebrew is not installed. See https://brew.sh/ to install it first." unless runner.command_available?("brew")
      raise Error, "Brewfile not found at #{brewfile_path}." unless File.file?(brewfile_path)
    end

    def update!
      if !@update
        ui.skip("Skipping brew update")
      elsif dry_run?
        ui.dry_run("HOMEBREW_UPDATE_TO_TAG=1 brew update")
      else
        ui.step("Updating Homebrew to a stable tag")
        runner.run!(UPDATE_ENV, "brew", "update")
      end
    end

    def validate_homebrew_version!
      output = runner.capture("brew", "--version")
      major = output[/\AHomebrew\s+(\d+)/, 1]&.to_i
      return if major && major >= MIN_HOMEBREW_MAJOR

      found = output.lines.first.to_s.strip
      raise Error, "Homebrew #{MIN_HOMEBREW_MAJOR} or newer is required; found #{found.empty? ? "an unknown version" : found}."
    end

    def tap!
      if dry_run?
        ui.dry_run("brew tap #{TAP_NAME} #{repo_root} if missing")
        return
      end

      ui.step("Ensuring #{TAP_NAME} is tapped")
      tap_path = runner.capture("brew", "--repo", TAP_NAME, allow_failure: true).strip
      if !tap_path.empty? && File.directory?(tap_path)
        ui.success("#{TAP_NAME} already tapped at #{tap_path}")
        return
      end

      result = runner.run(HOMEBREW_ENV, "brew", "tap", TAP_NAME, repo_root)
      runner.run!(HOMEBREW_ENV, "brew", "tap", TAP_NAME) unless result.success?
    end

    def inspect_entries(entries)
      if entries.empty?
        ui.skip("No #{TAP_NAME} Brewfile entries to inspect")
        return []
      end

      ui.step("Inspecting #{entries.length} tap packages")
      scan(entries).each { |status| report_status(status) }
    end

    def managed_entries
      manifest = ProvenanceManifest.new(root: repo_root)
      manifest.validate
      entries = Brewfile.new(path: brewfile_path).tap_entries
      { brew: "formulae", cask: "casks" }.each do |type, section|
        manifest.data.fetch(section).each do |token, record|
          entry = BrewfileEntry.new(type: type, token: token, full_name: "#{TAP_NAME}/#{token}")
          unless entries.include?(entry)
            status = @scanner.classify(entry)
            ensure_known_receipts!([status])
            next unless status.state == :tap_managed

            entries << entry
          end

          @target_versions[entry] = target_version(record)
        end
      end
      entries.reject do |entry|
        raise Error, "Missing provenance for #{entry.full_name}." unless @target_versions.key?(entry)

        RbConfig::CONFIG["host_cpu"] != "arm64" && File.read(package_path(entry)).include?("depends_on arch: :arm64")
      end
    end

    def target_version(record)
      return record.fetch("version") unless record.key?("platform_versions")

      platform = case MacOS.version.to_i
                 when ..10 then "catalina_or_older"
                 when 11 then "big_sur"
                 when 12, 13 then "monterey_ventura"
                 when 14 then "sonoma"
                 else "sequoia_or_newer"
                 end
      record.fetch("platform_versions").fetch(platform) { raise Error, "Missing version for #{platform}" }
    end

    def scan(entries)
      entries.map { |entry| @scanner.classify(entry) }
    end

    def ensure_known_receipts!(statuses)
      unknown = statuses.select { |status| status.state == :unknown_receipt }
      return if unknown.empty?

      details = unknown.map do |status|
        "#{entry_label(status.entry)} at #{status.path || "unknown path"}: #{status.error || "unknown receipt format"}"
      end
      raise Error, "Refusing to change Homebrew state because receipt provenance is unknown:\n#{details.join("\n")}"
    end

    def reconcile!(statuses)
      if statuses.empty?
        ui.skip("No #{TAP_NAME} Brewfile entries to repoint")
        return
      end

      statuses.each do |status|
        entry = status.entry
        if status.wrong_tap? && !@repoint
          ui.skip("Skipping repoint for #{entry.full_name}")
          next
        end

        next if status.state == :missing && !dry_run?

        if status.wrong_tap? || (status.state == :tap_managed && !status.matches_version?(target_version_for(entry)))
          reinstall(status)
        end
        next if status.pinned

        package_command("pin", entry) if dry_run? || @scanner.classify(entry).state == :tap_managed
      end
    end

    def reinstall(status)
      package_command("unpin", status.entry) if status.pinned
      package_command("reinstall", status.entry)
    ensure
      package_command("pin", status.entry) if status.pinned
    end

    def report_status(status)
      target = "#{TAP_NAME} #{target_version_for(status.entry)}"
      markers = status_markers(status)
      case status.state
      when :missing
        ui.warning("#{entry_label(status.entry)}: not installed -> #{target}#{markers}")
      when :tap_managed
        message = "#{entry_label(status.entry)}: #{status.tap} #{status.installed_version} -> #{target}#{markers}"
        if status.pinned && status.matches_version?(target_version_for(status.entry))
          ui.success(message)
        else
          ui.warning(message)
        end
      when :wrong_tap
        ui.warning("#{entry_label(status.entry)}: #{status.tap} #{status.installed_version} -> #{target}#{markers}")
      when :unknown_receipt
        ui.warning("#{entry_label(status.entry)} has an unknown receipt: #{status.error}")
      end
    end

    def status_markers(status)
      markers = []
      markers << "PINNED" if status.pinned
      markers << "PRIVILEGED" if privileged_cask?(status.entry)
      if status.app_version && status.app_version != status.installed_version
        markers << "APP #{status.app_version}"
      end
      markers << "DOWNGRADE" if downgrade?(status.app_version || status.installed_version, target_version_for(status.entry))
      markers.empty? ? "" : " #{markers.map { |marker| "[#{marker}]" }.join(" ")}"
    end

    def privileged_cask?(entry)
      entry.type == :cask && PRIVILEGED_CASKS.include?(entry.token)
    end

    def downgrade?(installed, target)
      return false unless installed && target

      Gem::Version.new(normalize_version(installed)) > Gem::Version.new(normalize_version(target))
    rescue ArgumentError
      false
    end

    def normalize_version(version)
      version.to_s.tr("_,", ".")
    end

    def package_command(action, entry)
      flag = entry.type == :brew ? "--formula" : "--cask"
      if dry_run?
        ui.dry_run("brew #{action} #{flag} #{entry.full_name}")
      else
        runner.run!(HOMEBREW_ENV, "brew", action, flag, entry.full_name)
      end
    end

    def bundle_install!(statuses)
      env = HOMEBREW_ENV.dup
      unless @repoint
        statuses.select(&:wrong_tap?).group_by { |status| status.entry.type }.each do |type, skipped|
          key = "HOMEBREW_BUNDLE_#{type.to_s.upcase}_SKIP"
          env[key] = (ENV[key].to_s.split + skipped.flat_map { |s| [s.entry.token, s.entry.full_name] }).join(" ")
        end
      end

      if dry_run?
        ui.dry_run("brew bundle install --file=#{brewfile_path} --no-upgrade")
      else
        ui.step("Installing missing Brewfile packages and establishing item trust")
        runner.run!(env, "brew", "bundle", "install", "--file=#{brewfile_path}", "--no-upgrade")
      end
    end

    def verify_final_receipts!(statuses)
      ensure_known_receipts!(statuses)
      return if dry_run?

      failures = statuses.filter_map do |status|
        entry = status.entry
        next if status.wrong_tap? && !@repoint

        if status.wrong_tap?
          "#{entry_label(entry)} is still sourced from #{status.tap} #{status.installed_version}"
        elsif !status.matches_version?(target_version_for(entry)) || !status.pinned
          "#{entry_label(entry)} must be installed and pinned at #{target_version_for(entry)} (found #{status.installed_version || "missing"})#{status_markers(status)}"
        end
      end
      raise Error, "Repoint validation failed:\n#{failures.join("\n")}" unless failures.empty?
    end

    def update_status_counts(statuses)
      @status_counts = Hash.new(0)
      statuses.each { |status| @status_counts[status.state] += 1 }
    end

    def package_path(entry)
      directory = entry.type == :brew ? "Formula" : "Casks"
      File.join(repo_root, directory, "#{entry.token}.rb")
    end

    def target_version_for(entry)
      @target_versions.fetch(entry)
    end

    def entry_label(entry)
      "#{entry.type} #{entry.token}"
    end

    def summary
      STATUS_ORDER.map do |state|
        count = @status_counts[state]
        "#{count} #{STATUS_LABELS.fetch(state)}" if count.positive?
      end.compact.join(", ")
    end
  end
end
