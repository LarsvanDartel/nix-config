# _domjudge/lib — the judge's constants and the admin-API job script shared by the languages and contests jobs.
rec {
  api = "http://domjudge-domserver/api/v4";

  # Distinct, as each id is the judgedaemon's -n, pinning its runs to CPU <id>. The last cores, so their offline
  # siblings are the highest CPUs: Cilium logs no event from a CPU above an offline one.
  judgehostIds = [32 33 34 35];
  # CPU n + 36 is CPU n's hyperthread sibling (2 sockets x 18 cores x 2).
  judgehostSibling = id: id + 36;
  # The kubelet's reserved CPUs and every CPU but judgehostIds and their siblings; update together with judgehostIds.
  judgeCpus = "32-35";
  otherCpus = "0-31,36-67";
  # The base clock holds ±1.5% under any load where turbo varies ±8%;
  # languages.nix's time factors are fitted at this clock.
  judgeKHz = 2100000;

  # A script driving the domserver API as admin: `rootSql` runs as MariaDB root, then `text` with
  # $api and `dj` (curl failing on HTTP errors). Reads DJ_ADMIN_PASSWORD and MARIADB_ROOT_PASSWORD, writes in CACHE_DIRECTORY.
  mkApiJob = {
    lib,
    pkgs,
  }: {
    name,
    text,
    runtimeInputs ? [],
    rootSql ? null,
  }:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = with pkgs; [coreutils curl] ++ lib.optional (rootSql != null) mariadb.client ++ runtimeInputs;
      text = ''
        api=${api}
        ready=
        for _ in $(seq 120); do
          if [ "$(curl -s -o /dev/null -w '%{http_code}' "$api/info" || true)" = 200 ]; then
            ready=1
            break
          fi
          sleep 5
        done
        [ -n "$ready" ] || { echo "domserver API not up after 10 minutes" >&2; exit 1; }

        ${lib.optionalString (rootSql != null) ''
          mariadb --skip-ssl -h domjudge-db -uroot -p"$MARIADB_ROOT_PASSWORD" domjudge <<'SQL'
          ${rootSql}
          SQL
        ''}
        umask 077
        printf 'user = "admin:%s"\n' "$DJ_ADMIN_PASSWORD" >"$CACHE_DIRECTORY/curlrc"
        dj() { curl -sS --fail-with-body -K "$CACHE_DIRECTORY/curlrc" "$@"; }

        ${text}
      '';
    };
}
