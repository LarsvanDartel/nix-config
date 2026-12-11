# k8s.cluster-config — cluster-wide objects with no other home (the critical-apps PriorityClass), on endeavour's k3s.
{den, ...}: {
  den.aspects.k8s.cluster-config = {
    includes = [den.aspects.services.k3s];

    nixos.cosmos.k8s.applications.cluster-config = {
      namespace = "kube-system";
      createNamespace = false;
      annotations."argocd.argoproj.io/sync-wave" = "30";

      resources.priorityClasses.critical-apps = {
        value = 1000000;
        description = "Apps whose loss locks people out (passwords, the PDS): scheduled first, evicted last.";
      };
    };
  };
}
