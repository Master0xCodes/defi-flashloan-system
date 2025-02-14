# Phase 1: The FLARBTEST Era

*Learning Solidity by Iterating 8 Times (Late 2023 – Mid 2024)*

## How It Started

I started learning Solidity in August 2023 with a specific goal: build a flash loan arbitrage contract that could profit from price differences between Uniswap and SushiSwap. I didn't have a computer science background — I learned by reading other people's contracts on Etherscan, working through Remix IDE tutorials, and systematically iterating on my own code. Each version tackled a specific limitation I'd run into with the previous one.

The FLARBTEST series was my learning lab. I named it FLARBTEST because it was a flash loan arbitrage test — the name stuck.

## The Iteration Arc

| Version | Lines | Contract Name | Key Change |
|---------|-------|--------------|------------|
| FLARBTEST2 | 126 | `Arbitrage` | Starting point: Balancer V2 flash loan, Uniswap V2 + SushiSwap, Ownable |
| FLARBTEST3 | 130 | `OptimizedArbitrage` | Added Pausable, events, withdraw functions, vault as constructor param |
| FLARBTEST4 | 181 | `OptimizedArbitrage` | Inline interfaces, try/catch error handling, executeArbitrage self-call |
| FLARBTEST5 | 279 | `OptimizedArbitrage` | Slippage tolerance, execution delay, profitability checks, pending trades |
| FLARBTEST6 | 313 | `OptimizedArbitrage` | ReentrancyGuard, configurable parameters with bounds checking |
| FLARBTEST7 | 339 | `OptimizedArbitrage` | Custom errors, calldata optimization, _ensureApproval with max approval |
| FLARBTEST8 | 196 | `OptimizedArbitrage` | Major refactor: stripped delayed execution, back to direct trades |
| FLARB8DPLY | 217 | `OptimizedArbitrage` | Deployment version: added mutable router/vault addresses |

## What Changed at Each Step

### FLARBTEST2 → FLARBTEST3 (126 → 130 lines)

The first iteration was almost trivial in diff size but significant in approach. I renamed the contract from `Arbitrage` to `OptimizedArbitrage`, added OpenZeppelin's `Pausable` modifier, and changed the Balancer vault from a hardcoded `constant` to an `immutable` constructor parameter. I added `TradeExecuted`, `Withdrawn`, and `ETHWithdrawn` events for on-chain logging. Most importantly, I added `withdrawToken()`, `withdrawETH()`, `pause()`, `unpause()`, and a `receive()` fallback — the basic lifecycle functions every production contract needs. The license also changed from UNLICENSED to MIT.

### FLARBTEST3 → FLARBTEST4 (130 → 181 lines)

This was the version where I started thinking about failure modes. I defined the `IFlashLoanRecipient` and `IBalancerVault` interfaces inline instead of importing them, which gave me explicit control over the interface contract. The big addition was `try/catch` around the flash loan call in `executeTrade()` — if the flash loan reverted, it would emit a `TradeFailed` event instead of losing the entire transaction gas. I also extracted the swap logic into a separate `executeArbitrage()` function that the contract calls on itself (`this.executeArbitrage(...)`) — a pattern that provides an additional try/catch boundary. Events got more granular: `SwapExecuted`, `FlashLoanReceived`, `ContractDeployed`, `ETHReceived`.

### FLARBTEST4 → FLARBTEST5 (181 → 279 lines)

The biggest single jump in complexity. I added a `SLIPPAGE_TOLERANCE` constant (50 basis points / 0.5%), an `EXECUTION_DELAY` (2 blocks), and a `minProfitThreshold`. The `executeTrade()` function no longer fired the flash loan immediately — instead, it computed a trade hash, stored it in a `pendingTrades` mapping, and required `executeDelayedTrade()` to be called after the delay elapsed. I added `checkProfitability()` using `getExpectedOutput()` to simulate the round-trip before committing. Router addresses became updateable with `updateRouter()`. The swap functions now returned `uint256` amounts and used `_calculateMinAmountOut()` with slippage tolerance.

### FLARBTEST5 → FLARBTEST6 (279 → 313 lines)

Added OpenZeppelin's `ReentrancyGuard` with `nonReentrant` on both trade functions. Made the previously-constant parameters configurable: `slippageTolerance` (with `MAX_SLIPPAGE_TOLERANCE` of 10%), `executionDelay` (bounded between 1-100 blocks), and a new `maxFlashLoanAmount` cap. Each setter had its own event. The contract was getting defensive — I was thinking about what could go wrong if the bot sent bad parameters.

### FLARBTEST6 → FLARBTEST7 (313 → 339 lines)

A gas optimization pass. I switched from `require` strings to custom errors (`Unauthorized`, `InvalidRouter`, `TradeNotProfitable`, etc.) — these save deployment gas because error strings aren't stored in bytecode. Changed `receiveFlashLoan` parameters from `memory` to `calldata`. Added an `_ensureApproval` function that checks the current allowance before approving, and approves to `type(uint256).max` instead of the exact amount — saving gas on repeated approvals to the same router. Added a low-level `_balanceOf` using `staticcall` to avoid overhead. Used `unchecked` blocks where overflow was impossible.

### FLARBTEST7 → FLARBTEST8 (339 → 196 lines)

The refactor. I realized the pending trade / execution delay pattern was over-engineered for my use case — it added complexity without meaningful front-running protection because the delay was only 2 blocks. I stripped it all out: no more `pendingTrades` mapping, no `executeDelayedTrade`, no execution delay. Back to direct `executeTrade()` → `flashLoan()` → profit. Removed `ReentrancyGuard`. Renamed `IBalancerVault` back to `IVault`. Replaced `withdrawToken/withdrawETH` with `withdrawProfit/withdrawAllProfit` that include balance checks. The contract went from 339 lines down to 196 — smaller than FLARBTEST5 but with the important stuff: try/catch, slippage protection, profit threshold, and the self-call pattern.

### FLARBTEST8 → FLARB8DPLY (196 → 217 lines)

Deployment preparation. The vault and routers changed from `immutable` to `public` (mutable) — I could update them without redeploying. Added `updateVaultAddress()`, `updateUniswapRouterAddress()`, and `updateSushiswapRouterAddress()` with zero-address checks and events. The pragma version bumped from `^0.8.10` to `^0.8.20`. Otherwise identical to FLARBTEST8.

## The Key Insight

I kept adding features through v6, then realized the contract was bloated. v7 was a gas optimization pass that made me look harder at what was actually running on-chain vs. what could be handled by the bot. The deployed version was smaller than v5 but more capable — it had error handling, slippage protection, and profit thresholds without the execution delay complexity that added gas cost and code surface for no real benefit.

The arc — grow, grow, grow, then strip back — taught me that the first instinct to add features needs to be balanced against the cost of deploying and executing those features on mainnet.

## Result

Deployed OptimizedArbitrage to Ethereum mainnet. Verified on Etherscan at [`0x468a785aa0f4f23aab8fc76a4ece08be6a9e8edf`](https://etherscan.io/address/0x468a785aa0f4f23aab8fc76a4ece08be6a9e8edf).

→ Full Phase 1 repository: [defi-flash-arbitrage](https://github.com/Master0xCodes/defi-flash-arbitrage)
