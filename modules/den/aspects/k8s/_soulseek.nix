# _soulseek — what slskd (in k8s/downloads.nix) and k8s/soularr.nix share: the data's owner, the API port and the download paths.
let
  media = import ../services/_media.nix;
in rec {
  uid = 933;
  port = 5030;
  root = "${media.root}/soulseek";
  downloads = "${root}/downloads";
  incomplete = "${root}/incomplete";
}
