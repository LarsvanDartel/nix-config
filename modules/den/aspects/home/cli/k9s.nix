# home.k9s — k9s with the stylix skin and plugins for Argo CD, CloudNativePG, stern and debug containers.
{...}: {
  den.aspects.home.k9s.homeManager = {
    lib,
    pkgs,
    ...
  }: let
    kubectl = lib.getExe pkgs.kubectl;
    cnpg = lib.getExe' pkgs.kubectl-cnpg "kubectl-cnpg";
    jq = lib.getExe pkgs.jq;
    # -+F -+X: the session's LESS=FRX would quit a short page at once, straight back into k9s.
    less = "${lib.getExe pkgs.less} -+F -+X -RK";
    column = lib.getExe' pkgs.util-linux "column";

    # Every plugin passes --context: switching context in k9s never rewrites the kubeconfig's current-context.
    script = {
      shortCut,
      description,
      scopes,
      run,
      dangerous ? false,
    }: {
      inherit shortCut description scopes dangerous;
      confirm = dangerous;
      background = false;
      command = "sh";
      args = ["-c" run];
    };
  in {
    cosmos.system.impermanence.persist.directories = [".local/share/k9s"];

    programs.k9s = {
      enable = true;

      settings.k9s = {
        skipLatestRevCheck = true;
        ui.logoless = true;
        logger = {
          tail = 500;
          buffer = 10000;
        };
      };

      aliases.pg = "postgresql.cnpg.io/v1/clusters";

      views."argoproj.io/v1alpha1/applications".columns = [
        "NAME"
        "SYNC STATUS"
        "HEALTH STATUS"
        "OP:.status.operationState.phase"
        "MESSAGE:.status.operationState.message"
        "REVISION:.status.sync.revision|W"
        "AGE:.metadata.creationTimestamp|T"
      ];

      plugins = {
        stern = {
          shortCut = "Ctrl-Y";
          description = "Logs (stern)";
          scopes = ["pods"];
          confirm = false;
          background = false;
          command = lib.getExe pkgs.stern;
          args = ["--tail" "50" "--context" "$CONTEXT" "-n" "$NAMESPACE" "$FILTER"];
        };

        debug = {
          shortCut = "Shift-D";
          description = "Debug container (netshoot)";
          scopes = ["containers"];
          dangerous = true;
          confirm = true;
          background = false;
          command = kubectl;
          args = [
            "debug"
            "-it"
            "--context"
            "$CONTEXT"
            "-n"
            "$NAMESPACE"
            "$POD"
            "--target=$NAME"
            "--image=nicolaka/netshoot:v0.15"
            "--profile=sysadmin"
          ];
        };

        argocd-drift = script {
          shortCut = "Shift-D";
          description = "Argo drift";
          scopes = ["applications"];
          run = ''
            a=$(${kubectl} --context "$CONTEXT" -n "$NAMESPACE" get application "$NAME" -o json) || exit 1
            {
              echo "$a" | ${jq} -r '"sync: \(.status.sync.status // "-")   health: \(.status.health.status // "-")   \(.status.health.message // "")"'
              echo
              echo "$a" | ${jq} -r '.status.resources[]? | select(.status != "Synced") | "\(.kind)/\(.name)\t\(.status)\t\(.health.status // "-")"' | ${column} -t
            } | ${less}
          '';
        };

        argocd-why = script {
          shortCut = "Shift-G";
          description = "Argo conditions and last sync";
          scopes = ["applications"];
          run = ''
            ${kubectl} --context "$CONTEXT" -n "$NAMESPACE" get application "$NAME" -o json |
              ${jq} -r '"== health ==", "status: \(.status.health.status // "-")", "message: \(.status.health.message // "-")", "", "== conditions ==", (if (.status.conditions | length) > 0 then (.status.conditions[] | "\(.type): \(.message)") else "(none)" end), "", "== last operation ==", "phase: \(.status.operationState.phase // "-")", "message: \(.status.operationState.message // "-")", "revision: \(.status.sync.revision // "-")"' |
              ${less}
          '';
        };

        argocd-refresh = {
          shortCut = "Shift-R";
          description = "Argo refresh";
          scopes = ["applications"];
          confirm = false;
          background = true;
          command = kubectl;
          args = ["--context" "$CONTEXT" "-n" "$NAMESPACE" "annotate" "--overwrite" "application" "$NAME" "argocd.argoproj.io/refresh=normal"];
        };

        # Patching .operation is how the Argo CD UI starts a sync; the controller clears it when done.
        argocd-sync = script {
          shortCut = "Shift-Z";
          description = "Argo sync";
          scopes = ["applications"];
          dangerous = true;
          run = ''
            u=$(${kubectl} --context "$CONTEXT" auth whoami -o jsonpath='{.status.userInfo.username}')
            ${kubectl} --context "$CONTEXT" -n "$NAMESPACE" patch application "$NAME" --type=merge \
              -p "{\"operation\":{\"initiatedBy\":{\"username\":\"$u\"},\"sync\":{}}}" || exit 1
            sleep 3
            ${kubectl} --context "$CONTEXT" -n "$NAMESPACE" get application "$NAME" -o json |
              ${jq} -r '"phase: \(.status.operationState.phase)", "message: \(.status.operationState.message)"' | ${less}
          '';
        };

        cnpg-status = script {
          shortCut = "i";
          description = "CNPG status";
          scopes = ["cluster"];
          run = ''${cnpg} status "$NAME" --verbose --context "$CONTEXT" -n "$NAMESPACE" 2>&1 | ${less}'';
        };

        cnpg-logs = script {
          shortCut = "l";
          description = "CNPG logs";
          scopes = ["cluster"];
          run = ''${cnpg} logs cluster "$NAME" -f --context "$CONTEXT" -n "$NAMESPACE" | ${cnpg} logs pretty'';
        };

        # cnpg psql execs `kubectl` from PATH (home.kubectl).
        cnpg-psql = script {
          shortCut = "p";
          description = "CNPG psql";
          scopes = ["cluster"];
          run = ''${cnpg} psql "$NAME" --context "$CONTEXT" -n "$NAMESPACE"'';
        };

        cnpg-restart = script {
          shortCut = "Shift-R";
          description = "CNPG rolling restart";
          scopes = ["cluster"];
          dangerous = true;
          run = ''${cnpg} restart "$NAME" --context "$CONTEXT" -n "$NAMESPACE" 2>&1 | ${less}'';
        };
      };
    };
  };
}
