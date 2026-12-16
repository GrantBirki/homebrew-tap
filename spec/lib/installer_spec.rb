# frozen_string_literal: true

require "spec_helper"

RSpec.describe HomebrewTap::Installer do
  before do
    @packages = { "formulae" => {}, "casks" => {} }
    manifest = instance_double(HomebrewTap::ProvenanceManifest, validate: true, data: @packages)
    allow(HomebrewTap::ProvenanceManifest).to receive(:new).with(root: @root).and_return(manifest)
  end

  def write_formula(token, version)
    @packages["formulae"][token] = { "version" => version }
    write("Formula/#{token}.rb", %(  version "#{version}"\n))
  end

  def write_cask(token, version)
    @packages["casks"][token] = { "version" => version }
    write("Casks/#{token}.rb", %(  version "#{version}"\n))
  end

  def pin(prefix, type, token, version)
    target = File.join(prefix, type == :brew ? "Cellar" : "Caskroom", token, version)
    directory = File.join(prefix, "var/homebrew", type == :brew ? "pinned" : "pinned_casks")
    FileUtils.mkdir_p([directory, target])
    File.symlink(target, File.join(directory, token))
  end

  def brewfile
    write("Brewfile", <<~BREWFILE)
      tap "grantbirki/tap"
      brew "grantbirki/tap/bash"
      brew "grantbirki/tap/missing"
      cask "grantbirki/tap/alacritty"
      cask "grantbirki/tap/santa"
    BREWFILE
    write_formula("bash", "5.3.9")
    write_formula("missing", "1.0.0")
    write_cask("alacritty", "0.17.0")
    write_cask("santa", "2026.4")
  end

  def formula_receipt(tap, version)
    { "source" => { "tap" => tap, "versions" => { "stable" => version } } }
  end

  def cask_receipt(tap, version)
    { "source" => { "tap" => tap, "version" => version } }
  end

  def runner(prefix:, extra_captures: {}, failures: [], available: true, brew_version: "Homebrew 6.0.0")
    fake = FakeRunner.new(
      captures: {
        ["brew", "--prefix"] => prefix,
        ["brew", "--version"] => brew_version,
        ["brew", "--repo", "grantbirki/tap"] => @root
      }.merge(extra_captures),
      failures: failures,
      available: available
    )
    create_pin = method(:pin)
    original_run = fake.method(:run)
    fake.define_singleton_method(:run) do |*cmd|
      result = original_run.call(*cmd)
      if result.success? && %w[pin unpin].include?(cmd[2])
        type = cmd[3] == "--formula" ? :brew : :cask
        token = cmd.last.split("/").last
        if cmd[2] == "pin"
          entry = HomebrewTap::BrewfileEntry.new(type: type, token: token, full_name: cmd.last)
          installed = HomebrewTap::ReceiptScanner.new(prefix: prefix).classify(entry)
          create_pin.call(prefix, type, token, installed.installed_version)
        else
          File.unlink(File.join(prefix, "var/homebrew", type == :brew ? "pinned" : "pinned_casks", token))
        end
      end
      result
    end
    fake
  end

  it "prints help" do
    stdout = StringIO.new

    status = described_class.new(argv: ["--help"], out: stdout, err: StringIO.new, repo_root: @root).run

    expect(status).to eq(0)
    expect(stdout.string).to include("Usage: script/install", "--no-repoint")
  end

  it "only changes a pinned optional package already installed from this tap, once" do
    write("Brewfile", %(brew "grantbirki/tap/bash"\n))
    write_formula("bash", "5.0")
    write_cask("editor", "2.0")
    write_cask("absent", "1.0")
    write_formula("other", "1.0")
    receipt(@root, :brew, "other", body: formula_receipt("homebrew/core", "1.0"))
    receipt(@root, :brew, "bash", version: "5.0", body: formula_receipt("grantbirki/tap", "5.0"))
    receipt(@root, :cask, "editor", body: cask_receipt("grantbirki/tap", "1.0"))
    pin(@root, :brew, "bash", "5.0")
    pin(@root, :cask, "editor", "1.0")
    fake = runner(prefix: @root)
    out = StringIO.new
    allow(fake).to receive(:run).and_wrap_original do |original, *cmd|
      result = original.call(*cmd)
      receipt(@root, :cask, "editor", body: cask_receipt("grantbirki/tap", "2.0")) if cmd[2] == "reinstall"
      result
    end

    install = proc { |args| described_class.new(argv: args, runner: fake, out: out, repo_root: @root).run }
    expect(install.call(["--dry-run"])).to eq(0)
    expect(out.string).to include("brew unpin --cask grantbirki/tap/editor", "brew pin --cask grantbirki/tap/editor")
    expect(out.string).not_to include("other", "absent")
    expect(fake.commands).to be_empty

    2.times { expect(install.call(["--no-update"])).to eq(0) }
    expect(fake.commands.map { |cmd| cmd[2] }).to eq(%w[bundle unpin reinstall pin bundle])
    expect(File.readlink(File.join(@root, "var/homebrew/pinned_casks/editor"))).to end_with("/editor/2.0")
  end

  it "plans a downgrade when a linked app updated outside its pinned receipt" do
    write("Brewfile", %(cask "grantbirki/tap/editor"\n))
    write_cask("editor", "1.0")
    receipt(@root, :cask, "editor", body: cask_receipt("grantbirki/tap", "1.0"))
    pin(@root, :cask, "editor", "1.0")
    app = File.join(@root, "Caskroom/editor/1.0/Editor.app")
    File.symlink(File.join(@root, "Editor.app"), app)
    read_version = ["/usr/bin/plutil", "-extract", "CFBundleShortVersionString", "raw", "-o", "-", File.join(app, "Contents/Info.plist")]
    fake = runner(prefix: @root, extra_captures: { read_version => "2.0\n" })
    out = StringIO.new

    expect(described_class.new(argv: ["--dry-run"], runner: fake, out: out, repo_root: @root).run).to eq(0)
    expect(out.string).to include("[APP 2.0] [DOWNGRADE]", "brew reinstall --cask grantbirki/tap/editor")
    expect(fake.commands).to be_empty
  end

  it "flags privileged Docker downgrades even when only the build number changed" do
    write("Brewfile", %(cask "grantbirki/tap/docker-desktop"\n))
    write_cask("docker-desktop", "1.0,9")
    receipt(@root, :cask, "docker-desktop", body: cask_receipt("grantbirki/tap", "1.0,10"))
    fake = runner(prefix: @root)
    out = StringIO.new

    expect(described_class.new(argv: ["--dry-run"], runner: fake, out: out, repo_root: @root).run).to eq(0)
    expect(out.string).to include("[PRIVILEGED] [DOWNGRADE]", "brew reinstall --cask grantbirki/tap/docker-desktop")
    expect(fake.commands).to be_empty
  end

  it "restores the pin if a reinstall fails and detects a successful command that left the old version" do
    write("Brewfile", %(brew "grantbirki/tap/bash"\n))
    write_formula("bash", "5.1")
    receipt(@root, :brew, "bash", version: "5.0", body: formula_receipt("grantbirki/tap", "5.0"))
    pin(@root, :brew, "bash", "5.0")
    reinstall = [described_class::HOMEBREW_ENV, "brew", "reinstall", "--formula", "grantbirki/tap/bash"]
    [[reinstall], []].each do |failures|
      fake = runner(prefix: @root, failures: failures)
      err = StringIO.new
      status = described_class.new(argv: ["--no-update"], runner: fake, out: StringIO.new, err: err, repo_root: @root).run
      expect(status).to eq(1)
      expect(err.string).to include(failures.empty? ? "pinned at 5.1" : "command failed")
      expect(fake.commands.map { |cmd| cmd[2] }).to eq(%w[bundle unpin reinstall pin])
      expect(File.readlink(File.join(@root, "var/homebrew/pinned/bash"))).to end_with("/bash/5.0")
    end
  end

  it "stops before unpinning another tap's package and honors --no-repoint during Bundle" do
    write("Brewfile", %(cask "grantbirki/tap/editor"\n))
    write_cask("editor", "2.0")
    receipt(@root, :cask, "editor", body: cask_receipt("homebrew/cask", "1.0"))
    pin(@root, :cask, "editor", "1.0")
    fake = runner(prefix: @root)
    err = StringIO.new
    expect(described_class.new(argv: [], runner: fake, out: StringIO.new, err: err, repo_root: @root).run).to eq(1)
    expect(err.string).to include("pinned to another tap")
    expect(fake.commands).to be_empty
    expect(described_class.new(argv: %w[--no-update --no-repoint], runner: fake, out: StringIO.new, repo_root: @root).run).to eq(0)
    expect(fake.commands.fetch(0).first.fetch("HOMEBREW_BUNDLE_CASK_SKIP").split).to include("editor")
    expect(fake.commands.map { |cmd| cmd[2] }).to eq(["bundle"])
  end

  it "fails if Bundle silently skips a required package" do
    write("Brewfile", %(brew "grantbirki/tap/example"\n))
    write_formula("example", "1.0")
    err = StringIO.new
    fake = runner(prefix: @root)
    expect(described_class.new(argv: [], runner: fake, out: StringIO.new, err: err, repo_root: @root).run).to eq(1)
    expect(err.string).to include("found missing")
  end

  it "uses the platform pin for conditional casks" do
    write("Brewfile", %(cask "grantbirki/tap/example"\n))
    write_cask("example", "5.0")
    platforms = %w[catalina_or_older big_sur monterey_ventura sonoma sequoia_or_newer]
    @packages["casks"]["example"]["platform_versions"] = platforms.zip(%w[1.0 2.0 3.0 4.0 5.0]).to_h
    [10, 11, 13, 14, 15].each.with_index(1) do |version, number|
      stub_const("MacOS", Struct.new(:version).new(version))
      out = StringIO.new
      expect(described_class.new(argv: ["--dry-run"], runner: runner(prefix: @root), out: out, repo_root: @root).run).to eq(0)
      expect(out.string).to include("not installed -> grantbirki/tap #{number}.0")
    end
  end

  it "rejects unknown options and missing prerequisites" do
    expect do
      described_class.new(argv: ["--wat"], out: StringIO.new, err: StringIO.new, repo_root: @root).run
    end.to raise_error(SystemExit)

    stderr = StringIO.new
    status = described_class.new(
      argv: [],
      runner: FakeRunner.new(available: false),
      out: StringIO.new,
      err: stderr,
      repo_root: @root
    ).run
    expect(status).to eq(1)
    expect(stderr.string).to include("Homebrew is not installed")

    status = described_class.new(
      argv: [],
      runner: FakeRunner.new,
      out: StringIO.new,
      err: stderr,
      repo_root: @root
    ).run
    expect(status).to eq(1)
    expect(stderr.string).to include("Brewfile not found")
  end

  it "dry-runs bundle before repoints and reports versions, downgrades, privilege, and missing entries" do
    brewfile
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "bash", version: "5.3.15", body: formula_receipt("homebrew/core", "5.3.15"))
    receipt(prefix, :cask, "alacritty", body: cask_receipt("grantbirki/tap", "0.17.0"))
    receipt(prefix, :cask, "santa", body: cask_receipt("homebrew/cask", "2026.5"))
    stdout = StringIO.new
    fake = runner(prefix: prefix)

    status = described_class.new(
      argv: ["--dry-run"],
      runner: fake,
      out: stdout,
      err: StringIO.new,
      repo_root: @root
    ).run

    expect(status).to eq(0)
    expect(fake.commands).to eq([])
    expect(stdout.string).to include("would run: HOMEBREW_UPDATE_TO_TAG=1 brew update")
    expect(stdout.string).to include("would run: brew tap grantbirki/tap")
    expect(stdout.string).to include("brew bash: homebrew/core 5.3.15 -> grantbirki/tap 5.3.9 [DOWNGRADE]")
    expect(stdout.string).to include("cask alacritty: grantbirki/tap 0.17.0 -> grantbirki/tap 0.17.0")
    expect(stdout.string).to include("brew missing: not installed -> grantbirki/tap 1.0.0")
    expect(stdout.string).to include(
      "cask santa: homebrew/cask 2026.5 -> grantbirki/tap 2026.4 [PRIVILEGED] [DOWNGRADE]"
    )
    bundle = "would run: brew bundle install --file=#{File.join(@root, "Brewfile")}"
    reinstall = "would run: brew reinstall --formula grantbirki/tap/bash"
    expect(stdout.string.index(bundle)).to be < stdout.string.index(reinstall)
    expect(stdout.string).to include("Repoint summary: 1 tap-managed, 2 wrong-tap, 1 missing")
  end

  it "fails closed on an unknown receipt before any Homebrew mutation" do
    brewfile
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "bash", body: { "source" => {} })
    stderr = StringIO.new
    fake = runner(prefix: prefix)

    status = described_class.new(argv: [], runner: fake, out: StringIO.new, err: stderr, repo_root: @root).run

    expect(status).to eq(1)
    expect(fake.commands).to eq([])
    expect(stderr.string).to include("Refusing to change Homebrew state", "receipt source.tap is missing")
  end

  it "skips receipt inspection and repointing for Apple Silicon-only casks on Intel" do
    write("Brewfile", %(cask "grantbirki/tap/blender", trusted: true\n))
    write_cask("blender", "5.3.0")
    write("Casks/blender.rb", <<~RUBY)
      cask "blender" do
        version "5.3.0"
        depends_on arch: :arm64
      end
    RUBY
    prefix = File.join(@root, "prefix")
    receipt(prefix, :cask, "blender", body: cask_receipt("homebrew/cask", "4.5.17"))
    allow(RbConfig::CONFIG).to receive(:[]).and_call_original
    allow(RbConfig::CONFIG).to receive(:[]).with("host_cpu").and_return("x86_64", "arm64")

    intel_out = StringIO.new
    arm_out = StringIO.new
    [intel_out, arm_out].each do |out|
      installer = described_class.new(argv: ["--dry-run"], runner: runner(prefix: prefix), out: out, repo_root: @root)
      expect(installer.run).to eq(0)
    end

    expect(intel_out.string).not_to include("blender")
    expect(arm_out.string).to include("would run: brew reinstall --cask grantbirki/tap/blender")
  end

  it "skips receipt inspection when there are no tap-qualified entries" do
    write("Brewfile", %(brew "gh"\ncask "visual-studio-code"\n))
    stdout = StringIO.new
    fake = runner(prefix: File.join(@root, "prefix"))

    status = described_class.new(
      argv: ["--dry-run", "--no-update"],
      runner: fake,
      out: stdout,
      err: StringIO.new,
      repo_root: @root
    ).run

    expect(status).to eq(0)
    expect(stdout.string).to include(
      "No grantbirki/tap Brewfile entries to inspect",
      "No grantbirki/tap Brewfile entries to repoint"
    )
    expect(fake.commands).to eq([])
  end

  it "bundles before repointing wrong-tap formulae and casks and validates final receipts" do
    brewfile
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "missing", body: formula_receipt("grantbirki/tap", "1.0.0"))
    bash_receipt = receipt(
      prefix,
      :brew,
      "bash",
      version: "5.3.15",
      body: formula_receipt("homebrew/core", "5.3.15")
    )
    receipt(prefix, :cask, "alacritty", body: cask_receipt("homebrew/cask", "0.16.1"))
    receipt(prefix, :cask, "santa", body: cask_receipt("grantbirki/tap", "2026.4"))
    stdout = StringIO.new
    fake = runner(prefix: prefix)
    original_run = fake.method(:run)
    install_bash = proc do
      FileUtils.rm_f(bash_receipt)
      receipt(prefix, :brew, "bash", version: "5.3.9", body: formula_receipt("grantbirki/tap", "5.3.9"))
    end
    install_alacritty = proc do
      receipt(prefix, :cask, "alacritty", body: cask_receipt("grantbirki/tap", "0.17.0"))
    end

    fake.define_singleton_method(:run) do |*cmd|
      result = original_run.call(*cmd)
      case cmd
      when [HomebrewTap::Installer::HOMEBREW_ENV, "brew", "reinstall", "--formula", "grantbirki/tap/bash"]
        install_bash.call
      when [HomebrewTap::Installer::HOMEBREW_ENV, "brew", "reinstall", "--cask", "grantbirki/tap/alacritty"]
        install_alacritty.call
      end
      result
    end

    status = described_class.new(argv: [], runner: fake, out: stdout, err: StringIO.new, repo_root: @root).run

    expect(status).to eq(0)
    bundle = [
      HomebrewTap::Installer::HOMEBREW_ENV,
      "brew", "bundle", "install", "--file=#{File.join(@root, "Brewfile")}", "--no-upgrade"
    ]
    formula_reinstall = [
      HomebrewTap::Installer::HOMEBREW_ENV,
      "brew", "reinstall", "--formula", "grantbirki/tap/bash"
    ]
    cask_reinstall = [
      HomebrewTap::Installer::HOMEBREW_ENV,
      "brew", "reinstall", "--cask", "grantbirki/tap/alacritty"
    ]
    update = [HomebrewTap::Installer::UPDATE_ENV, "brew", "update"]
    expect(fake.commands).to include(update, bundle, formula_reinstall, cask_reinstall)
    expect(fake.commands.index(bundle)).to be < fake.commands.index(formula_reinstall)
    expect(stdout.string).to include("Repoint summary: 4 tap-managed")
  end

  it "fails final validation when reinstall does not change the receipt source" do
    write("Brewfile", %(brew "grantbirki/tap/bash"\n))
    write_formula("bash", "5.3.9")
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "bash", version: "5.3.15", body: formula_receipt("homebrew/core", "5.3.15"))
    stderr = StringIO.new
    fake = runner(prefix: prefix)

    status = described_class.new(argv: ["--no-update"], runner: fake, out: StringIO.new, err: stderr, repo_root: @root).run

    expect(status).to eq(1)
    expect(stderr.string).to include("Repoint validation failed", "brew bash is still sourced from homebrew/core 5.3.15")
  end

  it "refreshes the final summary after Brewfile installation" do
    write("Brewfile", <<~BREWFILE)
      tap "grantbirki/tap"
      brew "grantbirki/tap/bash"
      brew "grantbirki/tap/vector"
    BREWFILE
    write_formula("bash", "5.3.9")
    write_formula("vector", "0.56.0")
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "bash", version: "5.3.9", body: formula_receipt("grantbirki/tap", "5.3.9"))
    stdout = StringIO.new
    fake = runner(prefix: prefix)
    bundle_command = [
      HomebrewTap::Installer::HOMEBREW_ENV,
      "brew", "bundle", "install", "--file=#{File.join(@root, "Brewfile")}", "--no-upgrade"
    ]
    original_run = fake.method(:run)
    install_vector = proc do
      receipt(prefix, :brew, "vector", version: "0.56.0", body: formula_receipt("grantbirki/tap", "0.56.0"))
    end

    fake.define_singleton_method(:run) do |*cmd|
      result = original_run.call(*cmd)
      install_vector.call if cmd == bundle_command
      result
    end

    status = described_class.new(argv: [], runner: fake, out: stdout, err: StringIO.new, repo_root: @root).run

    expect(status).to eq(0)
    expect(stdout.string).to include("brew vector: not installed -> grantbirki/tap 0.56.0")
    expect(stdout.string).to include("Repoint summary: 2 tap-managed")
    expect(stdout.string).not_to include("1 missing")
  end

  it "taps the current checkout when the tap is missing" do
    write("Brewfile", %(tap "grantbirki/tap"\n))
    fake = runner(
      prefix: File.join(@root, "prefix"),
      extra_captures: { ["brew", "--repo", "grantbirki/tap"] => ["", @root] }
    )

    status = described_class.new(argv: ["--no-update"], runner: fake, out: StringIO.new, err: StringIO.new, repo_root: @root).run

    expect(status).to eq(0)
    expect(fake.commands).to include(
      [HomebrewTap::Installer::HOMEBREW_ENV, "brew", "tap", "grantbirki/tap", @root]
    )
  end

  it "does not treat a conventional missing tap path as installed" do
    write("Brewfile", %(tap "grantbirki/tap"\n))
    missing_tap_path = File.join(@root, "missing", "homebrew-tap")
    fake = runner(
      prefix: File.join(@root, "prefix"),
      extra_captures: { ["brew", "--repo", "grantbirki/tap"] => [missing_tap_path, @root] }
    )

    status = described_class.new(argv: ["--no-update"], runner: fake, out: StringIO.new, err: StringIO.new, repo_root: @root).run

    expect(status).to eq(0)
    expect(fake.commands).to include(
      [HomebrewTap::Installer::HOMEBREW_ENV, "brew", "tap", "grantbirki/tap", @root]
    )
  end

  it "can skip update and repointing" do
    write("Brewfile", %(brew "grantbirki/tap/bash"\n))
    write_formula("bash", "5.3.9")
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "bash", version: "latest", body: formula_receipt("homebrew/core", "latest"))
    stdout = StringIO.new
    fake = runner(prefix: prefix)

    status = described_class.new(
      argv: ["--no-update", "--no-repoint"],
      runner: fake,
      out: stdout,
      err: StringIO.new,
      repo_root: @root
    ).run

    expect(status).to eq(0)
    expect(fake.commands).not_to include([HomebrewTap::Installer::UPDATE_ENV, "brew", "update"])
    expect(fake.commands).not_to include(
      [HomebrewTap::Installer::HOMEBREW_ENV, "brew", "reinstall", "--formula", "grantbirki/tap/bash"]
    )
    expect(stdout.string).to include("Skipping brew update", "Skipping repoint for grantbirki/tap/bash")
  end

  it "falls back to tapping by name when path tapping fails and reports command failures" do
    write("Brewfile", %(tap "grantbirki/tap"\n))
    path_tap = [HomebrewTap::Installer::HOMEBREW_ENV, "brew", "tap", "grantbirki/tap", @root]
    name_tap = [HomebrewTap::Installer::HOMEBREW_ENV, "brew", "tap", "grantbirki/tap"]
    fake = runner(
      prefix: File.join(@root, "prefix"),
      extra_captures: { ["brew", "--repo", "grantbirki/tap"] => ["", @root] },
      failures: [path_tap]
    )

    status = described_class.new(argv: [], runner: fake, out: StringIO.new, err: StringIO.new, repo_root: @root).run

    expect(status).to eq(0)
    expect(fake.commands).to include(path_tap, name_tap)

    stderr = StringIO.new
    update = [HomebrewTap::Installer::UPDATE_ENV, "brew", "update"]
    failing = runner(prefix: File.join(@root, "prefix"), failures: [update])
    status = described_class.new(argv: [], runner: failing, out: StringIO.new, err: stderr, repo_root: @root).run
    expect(status).to eq(1)
    expect(stderr.string).to include("command failed")
  end

  it "requires Homebrew 6 or newer even when update is skipped" do
    write("Brewfile", %(tap "grantbirki/tap"\n))
    stderr = StringIO.new
    fake = runner(prefix: File.join(@root, "prefix"), brew_version: "Homebrew 5.1.0")

    status = described_class.new(argv: ["--no-update"], runner: fake, out: StringIO.new, err: stderr, repo_root: @root).run

    expect(status).to eq(1)
    expect(fake.commands).to eq([])
    expect(stderr.string).to include("Homebrew 6 or newer is required; found Homebrew 5.1.0")

    unknown = runner(prefix: File.join(@root, "prefix"), brew_version: "")
    status = described_class.new(argv: ["--no-update"], runner: unknown, out: StringIO.new, err: stderr, repo_root: @root).run
    expect(status).to eq(1)
    expect(stderr.string).to include("found an unknown version")
  end

  it "rejects Brewfile packages without a provenance record" do
    write("Brewfile", %(brew "grantbirki/tap/missing"\n))
    stderr = StringIO.new
    fake = runner(prefix: @root)

    expect(described_class.new(argv: [], runner: fake, out: StringIO.new, err: stderr, repo_root: @root).run).to eq(1)
    expect(stderr.string).to include("Missing provenance")
    expect(fake.commands).to be_empty
  end

  it "includes formula revisions in reported target versions" do
    write("Brewfile", %(brew "grantbirki/tap/rustup"\n))
    write_formula("rustup", "1.29.0_1")
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "rustup", version: "1.29.0_1", body: formula_receipt("grantbirki/tap", "1.29.0_1"))
    stdout = StringIO.new

    status = described_class.new(
      argv: ["--dry-run", "--no-update"],
      runner: runner(prefix: prefix),
      out: stdout,
      err: StringIO.new,
      repo_root: @root
    ).run

    expect(status).to eq(0)
    expect(stdout.string).to include("grantbirki/tap 1.29.0_1 -> grantbirki/tap 1.29.0_1")
  end

  it "preserves numeric dash suffixes from provenance" do
    write("Brewfile", %(brew "grantbirki/tap/imagemagick"\n))
    write_formula("imagemagick", "7.1.2-29")
    prefix = File.join(@root, "prefix")
    receipt(prefix, :brew, "imagemagick", version: "7.1.2-29", body: formula_receipt("grantbirki/tap", "7.1.2-29"))
    stdout = StringIO.new

    status = described_class.new(
      argv: ["--dry-run", "--no-update"],
      runner: runner(prefix: prefix),
      out: stdout,
      err: StringIO.new,
      repo_root: @root
    ).run

    expect(status).to eq(0)
    expect(stdout.string).to include("grantbirki/tap 7.1.2-29 -> grantbirki/tap 7.1.2-29")
  end
end
