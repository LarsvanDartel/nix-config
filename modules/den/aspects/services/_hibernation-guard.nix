# _hibernation-guard — an initrd unit that stops a second boot entry from writing to a hibernated host's filesystems.
{
  name,
  units,
}: {
  description = "Refuse to boot while the host is hibernated";
  requiredBy = units;
  before = units;
  unitConfig.DefaultDependencies = false;
  serviceConfig.Type = "oneshot";
  # Any write to a hibernated host's filesystem corrupts it on resume; systemd keeps the
  # hibernation image in this EFI variable until the host resumes.
  script = ''
    if [ -e /sys/firmware/efi/efivars/HibernateLocation-8cf2644b-4b0b-428f-9387-6d876050dc67 ]; then
      echo "${name}: the host is hibernated; boot it, resume and shut down first" >/dev/console
      exit 1
    fi
  '';
}
