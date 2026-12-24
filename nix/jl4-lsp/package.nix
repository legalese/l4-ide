{ haskell, ... }:
let
  hlib = haskell.lib.compose;
  hpkgs = haskell.packages.ghc910.override {
    overrides = import ./hs-overlay.nix hlib;
  };
  # The language server is `l4 lsp`: it is a command of the `l4` program, which
  # is in the package `jl4`. (The package `jl4-lsp` has libraries and no
  # executable.) This builds everything in `jl4`, so `bin/l4` is there beside
  # the package's other programs.
  # Don't use justStaticExecutables since Paths_jl4_core embeds data directory paths
  # that can transitively reference GHC. The closure will be larger but the build
  # will succeed. The service config already specifies --cwd for library files.
in
hpkgs.jl4
