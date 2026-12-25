# Trusty Wallet Pod Migration Example (ERC-8378)

Executable Foundry walkthrough ([TrustyPodMigration.t.sol](./TrustyPodMigration.t.sol)) demonstrating how **ERC-8378** (`Agentic` token + `AgenticEngine`) behaves when migrating assets from a legacy/pre-quantum Pod (`oldPod`) to a new/post-quantum Pod (`newPod`) across `subId = 0` (Commercial, `sector = 0`) and `subId = 1` (Nonprofit, `sector = 1`).

## Migration Taxonomy

### 1. What follows the assets into `newPod`

- **Automatic at the ERC-8378 token level (`parametricTransfer`):**
  - Token **balances** (`subId = 0`, `subId = 1`).
  - Immutable (`sector`) and mutable (`speed`, `quality`) **parameters** — copied 1:1 into empty sub-accounts, or merged deterministically via `Lib.clampedWeightedAverage` and `Lib.mutateQuality` if `newPod` already holds same-sector tokens.
- **Carried by the wallet migration layer (`pin -> transfer -> restore`):**
  - **Inbound permissions** (`allPermissionsOf` -> `permitForSub(min, max, soft)`). Because `Permission` structs contain only parameter bounds (and no external address reference), the migration flow can copy them unchanged, using the 3-step sequence below.

### 2. What remains with the original address (`oldPod`)

- **`oldPod`'s account topology:** `isSuperAccount(oldPod)` and its sub-account slots (emptied balances, parameters reset to `0`).
- **Existing spender delegations:** `approve` and `approveForSub` records (including `oneOff` and `committedUntil`) remain on `oldPod` and cannot be spent against `newPod`. However, an empty balance hides surviving authority: `nonZeroSpenderCount(oldPod)` still counts active spenders (exposing forgotten delegations like `oldAgent` when compared against known spenders), if `oldPod` is re-funded before revocation an existing spender can still draw from it, and active `committedUntil` locks prevent `approve(spender, 0)` until expiry (while never blocking `oldPod` owner recovery sweeps).
- **External address-bound privileges & old policies:** `AgenticEngine.whitelist(oldPod)` and `oldPod`'s `permissionOf` records stay attached to `oldPod` unless explicitly revoked post-migration.

### 3. What requires fresh authorization on `newPod`

- **Sub-account initialization:** `newPod` must call `convertToSuper()` (`subId = 0`) and `createSubAccount()` (`subId = 1`) so Commercial (`sector = 0`) and Nonprofit (`sector = 1`) holdings remain isolated instead of reverting with `"Immutable sector conflict"`.
- **Agent / spender allowances:** `agent` starts with `0` allowance on `newPod` and must obtain fresh `approve` / `approveForSub` authorization from `newPod`.
- **Engine origination rights:** `newPod` can immediately `redeem` migrated Nonprofit tokens at the 1% fee, **but** minting new Nonprofit tokens from `newPod` reverts `"Not whitelisted"` until `AgenticEngine.updateWhitelist(newPod, true)` is granted.

## Why `pin -> transfer -> restore` for Permissions?

On `oldPod`, an owner can hold tokens with `speed = 5` and later tighten inbound permissions to `[8, 10]`. Copying `[8, 10]` onto `newPod` _before_ migrating causes `oldPod.parametricTransfer(newPod, ...)` to revert with `"Permission violation"` (even if `soft == true`, because `from (oldPod) != to (newPod)`).

To migrate safely even across non-atomic transactions:

1. **Pin exact values:** Set `permitForSub` on `newPod` to `min = currentVal, max = currentVal, soft = false` matching `oldPod`'s held mutable parameters (allowing `oldPod`'s sweep while blocking third-party dust with mismatched `speed` / `quality`).
2. **Transfer balances:** Sweep `subId = 0` and `subId = 1` from `oldPod` to `newPod`.
3. **Restore policy:** Copy `oldPod`'s saved `allPermissionsOf(oldPod, subId)` intervals onto `newPod`.

_(Note: Immutable `sector` cannot use `permitForSub`; executing steps 1–3 inside one atomic Pod multicall provides full front-running protection for empty sub-accounts.)_

## Quote-Order & Merge Rounding Regression ([AgenticQuoteOrderRegression.t.sol](./AgenticQuoteOrderRegression.t.sol))

Companion regression suite (Issue #1) pinning how sequential transfer splits affect `Agentic` redemption payouts when merging into a non-empty sub-account (`source`: 100 at `(4, 800)` -> `destination`: 100 at `(8, 600)`, Commercial 3% fee):

- `50 -> 20 -> 30` yields **`9,118.00` USDT** vs. `50 -> 30 -> 20` yielding **`9,108.30` USDT** (same first transfer, different payout), and `30 -> 20 -> 50` yields **`9,114.12` USDT**.
- `10 -> 60 -> 30` hits the `400`-weight-unit rounding lower bound (**`9,127.70` USDT**).
- Routing into an empty sub-account avoids merging and preserves the full **`9,131.58` USDT** payout (zero rounding loss).

## Run

```bash
forge test --match-path "test/trusty-pod-migration/*" -vv
```
