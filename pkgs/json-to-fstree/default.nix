{
  fetchurl,
  writeFennel,
  fennel,
  fennelrepl,
  runCommand,
  lua,
  anoia,
  linotify,
  lualinux,
  fetch-freebsd,
  openssl,
  rxi-json,
  stdenv,
}:
let
  name = "json-to-fstree";
in
stdenv.mkDerivation {
  inherit name;
  src = ./.;

  buildInputs = [
    fetch-freebsd
    rxi-json
    openssl
    lua
  ];
  nativeBuildInputs = [ fennelrepl ];

  buildPhase = ''
    fennelrepl --test ./json-to-fstree.fnl
  '';
  installPhase = ''
    mkdir -p $out/bin
    cp -p ${
      writeFennel name {
        packages = [
          fetch-freebsd
          rxi-json
          anoia
          lualinux
          linotify
        ];
        macros = [ anoia.dev ];
        mainFunction = "run";
      } ./${name}.fnl
    } $out/bin/${name}
  '';
}
