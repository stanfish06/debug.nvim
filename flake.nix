{
  description = "dbg.nvim development shell: compilers, debug adapters and test tools";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      devShells = forAll (pkgs: {
        default = pkgs.mkShell {
          # -O0 debug builds; fortify needs optimization and warns on every file
          hardeningDisable = [ "fortify" ];
          packages = [
            pkgs.gcc
            pkgs.gnumake
            pkgs.lldb
            (pkgs.python3.withPackages (ps: [ ps.debugpy ]))
            pkgs.tmux
          ]
          # gdb does not build on darwin; lldb-dap covers C there
          ++ pkgs.lib.optionals pkgs.stdenv.isLinux [ pkgs.gdb ];
        };
      });
    };
}
