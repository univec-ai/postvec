# Server dependency patches

The workspace uses two Cargo patches for the TCP membership service in
`postvec-server`. Remove each patch when a compatible upstream release
provides the same dependency selection. Check both Linux architectures
with `cargo tree`, then run `packaging/postvec/scripts/audit.sh` and
the server tests.

## agnostic 0.9.0

`memberlist` 0.8.5 selects Tokio and TCP. Upstream forwards Tokio to the
optional DNS adapter with `agnostic-dns?/tokio`. Cargo resolves the adapter
and its Hickory dependencies in the lockfile even for the TCP build.
The local manifest moves that forwarding to the `dns` feature. Enabling
DNS would bring those dependencies back under the release audit.

The Rust sources match the crates.io archive for agnostic 0.9.0
(SHA-256 `ce1f7d4469ca8c3e2752ebee350ab64a123315f20220eb258c1ad2cfc86cb945`).
The license files come from the corresponding
[upstream commit](https://github.com/al8n/agnostic/tree/3d1fe4853331086c60c9a4f5f30358abcf6252c2).

## humantime-serde

`nodecraft` 0.9.1 enables `humantime-serde` through its `std` feature.
The local adapter exports the duration and timestamp serializers from
`awhile` under the crate name expected by nodecraft. The CLI uses the
same duration parser directly.
