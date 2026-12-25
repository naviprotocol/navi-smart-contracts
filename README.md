# NAVI-Smart-Contract
Core Move packages for the NAVI Protocol, including the on-chain modules that power NAVI’s lending and related core features.

# 📚 Import Dependency

```bash
mvr add @navi-protocol/lending --network mainnet
```

# 📦 Build and test a package

```bash
sui move build -p ${PackageDir}
sui move test  -p ${PackageDir}
```

# ⚡ Publish and upgrade

These packages use Move's current package format: on-chain addresses live in each package's
`Published.toml` (keyed by environment) rather than in `Move.toml`, and dependency revisions are
pinned in `Move.lock`. A successful `publish` or `upgrade` writes the resulting package ID and
version back into `Published.toml`, so that file should be committed afterwards.

```bash
# first publication of a package
sui client publish ${PackageDir}

# subsequent upgrades
sui client upgrade -c ${UpgradeCapId} ${PackageDir}

# preview without submitting
sui client upgrade -c ${UpgradeCapId} --dry-run ${PackageDir}
```

`--gas-budget` is optional; without it the CLI estimates the budget from a dry run.

Two flags matter for these packages:

- `--with-unpublished-dependencies` publishes local dependencies that have no on-chain address
  yet, folding their modules into the package being published. `lending_core` v26 was released
  this way — see the verification note below.
- `--skip-dependency-verification` skips the check that each dependency's source compiles to its
  on-chain bytecode. It makes publishing faster but removes a real safety check, so use it only
  when the failure is understood.

# 🆘 Bug Bounty Program
https://hackenproof.com/companies/navi-protocol

# 📊 Version Status

| Package | Version | Package ID | Document | Audit |
|---|---|---|---|---|
| lending_core | 27 (latest) | `0xb3e30ea20b048e468ec403bce5ae63769d7b3b3ff81dbed8e4a813167bbc0089` | [2026-11-26 upgrade](https://docs.naviprotocol.io/docs/developer/smart-contract-overview/release-history/navi-lending-protocol-upgrade-announcement-2026-11-26) | ✅ [Veridise](https://github.com/naviprotocol/navi-smart-contracts/blob/main/audits/NAVI_Protocol_Updates_Increment_Audit_Veridise_2026.pdf) · [Asymptotic FV](https://navi.asymptotic.tech/lending/upgrade-fv-batch-092126.html) |
| oracle | 6 (latest) | `0xaadae8013396f705a170d758854f348ac2be137cdbeb96e44e92bc52d9f739b5` | [2026-11-26 upgrade](https://docs.naviprotocol.io/docs/developer/smart-contract-overview/release-history/navi-lending-protocol-upgrade-announcement-2026-11-26) | ✅ [Veridise](https://github.com/naviprotocol/navi-smart-contracts/blob/main/audits/NAVI_Protocol_Updates_Increment_Audit_Veridise_2026.pdf) · [Asymptotic FV](https://navi.asymptotic.tech/lending/upgrade-fv-batch-092126.html) |

Package IDs above are the current `published-at` values on Sui mainnet; the corresponding
`original-id` for each package is recorded in its `Published.toml`.

# 🔍 Notes on source verification and tests

- `sui client verify-source --toolchain-version 1.86.0` succeeds for `oracle` v6. For `lending_core` v27 it
  reports a mismatch on 10 modules. The difference is confined to the ordering of the module `use` table:
  v27, like v26, was published with its `ray_math`, `safe_math` and `utils` modules supplied as separate
  unpublished packages and folded into the package at publish time, a layout `verify-source` cannot
  reproduce. The compiled code of all 21 modules is the same as on chain, and the remaining 11 modules
  match byte for byte.
- Tests run with `sui move test --gas-limit 100000000000`: 795 for `lending_core`, 256 for `oracle` and 84 in
  `lending_core_public_api_tests`, a separate package that uses `lending_core` through its public interface
  only. Tests that reproduce security reports are not published.
