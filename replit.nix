{ pkgs }: {
  deps = [
    pkgs.jdk21_headless
    pkgs.nodejs_20
    pkgs.curl
  ];
}
