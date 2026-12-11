# node — facts about the one k3s node the manifests target.
{
  name = "endeavour";

  # generic-device-plugin's default domain and the device name k8s.gpu declares.
  gpu = {
    name = "arc";
    resource = "devic.es/arc";
  };
}
