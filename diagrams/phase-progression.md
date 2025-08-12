# Phase Progression

## Side-by-Side Architecture Comparison

```
Phase 1 (FLARBTEST)          Phase 2 (BOSSFL)             Phase 3 (17 Series)
═══════════════════          ════════════════════          ═════════════════════

┌──────────────────┐         ┌──────────────────┐         ┌──────────────────┐
│    Bot Script    │         │  Bot Variant 1-4 │         │  Scanner Modules │
│  (single file)   │         │  (4 architectures)│         │  (per-DEX)       │
│                  │         │                  │         │                  │
│ • Price check    │         │ • Price discovery│         │ • UniV2 scanner  │
│ • Call contract  │         │ • Struct builder │         │ • UniV3 scanner  │
│                  │         │ • Gas estimation │         │ • Sushi scanner  │
│                  │         │                  │         │ • Route builder  │
└────────┬─────────┘         └────────┬─────────┘         │ • callStatic sim │
         │                            │                   └────────┬─────────┘
         │ executeTrade()             │ executeArbitrage()          │
         │ (4 params)                │ (struct)                   │ executeArbitrageOpportunity()
         │                            │                            │ (SwapStep[] + FlashSource)
         ▼                            ▼                            ▼
┌──────────────────┐         ┌──────────────────┐         ┌──────────────────┐
│    Contract      │         │    Contract      │         │    Contract      │
│  (monolithic)    │         │  (struct-based)  │         │  (generic exec)  │
│                  │         │                  │         │                  │
│ Flash Loan:      │         │ Flash Loan:      │         │ Flash Loan:      │
│  • Balancer only │         │  • Balancer only │         │  • Balancer V2   │
│                  │         │                  │         │  • Uniswap V3    │
│ Swaps:           │         │ Swaps:           │         │                  │
│  • UniV2         │         │  • UniV2         │         │ Swaps:           │
│  • SushiV2       │         │  • SushiV2       │         │  • UniV2         │
│                  │         │                  │         │  • SushiV2       │
│ Strategy:        │         │ Strategy:        │         │  • UniV3         │
│  • In contract   │         │  • In bot/struct │         │  • Balancer V2   │
│  • _startOnUni   │         │  • path arrays   │         │                  │
│    bool only     │         │  • min amounts   │         │ Strategy:        │
│                  │         │                  │         │  • In bot        │
│ Validation:      │         │ Validation:      │         │  • SwapStep[]    │
│  • None          │         │  • Extensive     │         │  • Any # of hops │
│                  │         │  • On-chain      │         │  • Any DEX combo │
│ Safety:          │         │                  │         │                  │
│  • require only  │         │ Safety:          │         │ Validation:      │
│                  │         │  • Pausable      │         │  • Off-chain     │
│                  │         │  • ReentrancyGuard│        │  • callStatic    │
│                  │         │  • Gas price caps │         │                  │
│                  │         │  • Custom errors │         │ Safety:          │
│                  │         │                  │         │  • Lean executor │
│                  │         │                  │         │  • No pause      │
│                  │         │                  │         │  • No reentrancy │
└──────────────────┘         └──────────────────┘         └──────────────────┘

Deploy gas: ~low              Deploy gas: HIGH              Deploy gas: LOW
(simple bytecode)            (all validation in            (validation removed,
                              bytecode)                     enums are cheap)
```

## What Changed Between Phases

### Phase 1 → Phase 2

**Added:**
- `ArbitrageOpportunity` struct (decoupled strategy from contract)
- `_safeApprove` pattern (handles USDT-style tokens)
- Pause mechanism and emergency withdraw
- Reentrancy protection
- Gas price awareness (`block.basefee`, `tx.gasprice`)
- Comprehensive parameter validation
- Custom errors
- Ownership transfer
- 4 parallel bot architectures

**Removed:**
- Hardcoded vault address (BOSSFL kept it, but it's a known constant)
- Simple `approve()` calls (replaced with `_safeApprove`)

**Why:** Phase 1's contract was a prototype — no error handling, no access to change parameters without redeploying. Production use required the ability to pause, withdraw stuck tokens, and validate inputs. The struct pattern was the key insight: let the bot own the strategy, let the contract be a safe executor.

### Phase 2 → Phase 3

**Added:**
- `DEX` enum (UniswapV2, SushiswapV2, UniswapV3, BalancerV2)
- `SwapStep[]` configurable routing
- `FlashSource` enum (Balancer, UniswapV3)
- Uniswap V3 swap support (exactInputSingle, exactInput, exactOutputSingle, exactOutput)
- Uniswap V3 flash swap support (`IUniswapV3FlashCallback`)
- Balancer V2 swap support (not just flash loans)
- `UniV3SwapData` struct for structured V3 parameters
- `BatchApproval` for gas-efficient bulk approvals
- NatSpec documentation throughout

**Removed:**
- `paused` state variable and `whenNotPaused` modifier
- Reentrancy guard
- On-chain gas price validation
- On-chain profitability checks
- On-chain deadline enforcement (moved to DEX-level deadline in extraData)
- Named struct fields for trade parameters (replaced with generic `SwapStep[]` + `extraData`)

**Why:** Phase 2 proved that on-chain validation was redundant when the bot could simulate the entire transaction with `callStatic` before submitting. Every `require` statement in the contract that duplicated a check the bot already performed was wasted deployment gas and execution gas. Phase 3 moved all validation off-chain and made the contract a pure executor — flexible enough to handle any route without redeployment.

### The Cost of Each Approach

| Metric | Phase 1 | Phase 2 | Phase 3 |
|--------|---------|---------|---------|
| Max deployment gas | Low | 0.028 ETH | 0.005 ETH |
| DEXs supported | 2 | 2 | 4 |
| Flash loan sources | 1 | 1 | 2 |
| Adding a new DEX | Redeploy | Redeploy | Bot change only |
| Adding a new route | Redeploy | Bot struct change | Bot SwapStep[] change |
| On-chain safety | None | Maximum | Minimal (by design) |
| Strategy flexibility | None | Path-configurable | Fully configurable |
