# AidVault

AidVault is a Clarity smart contract deployed on the Stacks blockchain that channels charitable donation allocation through community-weighted governance and transparent disbursement logic. Members donate STX to a shared vault, earn proportional governance weight, and collectively vote on aid disbursement proposals. Every fund movement is recorded on-chain for full auditability.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Governance Parameters](#governance-parameters)
- [Architecture](#architecture)
- [Contract Functions](#contract-functions)
  - [Membership](#membership)
  - [Donations](#donations)
  - [Proposals](#proposals)
  - [Administration](#administration)
  - [Read-Only Queries](#read-only-queries)
- [Error Reference](#error-reference)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

AidVault operates on a three-phase lifecycle:

1. **Fund** - Members and anonymous donors contribute STX to the vault.
2. **Govern** - Registered members submit and vote on disbursement proposals. Vote weight scales with cumulative donations but is capped to prevent plutocratic capture.
3. **Disburse** - Proposals that pass quorum and approval thresholds are executed, transferring STX directly to the designated aid recipient. A complete audit trail is written on-chain.

---

## Features

- **Community membership** - Any principal can register as a vault member at no cost. Membership grants a baseline vote weight of 1, which grows with cumulative donations.
- **Weighted governance** - Vote weight equals 1 unit per 1 STX donated, capped at 10,000 units per member to prevent any single donor from dominating governance.
- **Anonymous donations** - Non-members can contribute STX to increase the vault balance without receiving governance rights.
- **Time-bounded voting** - Each proposal specifies a voting window between 1 day (~144 blocks) and 7 days (~1,008 blocks).
- **Quorum and approval thresholds** - A proposal requires at least 30% of total vote weight to participate and at least 51% of cast weight voting in favor before funds can be released.
- **Permissionless finalization** - Anyone can call `finalize-proposal` after a voting window closes, settling the outcome on-chain without requiring owner intervention.
- **Immutable audit trail** - Every donation, vote, and disbursement is recorded in separate on-chain maps, enabling independent verification.
- **Emergency circuit breaker** - The contract owner can pause all incoming donations without affecting pending proposals or disbursements.
- **Proposal cancellation** - The original proposer or contract owner can cancel any unexecuted proposal at any time.

---

## Governance Parameters

| Parameter | Value | Description |
|---|---|---|
| `MIN-VOTING-PERIOD` | 144 blocks | Minimum proposal voting window (~1 day) |
| `MAX-VOTING-PERIOD` | 1,008 blocks | Maximum proposal voting window (~7 days) |
| `QUORUM-THRESHOLD` | 30% | Minimum share of total vote weight that must participate |
| `APPROVAL-THRESHOLD` | 51% | Minimum share of cast weight required to pass a proposal |
| `WEIGHT-SCALE` | 1,000,000 | Precision factor for weight calculations |
| Vote weight cap | 10,000 units | Maximum weight any single member can hold |
| Minimum weight | 1 unit | Baseline weight granted to every registered member |

---

## Architecture

```
┌──────────────────────────────────────────────────────┐
│                      AidVault                        │
│                                                      │
│  Members ──donate()──► Vault Balance                 │
│     │                       │                        │
│     │  (weight accrues)      │                        │
│     ▼                       ▼                        │
│  submit-proposal()    execute-proposal()             │
│     │                       ▲                        │
│     ▼                       │                        │
│   vote() ──► finalize-proposal() ──► disbursement    │
│                                      audit trail     │
└──────────────────────────────────────────────────────┘
```

**Data maps**

| Map | Key | Purpose |
|---|---|---|
| `members` | `principal` | Member profile, donation total, vote weight |
| `donations` | `(principal, index)` | Individual donation records |
| `donor-donation-count` | `principal` | Per-donor donation index counter |
| `proposals` | `proposal-id` | Proposal metadata and vote tallies |
| `votes` | `(proposal-id, principal)` | Per-member vote records |
| `disbursements` | `proposal-id` | Executed disbursement audit entries |

---

## Contract Functions

### Membership

#### `register-member`

```clarity
(define-public (register-member))
```

Registers the calling principal as an active vault member. Registration is free and grants a baseline vote weight of 1. Each principal can only register once.

**Parameters:** none

**Returns:** `(ok true)` on success, `ERR-ALREADY-MEMBER` if already registered.

---

#### `deactivate-member`

```clarity
(define-public (deactivate-member (target principal)))
```

Deactivates a member, zeroing their vote weight and removing them from the active member count. Their historical donation and vote records are preserved. Only callable by the contract owner.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `target` | `principal` | Address of the member to deactivate |

**Returns:** `(ok true)` on success, `ERR-NOT-OWNER` or `ERR-NOT-MEMBER` on failure.

---

### Donations

#### `donate`

```clarity
(define-public (donate (amount uint) (note (string-ascii 64))))
```

Transfers STX from the caller to the vault. The caller must be a registered active member. The donation is recorded individually for auditability, the member's `total-donated` is updated, and their governance weight is recomputed.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount of microSTX to donate (must be greater than 0) |
| `note` | `(string-ascii 64)` | Short note or reference attached to this donation |

**Returns:** `(ok true)` on success.

**Errors:** `ERR-DONATION-PAUSED`, `ERR-NOT-MEMBER`, `ERR-ZERO-AMOUNT`.

---

#### `donate-anonymous`

```clarity
(define-public (donate-anonymous (amount uint)))
```

Transfers STX from any principal to the vault without requiring membership. The amount increases the vault balance and total donation counter but does not grant any governance weight to the sender.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount of microSTX to donate (must be greater than 0) |

**Returns:** `(ok true)` on success.

**Errors:** `ERR-DONATION-PAUSED`, `ERR-ZERO-AMOUNT`.

---

### Proposals

#### `submit-proposal`

```clarity
(define-public (submit-proposal
  (recipient     principal)
  (amount        uint)
  (title         (string-ascii 64))
  (description   (string-ascii 256))
  (voting-period uint)))
```

Creates a new aid disbursement proposal. The requested amount must not exceed the current vault balance. The voting window begins immediately at the current block height.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `recipient` | `principal` | Address that will receive the disbursed STX if the proposal passes |
| `amount` | `uint` | Amount of microSTX to disburse |
| `title` | `(string-ascii 64)` | Short human-readable title for the proposal |
| `description` | `(string-ascii 256)` | Detailed description of the aid purpose |
| `voting-period` | `uint` | Voting window length in blocks (144–1,008) |

**Returns:** `(ok proposal-id)` — the newly assigned proposal identifier.

**Errors:** `ERR-NOT-MEMBER`, `ERR-ZERO-AMOUNT`, `ERR-INVALID-RECIPIENT`, `ERR-INVALID-DURATION`, `ERR-INSUFFICIENT-FUNDS`.

---

#### `vote`

```clarity
(define-public (vote (proposal-id uint) (in-favor bool)))
```

Casts a weighted vote on an active proposal. Each member may vote once per proposal. The caller's current vote weight at the time of voting is locked into the vote record.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The identifier of the proposal to vote on |
| `in-favor` | `bool` | `true` to vote for the proposal, `false` to vote against |

**Returns:** `(ok true)` on success.

**Errors:** `ERR-NOT-MEMBER`, `ERR-PROPOSAL-CLOSED`, `ERR-ALREADY-VOTED`.

---

#### `finalize-proposal`

```clarity
(define-public (finalize-proposal (proposal-id uint)))
```

Settles the outcome of a proposal after its voting window has closed. Evaluates whether quorum was reached and whether the approval threshold was met, then writes the `passed` flag to the proposal record. This function is permissionless and can be called by anyone.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The identifier of the proposal to finalize |

**Returns:** `(ok true)` if the proposal passed, `(ok false)` if it failed.

**Errors:** `ERR-VOTING-WINDOW-OPEN`, `ERR-PROPOSAL-EXECUTED`, `ERR-PROPOSAL-CLOSED`, `ERR-PROPOSAL-NOT-FOUND`.

---

#### `execute-proposal`

```clarity
(define-public (execute-proposal (proposal-id uint)))
```

Executes a finalized, passed proposal by transferring the requested STX from the vault to the designated recipient. Records a disbursement entry for the audit trail. Can only be called after the voting window has closed and `finalize-proposal` has marked the proposal as passed.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The identifier of the proposal to execute |

**Returns:** `(ok true)` on success.

**Errors:** `ERR-VOTING-WINDOW-OPEN`, `ERR-PROPOSAL-EXECUTED`, `ERR-PROPOSAL-CLOSED`, `ERR-PROPOSAL-REJECTED`, `ERR-INSUFFICIENT-FUNDS`, `ERR-PROPOSAL-NOT-FOUND`.

---

#### `cancel-proposal`

```clarity
(define-public (cancel-proposal (proposal-id uint)))
```

Marks a proposal as cancelled, preventing it from being executed. The original proposer or the contract owner may cancel any unexecuted proposal at any time, including during an active voting window.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | The identifier of the proposal to cancel |

**Returns:** `(ok true)` on success.

**Errors:** `ERR-NOT-OWNER`, `ERR-PROPOSAL-EXECUTED`, `ERR-PROPOSAL-CLOSED`, `ERR-PROPOSAL-NOT-FOUND`.

---

### Administration

#### `set-donations-paused`

```clarity
(define-public (set-donations-paused (paused bool)))
```

Activates or deactivates the donation circuit breaker. When paused, both `donate` and `donate-anonymous` will reject all calls. Existing vault balances, proposals, and votes are unaffected. Only callable by the contract owner.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `paused` | `bool` | `true` to pause donations, `false` to resume |

**Returns:** `(ok true)` on success, `ERR-NOT-OWNER` if the caller is not the owner.

---

### Read-Only Queries

#### `get-vault-stats`

```clarity
(define-read-only (get-vault-stats))
```

Returns a snapshot of global vault state.

**Response fields:**

| Field | Type | Description |
|---|---|---|
| `total-donations` | `uint` | Cumulative microSTX donated (including anonymous) |
| `total-disbursed` | `uint` | Cumulative microSTX disbursed via executed proposals |
| `vault-balance` | `uint` | Current spendable vault balance in microSTX |
| `proposal-count` | `uint` | Total proposals ever submitted |
| `member-count` | `uint` | Number of currently active members |
| `total-vote-weight` | `uint` | Sum of all active members' vote weights |
| `donations-paused` | `bool` | Whether the donation circuit breaker is active |

---

#### `get-member-info`

```clarity
(define-read-only (get-member-info (addr principal)))
```

Returns the member record for `addr`, or `none` if the address is not registered.

---

#### `get-proposal`

```clarity
(define-read-only (get-proposal (proposal-id uint)))
```

Returns the full proposal record for the given ID, or `none` if not found.

---

#### `get-vote`

```clarity
(define-read-only (get-vote (proposal-id uint) (voter principal)))
```

Returns the vote record cast by `voter` on `proposal-id`, or `none` if no vote was cast.

---

#### `get-disbursement`

```clarity
(define-read-only (get-disbursement (proposal-id uint)))
```

Returns the disbursement audit record for an executed proposal, or `none` if the proposal has not been executed.

---

#### `get-donation`

```clarity
(define-read-only (get-donation (donor principal) (index uint)))
```

Returns a specific donation record identified by donor address and sequential index.

---

#### `get-donor-donation-count`

```clarity
(define-read-only (get-donor-donation-count (donor principal)))
```

Returns the total number of donations made by `donor`. Indices are zero-based, so valid indices run from `0` to `count - 1`.

---

#### `check-proposal-outcome`

```clarity
(define-read-only (check-proposal-outcome (proposal-id uint)))
```

Computes the current governance outcome of a proposal without modifying state. Useful for off-chain tooling and pre-finalization checks.

**Response fields:**

| Field | Type | Description |
|---|---|---|
| `quorum-met` | `bool` | Whether participation threshold was reached |
| `approved` | `bool` | Whether the proposal would pass if finalized now |
| `total-weight` | `uint` | Total active vote weight in the system |
| `weight-cast` | `uint` | Total weight that has voted on this proposal |
| `votes-for` | `uint` | Weight cast in favor |
| `votes-against` | `uint` | Weight cast against |
| `quorum-threshold-pct` | `uint` | Configured quorum threshold (30) |
| `approval-threshold-pct` | `uint` | Configured approval threshold (51) |

---

#### `is-voting-active`

```clarity
(define-read-only (is-voting-active (proposal-id uint)))
```

Returns `(ok true)` if the proposal's voting window is currently open and the proposal has not been executed or cancelled.

---

#### `get-member-vote-weight`

```clarity
(define-read-only (get-member-vote-weight (addr principal)))
```

Returns `(ok weight)` for the current vote weight of `addr`, or `(ok u0)` if not a member.

---

## Error Reference

| Error Constant | Code | Trigger Condition |
|---|---|---|
| `ERR-NOT-OWNER` | u100 | Caller is not the contract owner |
| `ERR-NOT-MEMBER` | u101 | Caller is not a registered active member |
| `ERR-ALREADY-MEMBER` | u102 | Caller is already registered |
| `ERR-ZERO-AMOUNT` | u103 | Supplied amount is zero |
| `ERR-PROPOSAL-NOT-FOUND` | u104 | No proposal exists with the given ID |
| `ERR-PROPOSAL-ACTIVE` | u105 | Proposal is still within its voting window |
| `ERR-PROPOSAL-CLOSED` | u106 | Proposal is cancelled or already finalized |
| `ERR-ALREADY-VOTED` | u107 | Caller has already voted on this proposal |
| `ERR-QUORUM-NOT-MET` | u108 | Participation threshold was not reached |
| `ERR-PROPOSAL-REJECTED` | u109 | Proposal did not reach the approval threshold |
| `ERR-PROPOSAL-EXECUTED` | u110 | Proposal has already been executed |
| `ERR-INSUFFICIENT-FUNDS` | u111 | Vault balance is below the requested amount |
| `ERR-INVALID-RECIPIENT` | u112 | Recipient address is invalid (e.g., the contract itself) |
| `ERR-VOTING-WINDOW-OPEN` | u113 | Voting window has not yet closed |
| `ERR-INVALID-DURATION` | u114 | Voting period is outside the allowed range |
| `ERR-SELF-VOTE` | u115 | Reserved for self-vote prevention |
| `ERR-ALREADY-REGISTERED` | u116 | Duplicate registration attempt |
| `ERR-DONATION-PAUSED` | u117 | Donations are currently paused by the owner |

---

## Installation

### Prerequisites

- [Node.js](https://nodejs.org/) v18 or later
- [Clarinet](https://github.com/hirosystems/clarinet) v2 or later

### Install Clarinet

**macOS (Homebrew)**

```bash
brew install clarinet
```

**Linux / WSL (pre-built binary)**

```bash
curl -L https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64-glibc.tar.gz \
  | tar -xz -C /usr/local/bin
```

**Verify installation**

```bash
clarinet --version
```

### Project setup

```bash
# Create a new Clarinet project
clarinet new aidvault
cd aidvault

# Create the contract file
clarinet contract new aid-vault
```

Copy the AidVault contract source into `contracts/aid-vault.clar`, replacing the generated placeholder.

---

## Running Tests

Clarinet ships with a built-in test harness powered by Deno.

```bash
# Check the contract for syntax and type errors
clarinet check

# Launch the interactive REPL with the contract loaded
clarinet console

# Run the unit test suite (place test files in tests/)
clarinet test
```

### Example REPL session

```clarity
;; Register as a member
(contract-call? .aid-vault register-member)

;; Donate 10 STX (10_000_000 microSTX)
(contract-call? .aid-vault donate u10000000 "Initial contribution")

;; Check your vote weight
(contract-call? .aid-vault get-member-vote-weight tx-sender)

;; Submit a proposal (144-block voting window)
(contract-call? .aid-vault submit-proposal
  'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM
  u5000000
  "Emergency Food Relief"
  "Fund immediate food distribution in district 4."
  u144)

;; Vote in favor of proposal 1
(contract-call? .aid-vault vote u1 true)

;; Preview outcome without finalizing
(contract-call? .aid-vault check-proposal-outcome u1)
```

---

## Deployment

### Testnet (Stacks testnet)

1. **Configure your deployer wallet.** Add your mnemonic to `settings/Testnet.toml`:

   ```toml
   [network]
   name = "testnet"

   [accounts.deployer]
   mnemonic = "your twenty four word mnemonic phrase here"
   ```

2. **Fund your testnet wallet** using the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

3. **Deploy the contract:**

   ```bash
   clarinet deployments apply --devnet         # local devnet
   clarinet deployments apply --testnet        # public testnet
   ```

   Clarinet generates deployment plans under `deployments/`. Review `deployments/default.devnet-plan.yaml` before applying.

4. **Verify deployment** in the [Hiro Explorer](https://explorer.hiro.so/?chain=testnet) by searching for your deployer address.

### Mainnet

> Exercise caution. Mainnet deployments are irreversible and involve real STX.

1. Update `settings/Mainnet.toml` with your mainnet deployer mnemonic.
2. Ensure the deployer wallet holds enough STX to cover deployment fees.
3. Deploy:

   ```bash
   clarinet deployments apply --mainnet
   ```

### Post-deployment checklist

- [ ] Confirm `CONTRACT-OWNER` resolves to the intended deployer address.
- [ ] Call `get-vault-stats` to verify initial state (all counters at zero, `donations-paused` is `false`).
- [ ] Register the deployer as a member with `register-member` if governance participation is required.
- [ ] Document the deployed contract address for front-end integration.

---

## Security Considerations

- **Weight cap** - Individual vote weight is capped at 10,000 units regardless of donation size. This preserves a meaningful governance role for smaller donors.
- **Reentrancy** - Clarity's execution model does not permit reentrancy; each public function completes atomically.
- **Integer overflow** - All arithmetic uses Clarity's native checked unsigned integers. Operations that would underflow abort the transaction.
- **Permissionless finalization** - `finalize-proposal` and `execute-proposal` are intentionally open to all callers to prevent the owner from blocking legitimate disbursements.
- **Circuit breaker scope** - `set-donations-paused` only affects new inflows. Existing vault funds and in-flight proposals continue to operate normally.
- **Member deactivation** - Deactivated members retain their historical records, preserving the on-chain audit trail, but lose all governance rights immediately.
- **Recipient validation** - A proposal cannot name the contract itself as the recipient, preventing self-dealing fund locks.

---

## License

This project is released under the MIT License. See `LICENSE` for details.