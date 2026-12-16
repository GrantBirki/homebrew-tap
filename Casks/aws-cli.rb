cask "aws-cli" do
  version "2.43.5"
  sha256 "8ed49f83b64b8de794aac3bf4d4c6220ce5942f6ab658348ac8e901a50f27730"

  url "https://awscli.amazonaws.com/AWSCLIV2-#{version}.pkg"
  name "AWS Command Line Interface"
  desc "Manage Amazon Web Services from the command line"
  homepage "https://aws.amazon.com/cli/"

  livecheck do
    url "https://github.com/aws/aws-cli.git"
    regex(/^(2\.\d+\.\d+)$/i)
    strategy :git
  end

  depends_on macos: :big_sur

  pkg "AWSCLIV2-#{version}.pkg"

  # The installer creates these links outside the package receipt.
  uninstall_preflight_steps do
    remove ["/usr/local/bin/aws", "/usr/local/bin/aws_completer"],
           symlink_target_contains: "/usr/local/aws-cli/",
           sudo:                    true
  end

  uninstall pkgutil: "com.amazon.aws.cli2",
            delete:  [
              "/usr/local/aws-cli/.install-metadata",
              "/usr/local/aws-cli/awscli/data/install.json",
            ]
end
