# lan-interface — a pod's own address on the home LAN: a macvlan interface `lan0` beside Cilium's, as a pod annotation and its NetworkAttachmentDefinition.
{
  namespace,
  address,
  mac,
}: {
  annotation."k8s.v1.cni.cncf.io/networks" = "lan@lan0";

  yaml = builtins.toJSON {
    apiVersion = "k8s.cni.cncf.io/v1";
    kind = "NetworkAttachmentDefinition";
    metadata = {
      name = "lan";
      inherit namespace;
    };
    spec.config = builtins.toJSON {
      cniVersion = "1.0.0";
      name = "lan";
      plugins = [
        {
          type = "macvlan";
          master = "eno1";
          mode = "bridge";
          inherit mac;
          # No default route: the internet stays on Cilium's policed interface. Multicast goes to the LAN,
          # as Home Assistant picks its mDNS interface by that route.
          ipam = {
            type = "static";
            addresses = [{address = "${address}/24";}];
            routes = [{dst = "224.0.0.0/4";}];
          };
        }
        {
          type = "tuning";
          sysctl = {
            "net.ipv6.conf.IFNAME.accept_ra" = "2";
            # Thread's route comes from the border router's advertisements, the default route must not.
            "net.ipv6.conf.IFNAME.accept_ra_rt_info_max_plen" = "64";
            "net.ipv6.conf.IFNAME.accept_ra_defrtr" = "0";
          };
        }
      ];
    };
  };
}
