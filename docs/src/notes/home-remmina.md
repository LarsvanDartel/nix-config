# home.remmina

## Service-PC profiles and the Secret Service

The `pcgewisa`, `pcgewisb` and `pcgewisinfo` profiles connect to the GEWIS
service PCs (see the infra repo's [remote access
docs](https://github.com/GEWIS/infra)): gnome-remote-desktop with NLA, logged
in as the session user `gewis`. The credentials come from sops
(`keys/remmina/*` in `hosts/voyager/secrets.yaml`), not from this public repo;
the username renders into the profile through a sops template, the password
never lands in a file remmina reads.

It cannot: remmina treats the profile's `password` key as an encrypted value
and runs it through its own decrypter, so a plaintext password in the profile
authenticates as garbage. The two values it accepts are `.` (look the password
up in the Secret Service) and a blob encrypted with remmina's per-machine
key, which cannot be provisioned declaratively. The profiles therefore carry
`password = .`, and `remmina-secrets.service` seeds the keyring: remmina's
libsecret schema `org.remmina.Password` looks items up by profile path
(`filename`) and `key=password`, which is what the service stores. If the
seeding has not happened (keyring locked, service failed), remmina falls back
to asking for the password once.

Unlike GEWISMGMT, no `domain` is set: the service PCs authenticate against
their local SAM, not the AD realm.
