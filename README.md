# Parametric Token Standard – ERC-8378 Reference Implementation

This repository contains the reference implementation for the Parametric Token Standard (ERC-8378), a fully ERC‑20 compatible token standard that allows fungible tokens to carry account‑specific, mutable parameters.

## What is a Parametric Token?

A parametric token is an ERC‑20 token where every balance carries additional information – parameters. Parameters can be:

- Mutable – updated during mints/transfers according to deterministic rules (e.g., weighted average, max operation)
- Immutable – fixed; tokens with different immutable parameter values can never coexist in the same account.

Parameters are account‑specific, not token‑class‑specific. This means two users holding the same token can have different parameter values, and these values evolve as tokens move between accounts.

The standard also introduces sub‑accounts – partitions within a single address that allow a user to hold multiple parameter variants without needing multiple wallets.

Optional functionalities include inbound transfer permissions and non-zero-sum transfers.

## Why Parametric Tokens?

The standard addresses real‑world needs:

- Liquidity consolidation – parametric tokens bring state to fungibility, tokens with different parameters trade in the same pool; no segmentation by parameter value
- Velocity control – progressive age‑based fees or rewards let you design tokens for high or low turnover.
- Advanced derivatives – tokenized portfolios (like the Bundle) and other sophisticated constructs work out‑of‑the‑box.
- Simplified UX – sub‑accounts and fine‑grained allowances/permissions provide intuitive and powerful wallet controls.

## Repository Structure

```text
ERCS/
└── erc-8378.md                   # ERC draft

src/
├── base/                         # Shared ERC-8378 base contracts
│   ├── BaseStorage.sol
│   ├── BaseCore.sol
│   ├── BasePermissions.sol
│   ├── BaseToken.sol
│   └── BaseRouter.sol
├── interfaces/
│   └── spec/                     # ERC interfaces
│       ├── IERC8378.sol
│       ├── IERC8378NonZeroSum.sol
│       └── IERC8378Permissions.sol
├── libraries/
│   └── Lib.sol                   # Pure functions (weightedAverage, sqrt, combine)
├── mock/
│   └── AssetToken.sol            # Sample ERC‑20 for testing
├── agentic/                      # Agentic token and engine implementation
├── bundle/                       # Bundle token and engine implementation
├── prediction/                   # Prediction token and engine implementation
└── tenure/                       # Tenure token and engine implementation

script/
├── AgenticDeploy.s.sol
├── BundleDeploy.s.sol
├── PredictionDeploy.s.sol
└── TenureDeploy.s.sol

test/
├── Agentic.t.sol
├── Bundle.t.sol
├── Prediction.t.sol
├── Tenure.t.sol
└── trusty-pod-migration/         # Trusty Wallet Pod recovery example (Agentic)
    ├── README.md
    └── TrustyPodMigration.t.sol

out/                                  # Build artifacts and deployed addresses
└── agentic_deployed_addresses.json
└── bundle_deployed_addresses.json
└── tenure_deployed_addresses.json
└── prediction_deployed_addresses.json
```

## ERC Specification

The full ERC specification is available in [`ERCS/erc-8378.md`](https://github.com/K2eno/parametric-token/blob/main/ERCS/erc-8378.md). It covers:

- Interfaces and data models
- Parameter semantics (mutable/immutable)
- Sub‑accounts, allowances and permissions
- ERC‑20 compatibility requirements
- Security considerations
- Rationale and comparison with existing standards.

## The Four Implementations

All token implementations use router-proxy pattern (to efficiently manage contract size) accompanied by an engine. Every implementation is supported by respective deployment script.

### 1. Tenure – Age‑Based Economics Token

Concept: A token where the parameter is `mintTime` (timestamp of mint). The engine awards progressive rewards on redemption that are proportional to the token's age.

- Parameter: `mintTime` (mutable, weighted average on transfer)
- Mutation: `weightedAverage` – when two holdings merge, the new mint time is a weighted average of the two
- Mint: Engine‑controlled (engine calls `mint`). `mintTime` is set to `block.timestamp` or `weightedAverage` as applicable
- Burn: Engine‑controlled (engine calls `burn` with a reward computed from age)
- Rewards are proportional to `(block.timestamp - mintTime)` – the older the token, the higher the reward points granted.

#### Use cases:

A. Yield-bearing (or credentials-bearing) tokens: link rewards to the age of the token.
B. Utility‑bearing tokens: stimulate token turnover to avoid holding costs whenever holders don't use the token for its designated purpose (say, portfolio risk management).

---

### 2. Prediction – Scalar Prediction Market

Concept: A token where traders mint predictions about the price of an asset at a given future resolution time. The token has two parameters: `prediction` (mutable, weighted average) and `round` (immutable, must match when merging). Token implements `permissions` (`IERC8378Permissions`) to filter inbound transfers/mints.

- Parameters:
  - `prediction` (mutable, weighted average on transfer)
  - `round` (immutable, 0–4; tokens with different rounds cannot merge). Every `round` has its resolution time
- Mutation: `weightedAverage` for `prediction`; conflict check for `round`
- Mint: Self‑mint – traders call `mint` directly with their preferred predicted price and round
- Burn: Engine‑controlled – engine calls `burn` when traders report their predictions
- The engine manages rounds (`active → reporting → claiming`). After the round closes, traders report by burning their tokens. Points are distributed inversely to prediction deviation
- Token contract does not allow to `mint`/`transfer` to an account/sub-account with a different `round` parameter.

#### Use case:

Scalar prediction markets where liquidity is consolidated into a single pool, unlike binary markets that fragment liquidity by outcome layers.

---

### 3. Bundle – Portfolio Tokenization

Concept: A token representing a tokenized portfolio (bundle) of an underlying like WBTC and its inverse INV. The bundle token is called BUN. The parameter is the `anchor` – the WBTC price at which the portfolio's USD value is minimised (inverse pricing of INV produces strictly positive gamma of [WBTC + INV] bundle). When two BUNs with different anchors merge, both the anchor and the total balance are recomputed using the convexity formula. BUN is normalized to have 1 USD value at `anchor` underlying price. BUN implements NZS transfers (`IERC8378NonZeroSum` with `debitAmount != creditAmount`).

- Parameter: `anchor` (mutable, complex non‑linear mutation)
- Mutation: `combine` – a pure function that recomputes the anchor and total balance when two holdings merge. Resulting `creditAmount` in general case is not equal transfer `amount`.
- Mint: Engine‑controlled – engine computes the anchor from WBTC/INV deposit amounts and mints BUN
- Burn: Engine‑controlled – engine computes the underlying WBTC/INV amounts based on the anchor and burns BUN
- In general case the balance update is not a simple sum; it follows the convexity formula. This demonstrates the standard's flexibility for advanced financial engineering.

#### Use case:

Advanced derivatives engineering.

### 4. Agentic – Agentic Economy Token

Concept: A token designed to carry performance requirements for autonomous agents. Each token carries two mutable quality parameters (`speed`, `quality`) and one immutable parameter (`sector`). Minting requires payment in USDT at a multiplicative price; the token is redeemable through the same engine for USDT minus a fee that depends on `sector`.

- Parameters:
  - `sector` (immutable, 0 = commercial, 1 = nonprofit)
  - `speed` (mutable, weighted average on transfer)
  - `quality` (mutable, value-preserving on transfer)
- Mutation: `speed` via `clampedWeightedAverage`; `quality` via
  `mutateQuality`. `mutateQuality` is built in a way to maintain value `(speed + 1) * (quality + 1) * balance` as transfer invariant.
- Mint: `AgenticEngine.mint` — the customer calls engine providing respective values for `(sector, speed, quality)` parameters and pays `BASE_PRICE * (speed + 1) * (quality + 1) * amount / 1e8` USDT.
- Burn / redeem: `AgenticEngine.redeem` — the caller burns the token and the engine pays USDT at the same unit price, minus a fee: commercial (`sector == 0`) - 3 %, nonprofit (`sector == 1`) - 1 %.
- `upperSpeedLimit` (set by the engine owner, default `10`) and `upperQualityLimit` (default `1000`) cap `speed` and `quality` independently on mint and on every mutation.
  - Because `mutateQuality` maintains `(speed + 1) * (quality + 1) * balance` with integer floor division, coarse discreteness causes rounding loss for the recipient (roughly $100\% / N / 2$ on average across $N$ discrete values). Scaling `quality` 100× to `0..1000` ($N = 1001$, ~0.05% raw average loss vs. ~4.5% at $N = 11$) keeps rounding error negligible, while off-chain validators can still grade `0..10` and map into `0..1000` buckets (`0: 0–50`, `1: 51–150`, etc.).
- Minting of tokens with `sector == 1` is limited to **whitelisted** addresses. The whitelist only gates **origination**, not **ownership**.
- Non-profit fee is **not bound to the minter at redemption** - it can be exercised by any token holder. Due to lower redemption fee, price of a nonprofit token (`sector == 1`) is higher than that of commercial token (`sector == 0`), other things being equal.

#### Possible Escrow Implementation

- Escrow can implement ERC-8183 standard. Upon verification, escrow contract sends full/partial deposit to provider. The residual is refunded to the customer. Customer is not necessarily token minter; customer can be another agent.
- Customer can set tolerance (minimal) levels for parameters (`speed`, `quality`). E.g., customer can mint token with `speed == 5`, `quality == 8`, while setting `speedTolerance == 3`, `qualityTolerance == 5`.
- Validator/s assess provider's execution on-chain and escrow decides on token distribution comparing it against respective `speed` and `quality`. Validators provide raw data like transaction leadtime, and escrow applies following schedules:
  - `speed`: actual service execution time (leadtime) is reconciled against formula `K / 2**speed`
  - `quality`: according to some adopted quality validation schedule
- Based on actual `speed` and `quality` vs token parameters, escrow executes respective token distribution:
  - if `actualSpeed` or `actualQuality` falls short of respective tolerance, full deposit goes to customer
  - if both `actualSpeed` and `actualQuality` equal or exceed parameters, full deposit goes to provider
  - otherwise, `deposit * min(actualSpeed - speedTolerance, speed - speedTolerance) * min(actualQuality - qualityTolerance, quality - qualityTolerance) / ((speed - speedTolerance) * (quality - qualityTolerance))` goes to provider, the rest goes to the customer
- Verification can either include (parameters-binding) or not include (parameters-agnostic) parameters.
- To maintain multiple parallel settlements escrow has to maintain multiple sub-accounts to ensure parameters isolation.

#### Use case:

ERC-8183 compatible trustless-agent economies where customers (including agents) pay for work with parametric quality guarantees. Agentic tokens are the unit of account for provider compensation, and their parameters (`speed`, `quality`) encode the SLA.

## ⚠️ Scope & Disclaimer

This repository is a **reference implementation** of the ERC-8378 standard. Its sole purpose is to demonstrate the core parametric primitives—mutable/immutable parameters, sub‑account management, and deterministic mutation logic—in an executable, minimally complex form.

To keep the focus on these novel mechanics, the `Prediction` and `Tenure` examples deliberately abstract away economic safeguards and security layers:

- Minting is permissionless and does not require collateral (e.g., payment in a mock asset or stablecoin).
- There are no supply caps, minting fees, or rate limits.
- Rewards are issued as illustrative virtual `POINTS` to visualise the _outcome_ of holding a stateful token (e.g., deviation from a price or holding duration), not as a production‑ready incentive mechanism.

In contrast, the `Bundle` example _does_ introduce mock `WBTC` and `INV` tokens because its core parametric feature — convex portfolio recombination — requires a meaningful underlying assets relationship to demonstrate the `combine` mutation logic, and the `Agentic` example introduces a mock `USDT` collateral token to demonstrate fee-differentiated redemption and SLA parameter conservation.

**When evaluating this standard, focus strictly on the on‑chain parameter semantics, sub‑account allowances, and transfer mutations.** The economic, game‑theoretic, and security safeguards (access controls, collateralisation, or pricing oracles) required for production deployments are out of scope for this demo and must be implemented by integrators based on their specific use cases.

## Gas Efficiency

The parametric token standard adds stateful logic to fungible transfers while maintaining competitive gas costs. The table below shows gas consumption for core functions across the four reference implementations (compiled with default `foundry.toml` settings, unoptimized).

| Function                 | Tenure    | Prediction               | Bundle          | Agentic                  |
| ------------------------ | --------- | ------------------------ | --------------- | ------------------------ |
|                          | _1 param_ | _2 params + permissions_ | _1 param + NZS_ | _3 params + permissions_ |
| `approveForSub`          | 46,165    | 46,187                   | 46,165          | 46,187                   |
| `allowanceOf`            | 14,905    | 14,905                   | 14,905          | 14,905                   |
| `parameterOf`            | 14,554    | 14,576                   | 14,554          | 14,576                   |
| `parametricBalanceOf`    | 14,117    | 14,139                   | 14,117          | 14,139                   |
| `transfer`               | 86,837    | 103,929                  | 121,090         | 120,497                  |
| `transferFrom`           | 98,472    | 115,674                  | 132,836         | 132,199                  |
| `parametricTransfer`     | 93,074    | 110,276                  | 127,438         | 126,712                  |
| `parametricTransferFrom` | 108,321   | 125,479                  | 142,685         | 141,981                  |
| `mint`                   | 72,129    | 93,614                   | 104,127         | 103,510                  |
| `burn`                   | 64,232    | 67,233                   | 65,996          | 70,024                   |
| `permitForSub`           | n/a       | 42,178                   | n/a             | 42,082                   |
| `permissionOf`           | n/a       | 13,551                   | n/a             | 13,551                   |

#### Methodology:

- Values represent the median gas cost across 12 warm executions per method (measuring total Router execution gas including `delegatecall` overhead).
- Refunds are not included.
- All executions use Super accounts (`subId = 1` for sub-account queries/transfers) and involve non-trivial mutations and active permission checks where applicable.
- Measured using default `foundry.toml` settings (`solc 0.8.30`, unoptimized).

Results are implementation- and configuration-specific and are intended as comparative benchmarks rather than universal gas estimates.

#### Key observations:

- **Statefulness adds moderate overhead.** The most expensive measured operations, `parametricTransferFrom` in `Bundle` and `Agentic`, consume ~142–143k gas unoptimized, well below block limits and economically viable for frequent use.
- **Mutation logic directly affects transfer expense.** `Bundle` NZS `combine` mutation adds ~34k gas compared to `Tenure`'s simple weighted average, while `Agentic` (3 parameters, `clampedWeightedAverage` + `mutateQuality` + 2 mutable permission checks) consumes virtually the same gas as `Bundle`.
- **Parameter and optional permissions handling remain practical.** Enabling `permissions` adds ~17k gas on transfers, making it well suited for agentic and DeFi use cases.

## Pure Functions in Libraries

All mutation logic is implemented as pure functions in `src/libraries/Lib.sol`:

```solidity
function weightedAverage(
  uint64 p1,
  uint256 b1,
  uint64 p2,
  uint256 b2
) external pure returns (uint64 newParameter);

function combine(
  uint64 a1,
  uint256 b1,
  uint64 a2,
  uint256 b2
) external pure returns (uint64 newAnchor, uint256 newBalance);

function clampedWeightedAverage(
  uint64 fromParam,
  uint256 fromAmount,
  uint64 toParam,
  uint256 toAmount,
  uint64 upperLimit
) public pure returns (uint64);

function mutateQuality(
  uint64 fromSpeed,
  uint64 fromQuality,
  uint256 fromAmount,
  uint64 toSpeed,
  uint64 toQuality,
  uint256 toAmount,
  uint64 newSpeed,
  uint64 upperLimit
) external pure returns (uint64 newQuality);
```

This emphasises their stateless, deterministic nature – they depend only on their inputs, never on contract state. This is a core requirement of the ERC for mutable parameter mutation functions.

## Getting Started

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)

### Installation

```bash
git clone https://github.com/k2eno/parametric-token
cd parametric-token

forge install
```

### Build

```bash
forge build
```

## Tests

```bash
forge test
```

Specific test files for each token are `test/Agentic.t.sol`, `test/Prediction.t.sol`, `test/Tenure.t.sol`, and `test/Bundle.t.sol`. See [`test/trusty-pod-migration/`](test/trusty-pod-migration/README.md) for the Trusty Wallet Pod-to-Pod recovery example.

## Scripts

Deployment scripts are provided for each implementation. Use the following command to deploy agentic contracts:

```bash
export PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

forge script script/AgenticDeploy.s.sol --broadcast --rpc-url http://localhost:8545 --slow
```

After deployment, the contract addresses are saved to `out/agentic_deployed_addresses.json`.

Use the same pattern for `Prediction`, `Bundle` and `Tenure` contracts.

## License

- Specification: Public domain via [CC0 1.0 Universal](LICENSE-CC0).
- Code Implementations: [MIT License](LICENSE-MIT).

## Citation

If you use this software or reference the Parametric Token Standard in an academic publication, please cite it as follows:

```bibtex
@misc{zvezdin2026parametric,
  author       = {Alexander Zvezdin},
  title        = {ERC-8378: Parametric Token Standard},
  year         = {2026},
  publisher    = {GitHub},
  journal      = {GitHub Repository},
  howpublished = {\url{https://github.com/k2eno/parametric-token}}
}
```
