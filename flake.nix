{
  description = "libcurl multi FFI bindings for LuaJIT built on luajit-libuv";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    lua-async.url = "github:mogenson/lua-async";
    luajit-libuv.url = "github:mogenson/luajit-libuv";
  };

  outputs =
    {
      self,
      nixpkgs,
      lua-async,
      luajit-libuv,
    }:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.luajit.pkgs.buildLuaPackage {
            pname = "luajit-libcurl";
            version = "0.1.0";
            src = self;
            dontBuild = true;
            propagatedBuildInputs = [
              luajit-libuv.packages.${system}.default
            ];
            installPhase = ''
              runHook preInstall
              install -Dm644 libcurl.lua $out/share/lua/${pkgs.luajit.luaversion}/libcurl.lua
              runHook postInstall
            '';
          };
        }
      );

      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          lua = pkgs.luajit.withPackages (p: [
            p.busted
            luajit-libuv.packages.${system}.default
            lua-async.packages.${system}.default
          ]);
          libPath = pkgs.lib.makeLibraryPath [
            pkgs.curl
            pkgs.libuv
          ];
        in
        {
          default = pkgs.mkShell {
            packages = [
              pkgs.curl
              pkgs.libuv
              lua
              pkgs.lua-language-server
            ];

            shellHook = ''
              export DYLD_LIBRARY_PATH="${libPath}''${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
              export LD_LIBRARY_PATH="$DYLD_LIBRARY_PATH"

              mkdir -p .direnv/lua-libs
              ln -sfn ${lua-async.packages.${system}.default}/share/lua/${pkgs.luajit.luaversion}/async.lua .direnv/lua-libs/async.lua
              ln -sfn ${luajit-libuv.packages.${system}.default}/share/lua/${pkgs.luajit.luaversion}/libuv.lua .direnv/lua-libs/libuv.lua
            '';
          };
        }
      );
    };
}
