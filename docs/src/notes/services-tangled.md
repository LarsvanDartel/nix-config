# services.tangled

Source: `modules/den/aspects/services/tangled.nix`.

## State directories

The knot's repositories (git is its database) and the spindle's checkouts live on the array, the knot's as its own ZFS dataset so sanoid snapshots the canonical copy of the code. Never add either to `cosmos.system.impermanence.persist`: `/tank` is outside the persist layer, and an entry bind-mounts `/persist` over the pool and silently moves the data back onto the SSD. The spindle's VM images stay on the SSD because VM boots are random I/O. The guests' disks (`overlayDir`) are on the NVMe pool: on the SSD they were its largest writer, and builds stalled everything else that waited for it.

## Guest sizing

Upstream's guest (4 GiB, 2 vCPUs, 24 GiB disk) OOMs evaluating a NixOS system and cannot hold a host closure. Memory has to grow with the vCPUs: nix runs one builder per core, so more vCPUs means more resident builders. `limits.total` (guest size × `maxJobCount`) is what keeps concurrent guests within the host; the disk overlay is sparse and discarded per run, so its declared size costs nothing until used. If disk ever runs short, point `cosmos.services.tangled.spindle.overlayDir` at a dataset on `tank`.

## Private repositories

A private repo is readable only by the indexers in `sync.indexers` (`tangled.nix`, `indexerDids`), each under a read lease. With the list empty, tangled.org's index cannot read a repo it just created: the knot logs `only listed indexers can register for notices`, the create form never redirects, and the half-created repo keeps its name. A public repo cannot be made private later.
