# pj-sandbox (archived)

pj-sandbox was a planned successor to `sandbox/` and the `pj-sbx-*` tools: one
Lima VM per task, with no host credentials and no host mounts. The repo
reached the guest as a git bundle, and the network only through a host-side
mitmproxy that enforced an egress allowlist and injected brokered
credentials.

It was archived without being promoted, because it can't run on this Mac.
Since 2026-10-12, ThreatLocker kills `qemu-system-aarch64` and `socket_vmnet`
at exec, and refuses to load mitmproxy's native extension. Every pj-sandbox VM
was `vmType: qemu` on socket_vmnet's host-only network, and its egress proxy
was mitmdump, so neither half could start. Keeping it in the tree meant
changing it in lockstep with `sandbox/` for no running benefit.

The whole tree, its tests and its own README are preserved at the tag
`pj-sandbox-frozen-2026-10`:

    git checkout pj-sandbox-frozen-2026-10 -- pj-sandbox

The spike write-ups are kept here because they record why the design stalled
and where to start if it's picked up again:

- `spike-egress.md`: the original egress decision (qemu + socket_vmnet
  host-only network + mitmdump).
- `spike-egress-vz.md`: the ThreatLocker block, and the `vmType: vz`
  candidates that would avoid the blocked binaries. Deferred: a vz VM still
  needs a proxy that doesn't load an unsigned native library.
- `spike-ca.md`: the proxy CA and certificate-pinning spike.
