hlib: hself: hsuper: {
  megaparsec = hsuper.callHackage "megaparsec" "9.7.0" { };
  text-rope = hsuper.callHackage "text-rope" "0.3" { };
  # chronos 1.1.7 requires text >=2.1.2 && <2.2, jailbreak to allow newer text versions
  chronos = hlib.doJailbreak hsuper.chronos;
  # graphviz has a flaky property test ("Ensure augmentation is valid" fails intermittently)
  graphviz = hlib.dontCheck hsuper.graphviz;
  jl4-websessions = hlib.doJailbreak (hself.callCabal2nix "jl4-websessions" ../../jl4-websessions { });
  # CI runs the jl4-core test suite. LedgerSpec looks for jl4/examples/explore/brief above the
  # working directory, which is not in this package's Nix source, so under Nix it fails.
  jl4-core = hlib.dontCheck (hlib.doJailbreak (hself.callCabal2nix "jl4-core" ../../jl4-core { }));
  jl4-query-plan = hlib.doJailbreak (hself.callCabal2nix "jl4-query-plan" ../../jl4-query-plan { });
  # CI runs the jl4-lsp test suite. Several of its specs walk ../jl4/examples, which is not in
  # this package's Nix source, so under Nix they find no files and fail.
  jl4-lsp = hlib.dontCheck (hlib.doJailbreak (hself.callCabal2nix "jl4-lsp" ../../jl4-lsp { }));
  # The package of the `l4` program, which is the language server too (`l4 lsp`). Its test
  # suites run `l4` over the repository's example files, so, as for the packages above, they are
  # not run under Nix.
  jl4 = hlib.dontCheck (hlib.doJailbreak (hself.callCabal2nix "jl4" ../../jl4 { }));
  # `jl4`'s l4-cli-test runs it (build-tool-depends), so its expression asks for it by name,
  # though without the tests nothing builds it.
  jl4-repl = hlib.dontCheck (hlib.doJailbreak (hself.callCabal2nix "jl4-repl" ../../jl4-repl { }));
}
