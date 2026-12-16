# frozen_string_literal: true

require "bundler"
require "tmpdir"
require "yaml"

module HomebrewTap
  module TestChecks
    HOMEBREW_ENV = [
      "-u", "HOMEBREW_REQUIRE_TAP_TRUST",
      "-u", "HOMEBREW_NO_REQUIRE_TAP_TRUST",
      "HOMEBREW_NO_AUTO_UPDATE=1",
      "HOMEBREW_CACHE=#{File.join(Dir.tmpdir, "homebrew-tap-cache")}"
    ].freeze
    LOCAL_CONTENT_ENV = (HOMEBREW_ENV + ["HOMEBREW_NO_INSTALL_FROM_API=1"]).freeze

    FORMULA_TOKENS = %w[
      ansible bash bat dfu-programmer eza ffmpeg gh git-lfs gnupg goenv hugo imagemagick libyaml llama.cpp
      nodenv osv-scanner pinentry-mac platformio pyenv python@3.14 rbenv ripgrep rustup swiftformat swiftlint
      tart tfenv tree uninstall vector xcodegen yq
    ].freeze
    CASK_TOKENS = %w[
      alacritty blender blockblock docker-desktop goreleaser imageoptim karabiner-elements keepassxc
      knockknock osquery raspberry-pi-imager santa secretive visual-studio-code
    ].freeze
    RUBOCOP_PATHS = %w[lib spec].freeze

    class BundlerSupplyChain
      def initialize(root:)
        @root = root
      end

      def validate
        failures = validate_config + validate_lockfile
        raise Error, failures.join("\n") unless failures.empty?

        true
      end

      private

      def validate_config
        config = YAML.safe_load_file(
          File.join(@root, ".bundle/config"),
          permitted_classes: [],
          permitted_symbols: [],
          aliases: false
        )
        required = {
          "BUNDLE_FROZEN" => "true",
          "BUNDLE_PATH" => "vendor/gems",
          "BUNDLE_CACHE_PATH" => "vendor/cache",
          "BUNDLE_NO_INSTALL" => "true",
          "BUNDLE_DISABLE_SHARED_GEMS" => "true"
        }
        required.filter_map { |key, value| ".bundle/config must set #{key}: #{value.inspect}" unless config[key] == value }
      end

      def validate_lockfile
        text = File.read(File.join(@root, "Gemfile.lock"))
        failures = []
        failures << "Gemfile.lock is missing CHECKSUMS" unless text.match?(/\ACHECKSUMS\n|\nCHECKSUMS\n/)
        specs = Bundler::LockfileParser.new(text).specs
        failures.concat(validate_spec_checksums(text, specs))
        failures.concat(validate_cached_gems(specs))
        failures
      end

      def validate_spec_checksums(text, specs)
        specs.filter_map do |spec|
          version = spec.platform.to_s == "ruby" ? spec.version.to_s : "#{spec.version}-#{spec.platform}"
          next if text.include?("  #{spec.name} (#{version}) sha256=")

          "missing checksum for #{spec.name} (#{version})"
        end
      end

      def validate_cached_gems(specs)
        expected = specs.map { |spec| "#{spec.full_name}.gem" }.sort
        actual = Dir[File.join(@root, "vendor/cache/*.gem")].map { |path| File.basename(path) }.sort
        (expected - actual).map { |gem| "missing cached gem: vendor/cache/#{gem}" } +
          (actual - expected).map { |gem| "extra cached gem: vendor/cache/#{gem}" }
      end
    end

    class WorkflowPins
      ALLOWED_ACTIONS = %w[
        actions/checkout
        ruby/setup-ruby
      ].freeze

      def initialize(root:)
        @root = root
      end

      def validate
        failures = []
        Dir[File.join(@root, ".github/workflows/*.{yml,yaml}")].sort.each do |path|
          workflow = YAML.safe_load_file(
            path,
            permitted_classes: [],
            permitted_symbols: [],
            aliases: false
          )
          unless workflow.is_a?(Hash)
            failures << "#{relative(path)} must contain a workflow mapping"
            next
          end

          triggers = workflow.key?("on") ? workflow["on"] : workflow[true]
          failures << "#{relative(path)} uses pull_request_target" if trigger?(triggers, "pull_request_target")
          validate_permissions(failures, path, workflow["permissions"])

          jobs = workflow["jobs"]
          unless jobs.is_a?(Hash)
            failures << "#{relative(path)} must contain a jobs mapping"
            next
          end

          jobs.each do |job_name, job|
            unless job.is_a?(Hash)
              failures << "#{relative(path)} job #{job_name} must be a mapping"
              next
            end

            validate_permissions(failures, path, job["permissions"], job_name:) if job.key?("permissions")
            validate_uses(failures, path, job["uses"], "job #{job_name}") if job.key?("uses")

            Array(job["steps"]).each_with_index do |step, index|
              next unless step.is_a?(Hash)

              location = "job #{job_name} step #{index + 1}"
              validate_uses(failures, path, step["uses"], location, step:)
              validate_cache(failures, path, step)
            end
          end
        end
        raise Error, failures.join("\n") unless failures.empty?

        true
      end

      private

      def trigger?(triggers, name)
        case triggers
        when String
          triggers == name
        when Array
          triggers.include?(name)
        when Hash
          triggers.key?(name)
        else
          false
        end
      end

      def validate_permissions(failures, path, permissions, job_name: nil)
        return if permissions == { "contents" => "read" }
        return if job_name && permissions == {}

        location = job_name ? " job #{job_name}" : ""
        failures << "#{relative(path)}#{location} must use read-only contents permissions"
      end

      def validate_uses(failures, path, uses, location, step: nil)
        return if uses.nil?

        unless uses.is_a?(String)
          failures << "#{relative(path)} #{location} has an invalid action reference"
          return
        end
        return if uses.start_with?("./")

        action = uses.split("@", 2).first
        unless ALLOWED_ACTIONS.include?(action)
          failures << "#{relative(path)} #{location} action is not allowed: #{action}"
          return
        end

        unless uses.match?(/@[0-9a-f]{40}\z/i) || uses.match?(/@sha256:[0-9a-f]{64}\z/i)
          failures << "#{relative(path)} #{location} action is not SHA-pinned: #{uses}"
        end

        return unless action == "actions/checkout"

        with = step&.fetch("with", nil)
        return if with.is_a?(Hash) && with["persist-credentials"] == false

        failures << "#{relative(path)} #{location} checkout must disable persisted credentials"
      end

      def validate_cache(failures, path, step)
        uses = step["uses"]
        if uses.is_a?(String) && uses.split("@", 2).first == "actions/cache"
          failures << "#{relative(path)} uses the shared GitHub Actions cache"
        end

        with = step["with"]
        return unless with.is_a?(Hash)
        return unless with.any? { |key, value| %w[cache bundler-cache].include?(key) && value != false }

        failures << "#{relative(path)} enables an implicit setup-action cache"
      end

      def relative(path)
        path.delete_prefix("#{@root}/")
      end
    end

    class RubySyntax
      def initialize(root:, runner:, quiet: false)
        @root = root
        @runner = runner
        @quiet = quiet
      end

      def validate
        ruby_files.each { |path| run!("ruby", "-c", path) }
        true
      end

      private

      def run!(*cmd)
        @quiet ? @runner.run_quiet!(*cmd) : @runner.run!(*cmd)
      end

      def ruby_files
        Dir[File.join(@root, "{lib,spec}/**/*.rb")] +
          Dir[File.join(@root, "Formula/**/*.rb")] +
          Dir[File.join(@root, "Casks/**/*.rb")]
      end
    end

    class ShellSyntax
      def initialize(root:, runner:, quiet: false)
        @root = root
        @runner = runner
        @quiet = quiet
      end

      def validate
        scripts.each { |path| run!("bash", "-n", path) }
        true
      end

      private

      def run!(*cmd)
        @quiet ? @runner.run_quiet!(*cmd) : @runner.run!(*cmd)
      end

      def scripts
        Dir[File.join(@root, "script/*")].select do |path|
          File.file?(path) && File.open(path, &:readline).include?("bash")
        rescue EOFError
          false
        end
      end
    end

    class FormulaParsing
      def initialize(root:, runner:)
        @root = root
        @runner = runner
      end

      def validate
        ProvenanceManifest.new(root: @root).validate
        script = <<~'RUBY'
          require "digest"
          require "formulary"
          require "pathname"
          require "simulate_system"
          require "yaml"

          manifest_path = ARGV.shift
          manifest = YAML.safe_load_file(manifest_path, permitted_classes: [], permitted_symbols: [], aliases: false)
          root = File.realpath(File.dirname(manifest_path))

          systems = [
            { os: :tahoe, arch: :arm },
            { os: :tahoe, arch: :intel },
            { os: :linux, arch: :arm },
            { os: :linux, arch: :intel },
          ]

          ARGV.each do |path|
            contents = File.read(path)
            name = File.basename(path, ".rb")
            provenance = manifest.fetch("formulae").fetch(name)
            macos_only = contents.include?("depends_on :macos")
            arm_only = contents.include?("depends_on arch: :arm64")
            systems.each do |system|
              next if macos_only && system[:os] == :linux
              next if arm_only && system[:arch] == :intel

              Homebrew::SimulateSystem.with(**system) do
                formula = Formulary.from_contents(name, Pathname(path), contents)
                raise "#{path}: missing stable URL for #{system}" if formula.stable.url.blank?
                raise "#{path}: mutable head spec" if formula.head
                unless formula.pkg_version.to_s == provenance.fetch("version")
                  raise "#{path}: stable version does not match provenance.yml"
                end

                stable = formula.stable.resource
                raise "#{path}: stable URL must use HTTPS" unless stable.url.start_with?("https://")
                if stable.url.end_with?(".git")
                  revision = stable.specs[:revision]
                  unless revision&.match?(/\A[0-9a-f]{40}\z/i)
                    raise "#{path}: stable Git source must use a full revision"
                  end
                elsif stable.checksum.blank?
                  raise "#{path}: missing stable checksum for #{system}"
                end

                formula.stable.resources.each_value do |resource|
                  raise "#{path}: resource URL must use HTTPS" unless resource.url.start_with?("https://")
                  raise "#{path}: resource #{resource.name} is missing a checksum" if resource.checksum.blank?
                end

                patches = formula.stable.patches + formula.stable.resources.values.flat_map(&:patches)
                local_paths = patches.grep(LocalPatch).map { |patch| patch.file.to_s }
                recorded_patches = provenance.fetch("recipe_patches", {})
                unless local_paths.sort == recorded_patches.keys.sort
                  raise "#{path}: parsed local patch paths do not match provenance.yml"
                end
                local_paths.each do |patch_path|
                  unless patch_path.match?(%r{\APatches/#{Regexp.escape(name)}/[a-zA-Z0-9][a-zA-Z0-9_.-]*\.patch\z})
                    raise "#{path}: parsed local patch path is invalid"
                  end
                  file = File.join(root, patch_path)
                  unless File.file?(file) && File.realpath(file) == file
                    raise "#{path}: parsed local patch must be a regular file without symlinks"
                  end
                  bytes = File.binread(file)
                  metadata = recorded_patches.fetch(patch_path)
                  blob = Digest::SHA1.hexdigest("blob #{bytes.bytesize}\0" + bytes)
                  unless metadata["blob"] == blob && metadata["sha256"] == Digest::SHA256.hexdigest(bytes)
                    raise "#{path}: parsed local patch bytes do not match provenance.yml"
                  end
                end
                patches.each do |patch|
                  next unless patch.respond_to?(:resource)

                  resource = patch.resource
                  raise "#{path}: patch URL must use HTTPS" unless resource.url.start_with?("https://")
                  raise "#{path}: external patch is missing a checksum" if resource.checksum.blank?
                end
                collector = formula.bottle_specification.collector
                bottles = collector.tags.to_h do |tag|
                  [tag.to_s, collector.specification_for(tag).checksum.to_s]
                end
                expected_bottles = provenance.dig("bottles", "digests") || {}
                raise "#{path}: bottle digests do not match provenance.yml" unless bottles == expected_bottles
                next if collector.tags.empty?

                expected = "https://ghcr.io/v2/homebrew/core"
                unless formula.bottle_specification.root_url == expected
                  raise "#{path}: bottle root must be #{expected}"
                end
              end
            end
          end
        RUBY
        @runner.run!(
          "env",
          *LOCAL_CONTENT_ENV,
          "brew",
          "ruby",
          "-e",
          script,
          File.join(@root, "provenance.yml"),
          *Dir[File.join(@root, "Formula/**/*.rb")].sort,
        )
        true
      end
    end

    class CaskParsing
      def initialize(root:, runner:)
        @root = root
        @runner = runner
      end

      def validate
        script = <<~'RUBY'
          require "simulate_system"
          require "cask/cask_loader"
          require "yaml"

          manifest = YAML.safe_load_file(ARGV.shift, permitted_classes: [], permitted_symbols: [], aliases: false)

          [:tahoe, :sonoma, :sequoia].product([:arm, :intel]).each do |os, arch|
            Homebrew::SimulateSystem.with(os: os, arch: arch) do
              ARGV.each do |path|
                next if os != :tahoe && File.basename(path) != "secretive.rb"

                cask = Cask::CaskLoader::FromContentLoader.new(File.read(path)).load(config: nil)
                provenance = manifest.fetch("casks").fetch(cask.token)
                raise "#{path}: missing version for #{arch}" if cask.version.blank?
                raise "#{path}: missing sha256 for #{arch}" if cask.sha256.blank? || cask.sha256.to_s == "no_check"
                expected_version = provenance.fetch("version")
                expected_digests = provenance.fetch("artifacts").values
                expected_url = nil
                if cask.token == "secretive"
                  platform = os == :sonoma ? "sonoma" : "sequoia_or_newer"
                  expected_version = provenance.fetch("platform_versions").fetch(platform)
                  expected_digests = [provenance.fetch("artifacts").fetch("#{platform}_#{expected_version}")]
                  expected_url = "https://github.com/maxgoedjen/secretive/releases/download/v#{expected_version}/Secretive.zip"
                end
                unless cask.version.to_s == expected_version && (os != :tahoe || cask.version.to_s == provenance.fetch("version"))
                  raise "#{path}: selected version does not match provenance.yml for #{os}/#{arch}"
                end
                unless expected_digests.include?(cask.sha256.to_s)
                  raise "#{path}: selected sha256 does not match provenance.yml for #{os}/#{arch}"
                end
                if expected_url && cask.url.to_s != expected_url
                  raise "#{path}: selected URL does not match #{platform} provenance"
                end
                raise "#{path}: missing URL for #{arch}" if cask.url.to_s.blank?
                raise "#{path}: URL must use HTTPS" unless cask.url.to_s.start_with?("https://")
                install_classes = %w[App Artifact Binary Installer Pkg Suite]
                unless cask.artifacts.any? { |artifact| install_classes.include?(artifact.class.name.split("::").last) }
                  raise "#{path}: missing install artifact for #{arch}"
                end
                if File.read(path).match?(/\b(?:xattr|quarantine|no-quarantine)\b/i)
                  raise "#{path}: quarantine removal is prohibited"
                end
              end
            end
          end
        RUBY
        @runner.run!(
          "env",
          *LOCAL_CONTENT_ENV,
          "brew",
          "ruby",
          "-e",
          script,
          File.join(@root, "provenance.yml"),
          *Dir[File.join(@root, "Casks/**/*.rb")].sort,
        )
        true
      end
    end

    class HomebrewStyle
      def initialize(root:, runner:, quiet: false)
        @root = root
        @runner = runner
        @quiet = quiet
      end

      def validate
        files = Dir[File.join(@root, "{Formula,Casks}/**/*.rb")].sort
        run!(
          "env",
          *HOMEBREW_ENV,
          "brew",
          "style",
          "--except-cops",
          "Layout/HashAlignment,FormulaAudit/BottleDigestIndentation",
          *files,
        )
        true
      end

      private

      def run!(*cmd)
        @quiet ? @runner.run_quiet!(*cmd) : @runner.run!(*cmd)
      end
    end

    class RuboCop
      def initialize(root:, runner:, quiet: false)
        @root = root
        @runner = runner
        @quiet = quiet
      end

      def validate
        run!(
          "env",
          "RUBOCOP_CACHE_ROOT=#{File.join(@root, "tmp/rubocop_cache")}",
          "bundle",
          "exec",
          "rubocop",
          "-c",
          File.join(@root, ".rubocop.yml"),
          *RUBOCOP_PATHS.map { |path| File.join(@root, path) },
        )
        true
      end

      private

      def run!(*cmd)
        @quiet ? @runner.run_quiet!(*cmd) : @runner.run!(*cmd)
      end
    end

    class BrewfileParsing
      def initialize(root:, runner:)
        @root = root
        @runner = runner
      end

      def validate
        script = <<~RUBY
          require "bundle/dsl"
          require "pathname"

          brewfile = Pathname(ARGV.fetch(0))
          entries = Homebrew::Bundle::Dsl.new(brewfile).entries

          unless entries.any? { |entry| entry.type == :tap && entry.name == "grantbirki/tap" }
            raise "Brewfile must tap grantbirki/tap"
          end
        RUBY
        @runner.run!(
          "env",
          *HOMEBREW_ENV,
          "brew",
          "ruby",
          "-e",
          script,
          File.join(@root, "Brewfile"),
        )
        true
      end
    end

    class BrewfilePins
      def initialize(root:)
        @root = root
      end

      def validate
        entries = Brewfile.new(path: File.join(@root, "Brewfile")).tap_entries
        expected = FORMULA_TOKENS.map { |token| [:brew, token] } + CASK_TOKENS.map { |token| [:cask, token] }
        actual = entries.map { |entry| [entry.type, entry.token] }
        failures = (expected - actual).map { |type, token| "Brewfile is missing #{type} #{TAP_NAME}/#{token}" }
        failures.concat((actual - expected).map { |type, token| "Brewfile has unexpected #{type} #{TAP_NAME}/#{token}" })
        failures.concat(actual.tally.filter_map do |(type, token), count|
          "Brewfile duplicates #{type} #{TAP_NAME}/#{token}" if count > 1
        end)
        failures.concat(trust_failures)
        raise Error, failures.join("\n") unless failures.empty?

        true
      end

      private

      def trust_failures
        text = File.read(File.join(@root, "Brewfile"))
        failures = []
        failures << "Brewfile must set cask_args require_sha: true" unless text.match?(/^cask_args\s+require_sha:\s*true\s*$/)
        failures << "Brewfile must not trust the entire tap" if text.match?(/^\s*tap\s+["']#{Regexp.escape(TAP_NAME)}["'].*trusted:\s*true/)
        (FORMULA_TOKENS.map { |token| [:brew, token] } + CASK_TOKENS.map { |token| [:cask, token] }).each do |type, token|
          pattern = /^\s*#{type}\s+["']#{Regexp.escape(TAP_NAME)}\/#{Regexp.escape(token)}["'].*trusted:\s*true/
          failures << "Brewfile #{type} #{TAP_NAME}/#{token} must set trusted: true" unless text.match?(pattern)
        end
        failures
      end
    end
  end
end
