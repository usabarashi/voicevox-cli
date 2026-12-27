{
  description = "VOICEVOX CLI";

  nixConfig = {
    extra-substituters = [
      "https://voicevox-cli.cachix.org"
      "https://nix-community.cachix.org"
    ];

    extra-trusted-public-keys = [
      "voicevox-cli.cachix.org-1:mgBVkErTVM4g1h08Bz86D73qhB4Jew/+JQ4iCjaPzj0="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    crane.url = "github:ipetkov/crane";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      fenix,
      crane,
    }:
    let
      systems = [ "aarch64-darwin" ];
    in
    flake-utils.lib.eachSystem systems (
      system:
      let
        # crates.io's data-access policy rejects crate downloads sent with curl's
        # default User-Agent (HTTP 403). crane's internal crane-utils is built via
        # `rustPlatform.buildRustPackage`, whose scope-local `importCargoLock`
        # fetches https://crates.io/api/v1/.../download without a User-Agent,
        # breaking the build closure. `buildRustPackage` uses the `importCargoLock`
        # defined inside the `rustPlatform` scope (see makeRustPlatform), not the
        # top-level one, so rebuild it there with a `fetchurl` that sends an
        # identifying User-Agent. crates.io then serves the 302 to static.crates.io.
        cratesIoUserAgentOverlay = _final: prev: {
          rustPlatform = prev.rustPlatform.overrideScope (
            _rpFinal: _rpPrev: {
              importCargoLock =
                prev.buildPackages.callPackage "${nixpkgs}/pkgs/build-support/rust/import-cargo-lock.nix"
                  {
                    inherit (prev.rustPlatform) cargo;
                    fetchurl =
                      args:
                      prev.fetchurl (
                        args
                        // {
                          curlOptsList = (args.curlOptsList or [ ]) ++ [
                            "--user-agent"
                            "voicevox-cli (https://github.com/usabarashi/voicevox-cli)"
                          ];
                        }
                      );
                  };
            }
          );
        };

        pkgs = import nixpkgs {
          inherit system;
          overlays = [ cratesIoUserAgentOverlay ];
        };
        lib = pkgs.lib;
        cargoToml = builtins.fromTOML (builtins.readFile ./Cargo.toml);
        version = cargoToml.package.version;
        rustChannel = (builtins.fromTOML (builtins.readFile ./rust-toolchain.toml)).toolchain.channel;

        rustToolchain = fenix.packages.${system}.toolchainOf {
          channel = rustChannel;
          sha256 = "sha256-W3A3rtdDaQW5yOvFr5JVTfngRUCKKUqPCPIW/3aH0nM=";
        };

        buildToolchain = fenix.packages.${system}.combine [
          rustToolchain.rustc
          rustToolchain.cargo
          rustToolchain.rustfmt
          rustToolchain.clippy
        ];

        craneLib = (crane.mkLib pkgs).overrideToolchain buildToolchain;

        src = lib.cleanSourceWith {
          src = craneLib.cleanCargoSource ./.;
          filter =
            path: type:
            let
              baseName = baseNameOf path;
            in
            !(
              (type == "directory" && lib.hasSuffix "-extract" baseName)
              || (type == "regular" && lib.hasSuffix ".tar.gz" baseName)
            );
        };

        # Vendor cargo dependencies (git deps fetched at eval time)
        cargoVendorDir = craneLib.vendorCargoDeps {
          inherit src;
          overrideVendorGitCheckout =
            ps: drv:
            # VOICEVOX/ort is a workspace with excluded members (backends,
            # examples, tests) whose Cargo.toml files confuse crane's
            # package discovery. Vendor the two needed crates manually.
            if lib.any (p: p.name == "ort") ps then
              let
                pkg = name: (lib.findFirst (p: p.name == name) null ps);
                dir = p: "${p.name}-${p.version}";
                ortPkg = pkg "ort";
                sysPkg = pkg "ort-sys";
              in
              assert ortPkg != null && sysPkg != null;
              drv.overrideAttrs {
                installPhase =
                  let
                    ort = dir ortPkg;
                    sys = dir sysPkg;
                  in
                  ''
                    mkdir -p $out

                    # Root crate (copy without workspace members)
                    cp -r . $out/${ort}
                    rm -rf $out/${ort}/{ort-sys,backends,examples,tests}
                    echo '{"files":{}}' > $out/${ort}/.cargo-checksum.json

                    cp -r ort-sys $out/${sys}
                    echo '{"files":{}}' > $out/${sys}/.cargo-checksum.json
                  '';
              }
            else
              drv;
        };

        # Shared build arguments for all crane derivations
        commonArgs = {
          inherit src cargoVendorDir version;
          pname = "voicevox-cli";
          strictDeps = true;
          doCheck = false;
          cargoExtraArgs = "--locked --all-features";

          CARGO_NET_OFFLINE = true;
          # No ORT_LIB_LOCATION: ort-sys/disable-linking skips library paths.

          preConfigure = ''
            export HOME=$PWD/build-home
            mkdir -p $HOME
          '';

          preBuild = ''
            export GIT_SSL_CAINFO="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
            export SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
          '';

          nativeBuildInputs = with pkgs; [
            pkg-config
            cmake
            gnumake
            autoconf
            automake
            libtool
            git
            cacert
          ];
        };

        # Build only cargo dependencies (shared by build, clippy, tests)
        cargoArtifacts = craneLib.buildDepsOnly commonArgs;

        voicevoxDownloader = pkgs.fetchurl {
          url = "https://github.com/VOICEVOX/voicevox_core/releases/download/0.17.0/download-osx-arm64";
          hash = "sha256-yvD5OBpt5K3USnDBwbLlSC1VM0gXPREOU7SUCUXUvZs=";
        };

        voicevoxResources = pkgs.stdenv.mkDerivation {
          name = "voicevox-resources";

          dontUnpack = true;

          installPhase = ''
            mkdir -p $out/bin
            cp ${voicevoxDownloader} $out/bin/voicevox-download
            chmod +x $out/bin/voicevox-download
          '';
        };

        packageMeta = {
          description = "VOICEVOX CLI for Apple Silicon - Dynamic voice detection system";
          homepage = "https://github.com/usabarashi/voicevox-cli";
          license = with lib.licenses; [
            mit
            asl20
          ];
          platforms = systems;
        };

        voicevoxCli = craneLib.buildPackage (
          commonArgs
          // {
            inherit cargoArtifacts;

            postInstall = ''
              cp ${voicevoxResources}/bin/voicevox-download $out/bin/
              install -m755 ${./scripts/voicevox-setup.sh} $out/bin/voicevox-setup
              install -m644 ${./VOICEVOX.md} $out/bin/VOICEVOX.md
            '';

            meta = packageMeta;
          }
        );

        voicevoxResetWrapper = pkgs.writeShellScriptBin "voicevox-reset" (
          builtins.readFile ./scripts/voicevox-reset.sh
        );

        mkApp = program: {
          type = "app";
          inherit program;
        };
        appBins = [
          "voicevox-say"
          "voicevox-daemon"
          "voicevox-mcp-server"
        ];
        appAttrs = lib.genAttrs appBins (bin: mkApp "${voicevoxCli}/bin/${bin}");

      in
      {
        packages = rec {
          default = voicevoxCli;
          voicevox-cli = default;
          voicevox-say = default;
          inherit voicevoxResources;
        };

        checks = {
          formatting = craneLib.cargoFmt {
            inherit src;
          };

          unique-helpers =
            pkgs.runCommand "check-unique-helpers"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  gnugrep
                ];
                src = ./.;
              }
              ''
                cd $src
                bash scripts/check-unique-helpers.sh
                touch $out
              '';

          ci-path-filters =
            pkgs.runCommand "check-ci-path-filters"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  gnugrep
                  gawk
                  gnused
                ];
                src = ./.;
              }
              ''
                cd $src
                bash scripts/check-ci-path-filters.sh
                touch $out
              '';

          rust-version =
            pkgs.runCommand "check-rust-version"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  gnused
                  gnugrep
                  gawk
                ];
                src = ./.;
              }
              ''
                cd $src
                bash scripts/check-rust-version.sh
                touch $out
              '';

          scripts =
            pkgs.runCommand "check-scripts"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  gnused
                  gnugrep
                ];
                src = lib.cleanSourceWith {
                  src = ./.;
                  filter =
                    path: type:
                    let
                      baseName = baseNameOf path;
                    in
                    (type == "directory" && baseName == "scripts")
                    || (type == "regular" && lib.hasSuffix ".sh" baseName);
                };
              }
              ''
                test -f $src/scripts/voicevox-setup.sh || (echo "Missing voicevox-setup.sh" && exit 1)

                for script in $src/scripts/*.sh; do
                  if [ -f "$script" ]; then
                    echo "Validating: $(basename "$script")"
                    if grep -q '@@.*@@' "$script"; then
                      sed 's/@@[^@]*@@/placeholder/g' "$script" | bash -n
                    else
                      bash -n "$script"
                    fi
                  fi
                done
                touch $out
              '';

          build = voicevoxCli;

          clippy = craneLib.cargoClippy (
            commonArgs
            // {
              inherit cargoArtifacts;
              cargoClippyExtraArgs = "--all-targets -- -D warnings";
            }
          );

          tests = craneLib.cargoTest (
            commonArgs
            // {
              inherit cargoArtifacts;
              doCheck = true;
            }
          );
        };

        apps = appAttrs // {
          default = appAttrs.voicevox-say;
        };

        devShells.default = craneLib.devShell {
          checks = self.checks.${system};

          packages = with pkgs; [
            rustToolchain.rust-analyzer
            cargo-audit

            pkg-config
            cmake
            gcc

            voicevoxResetWrapper

            # Quint specification language + bundled TLC backend for modeling/quint
            quint
          ];

          shellHook = ''
            # Work around Nix Darwin cc-wrapper linker conflicts when host/build SDK env vars differ.
            unset DEVELOPER_DIR_FOR_BUILD
            unset SDKROOT_FOR_BUILD
            unset NIX_APPLE_SDK_VERSION_FOR_BUILD

            mkdir -p .project-home
            export CARGO_HOME="$PWD/.project-home/.cargo"

            echo "VOICEVOX CLI Development Environment (Apple Silicon)"
            echo "Available commands:"
            echo "  cargo build --bin voicevox-say     - Build client"
            echo "  cargo build --bin voicevox-daemon  - Build daemon"
            echo "  cargo run --bin voicevox-say       - Run client"
            echo "  nix build                          - Build with Nix"
            echo "  nix flake check                    - Run formatting/scripts/build/clippy/tests"
            echo "  nix run                            - Run voicevox-say directly"
            echo "  voicevox-reset                     - Reset daemon state (kill processes + remove socket)"
            echo "  cargo test                         - Also works in this shell (FOR_BUILD SDK vars sanitized)"
            echo "  cargo kani                         - Run Kani proofs (install: cargo install --locked kani-verifier && cargo kani setup)"
            echo "  bash modeling/quint/verify.sh      - Run Quint verification gate (TLC backend)"
            echo ""
            echo "Dynamic voice detection system - no hardcoded voice names"
          '';
        };

      }
    )
    // {
      overlays.default = final: _prev: {
        voicevox-cli = (self.packages.${final.system} or self.packages.aarch64-darwin).voicevox-cli;
        voicevox-say = final.voicevox-cli;
      };

      overlays.voicevox-cli = self.overlays.default;
    };
}
