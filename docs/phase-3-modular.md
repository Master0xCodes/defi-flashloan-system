# Phase 3: The 17 Series — Modular Design

*Dual Flash Sources and Gas Optimization (January 2025)*

## The Shift to Modular

After Phase 2, I had a working system — contracts deployed, bots running, real mainnet experience. But the architecture had a ceiling. The BOSSFL contracts hardcoded two DEXs (Uniswap V2 and SushiSwap V2), so adding Uniswap V3 or Balancer swaps meant rewriting and redeploying the contract. The `ArbitrageOpportunity` struct had 17 fields because every possible parameter was a named field. I needed a design where the contract didn't need to know the trade strategy in advance.

The 17 Series was my answer. The name came from an internal project numbering — the "17" stuck and became part of the contract identities.

## LIBERATOR17 — The Bridge (367 lines)

LIBERATOR17 was a transitional contract. It kept the BOSSFL-era `ArbitrageOpportunity` struct architecture (same fields: token0, token1, tokenToBorrow, paths, amounts, gas parameters) but replaced every `require` statement with custom errors. Custom errors like `TransferFailed`, `InsufficientProfit`, `GasPriceExceeded`, `InvalidPathLength`, `DeadlineExpired`, and `UnprofitableArbitrage` saved gas and made debugging cleaner.

It also extracted path validation into a standalone `validatePath()` function that checked length, start/end tokens, and zero addresses. The modifiers switched from `require` to `if/revert`: `if (msg.sender != owner) revert NotOwner()` instead of `require(msg.sender == owner, "Not owner")`.

LIBERATOR17 proved I could maintain the BOSSFL feature set at lower gas cost through custom errors, but it didn't solve the fundamental inflexibility of the struct.

## SURVIVOR17 — Dual Flash Source Architecture (557 lines)

SURVIVOR17 was the architectural breakthrough. Two innovations defined it:

### 1. Dual Flash Loan Sources

SURVIVOR17 implements both `IFlashLoanRecipient` (Balancer V2) and `IUniswapV3FlashCallback` (Uniswap V3) in a single contract. This means one deployed contract can borrow from either Balancer's vault or any Uniswap V3 pool — doubling the available liquidity for flash loans.

The Balancer path works through `executeArbitrage()` → `balancerVault.flashLoan()` → `receiveFlashLoan()`. The Uniswap V3 path works through `executeV3FlashSwap()` → `pool.flash()` → `uniswapV3FlashCallback()`. Both callbacks execute the same swap logic.

### 2. The SwapStep[] Pattern

Instead of a monolithic struct with named fields for every parameter, SURVIVOR17 uses a `SwapStep[]` array:

```solidity
struct SwapStep {
    DEX dex;        // UniswapV2, SushiswapV2, UniswapV3, BalancerV2
    address tokenIn;
    address tokenOut;
    uint256 amountIn; // 0 => use currentBalance
    bytes extraData;  // DEX-specific parameters
}
```

The contract iterates over steps and routes each one through `_swap()`, which dispatches to the correct DEX-specific function based on the enum. The `extraData` field is opaque to the routing logic — each DEX function decodes its own parameters. For Uniswap V2, it's an optional `address[]` path for multi-hop. For Uniswap V3, 3 bytes means a single `uint24` fee for single-hop, anything longer is treated as a multi-hop path.

This pattern eliminated the need to redeploy for new strategies. The bot constructs whatever route it wants — any number of steps, any combination of DEXs — and the contract just executes them in order.

### 3. Design Decisions

- **No on-chain validation.** No slippage checks, no min amounts, no gas price caps, no deadline enforcement (beyond the DEX-level `block.timestamp + 1200`). All of that moved to the bot's `callStatic` dry run.
- **`_safeApprove` with max approval.** If the current allowance is less than needed, reset to 0, then approve `type(uint256).max`. This means the first trade for any token/router pair pays the approval gas, but all subsequent trades skip it.
- **Constructor takes explicit addresses.** Owner, Uniswap V2 router, SushiSwap V2 router, Uniswap V3 router — all as constructor parameters. The Balancer vault address is still hardcoded to the mainnet address.

## The 6 SURVIVOR17 Iterations

The `evolution/` directory contains the intermediate versions:

| File | Lines | Key Changes |
|------|-------|-------------|
| `coolbeans.sol` | 601 | First SURVIVOR17 draft. Introduced `DEX` enum, `SwapStep` struct, `_swap()` routing, per-DEX swap functions (UniV2, SushiV2, UniV3, BalancerV2), Uniswap V3 flash swap support. No `FlashSource` enum yet. |
| `TEST 2.sol` | 530 | Added `UniV3SwapKind` enum (ExactInputSingle, ExactInputMulti, ExactOutputSingle, ExactOutputMulti) for structured V3 swap dispatch. Shorter than coolbeans due to removing some redundant code. Still no `FlashSource` enum. |
| `almost.sol` | 676 | Added `FlashSource` enum (Balancer, UniswapV3) and `TransferHelper` import. The ArbitrageOpportunity struct gained `flashSource` and `flashData` fields, making the flash loan source configurable. Largest evolution file due to supporting both flash paths with TransferHelper overhead. |
| `brussin.sol` | 768 | Continued `FlashSource` + `TransferHelper` approach. Expanded V3 swap handling with the `UniV3SwapData` struct. Most lines in the evolution series at this point due to all V3 swap variants being fully fleshed out. |
| `Flashenums.sol` | 813 | Named "SURVIVOR17" but functionally the DEFIARB17 precursor. Removed `TransferHelper` import (replaced with manual `_safeApprove`). Cleaned up the `FlashSource` routing. Added `NatSpec` documentation comments throughout. Same line count as the final DEFIARB17. |
| `Closer.sol` | 813 | Renamed the contract from `SURVIVOR17` to `DEFIARB17`. This is the exact transition point — the contract that became DEFIARB17. Same structure as Flashenums but with the new name and refined NatSpec comments. |

The evolution shows a clear arc: start with the core pattern (coolbeans), add V3 swap sophistication (TEST 2), make the flash source configurable (almost/brussin), clean up and document (Flashenums), then rename for deployment (Closer → DEFIARB17).

## DEFIARB17 — Gas-Optimized Final Form (813 lines)

DEFIARB17 is the culmination of the entire project. Key technical features:

- **`FlashSource` enum** routes `executeArbitrageOpportunity()` to either `_initiateBalancerFlash()` or `_initiateUniswapV3Flash()`
- **`UniV3SwapData` struct** enables all four V3 swap modes (ExactInputSingle, ExactInputMulti, ExactOutputSingle, ExactOutputMulti) through a single `swapUniswapV3()` function
- **`batchSetMaxApprovals()`** — a new function that takes `BatchApproval[]` (token/spender pairs) and sets max approvals in bulk. This saves gas on the first trade by pre-approving all routers for all commonly-used tokens
- **No `paused` state** — the contract doesn't have a pause mechanism, saving a storage slot and the modifier check on every call
- **V3 flash callback handles both token0 and token1** — the callback inspects `amount0 > 0` to determine which token was borrowed and which fee applies, making it flexible for any pool

## The Gas Optimization Story

SURVIVOR17 deployed on January 7 at 0.01454 ETH. One week later, DEFIARB17 deployed on January 14 at 0.00565 ETH — a **61% reduction** in deployment gas.

Where did the savings come from?

1. **Removed `paused` state variable and `whenNotPaused` modifier** — every function that had this modifier saved gas on both deployment and execution
2. **Removed reentrancy guard** — DEFIARB17 relies on the flash loan mechanism itself being atomic (you can't re-enter a flash loan callback)
3. **Structured swap data** — the `UniV3SwapData` struct enables single-pass decoding instead of nested conditionals
4. **Consolidated flash initiation** — `executeArbitrageOpportunity()` is a single entry point vs. SURVIVOR17's separate `executeArbitrage()` and `executeV3FlashSwap()`

Despite being 813 lines (256 more than SURVIVOR17), DEFIARB17 compiles to less bytecode because many of those lines are NatSpec documentation comments (which don't affect bytecode) and the actual logic is tighter.

→ Full Phase 3 repository: [defi-scanner-toolkit](https://github.com/Master0xCodes/defi-scanner-toolkit)
