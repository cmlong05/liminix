{
  stdenv,
  nix,
  cpio,
  openssh,
  pv,
}:
stdenv.mkDerivation {
  name = "min-copy-closure";
  buildInputs = [ ];
  propagatedBuildInputs = [
    cpio
    openssh
    nix
    pv
  ];
  src = ./.;
  installPhase = ''
    mkdir -p $out/bin
    for i in min-copy-closure liminix-rebuild; do
      echo $i
      cp ''${i}.sh $out/bin/$i
    done
    substitute $out/bin/min-copy-closure $out/bin/min-copy-closure.tmp \
      --subst-var-by pv ${pv}/bin/pv
    mv $out/bin/min-copy-closure.tmp $out/bin/min-copy-closure
    chmod +x $out/bin/min-copy-closure
  '';
}
