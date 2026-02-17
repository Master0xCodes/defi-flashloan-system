# System Architecture

## Full Pipeline

```
┌─────────────────────────────────────────────────────────────────────┐
│                     PRICE DISCOVERY LAYER                           │
│                                                                     │
│  ┌──────────┐  ┌──────────┐  ┌───────────┐  ┌──────────┐          │
│  │Uniswap V2│  │Uniswap V3│  │ SushiSwap │  │Balancer  │          │
│  │  Pairs   │  │  Pools   │  │   Pairs   │  │  Pools   │          │
│  └────┬─────┘  └────┬─────┘  └─────┬─────┘  └────┬─────┘          │
│       │              │              │              │                 │
│       └──────────────┴──────────────┴──────────────┘                │
│                          │                                          │
│          (WebSocket streams / block polling / 0x quotes)            │
└──────────────────────────┼──────────────────────────────────────────┘
                           │
                           ▼
┌──────────────────────────────────────────────────────────────────────┐
│                   OPPORTUNITY DETECTION                              │
│                                                                      │
│  ┌─────────────────┐    ┌─────────────────┐    ┌─────────────────┐  │
│  │ Spread Calc     │───▶│ Profitability   │───▶│ callStatic      │  │
│  │ (cross-DEX      │    │ Simulation      │    │ Dry Run         │  │
│  │  price delta)   │    │ (gas + fees)    │    │ (revert check)  │  │
│  └─────────────────┘    └─────────────────┘    └────────┬────────┘  │
└──────────────────────────────────────────────────────────┼──────────┘
                                                           │
                                                           ▼
┌──────────────────────────────────────────────────────────────────────┐
│                 SMART CONTRACT EXECUTION LAYER                       │
│                                                                      │
│  ┌─────────────────────────────────────────────────────────────┐    │
│  │              Flash Loan Source (choose one)                  │    │
│  │  ┌───────────────────┐    ┌───────────────────────────┐     │    │
│  │  │ Balancer V2 Vault │ OR │ Uniswap V3 Pool Flash     │     │    │
│  │  │ (IFlashLoanRecip.)│    │ (IUniswapV3FlashCallback) │     │    │
│  │  └─────────┬─────────┘    └─────────────┬─────────────┘     │    │
│  └────────────┼────────────────────────────┼───────────────────┘    │
│               │                            │                         │
│               └────────────┬───────────────┘                         │
│                            ▼                                         │
│  ┌─────────────────────────────────────────────────────────────┐    │
│  │              Multi-DEX Swap Route                           │    │
│  │  SwapStep[0] ──▶ SwapStep[1] ──▶ ... ──▶ SwapStep[N]      │    │
│  │  (enum DEX, tokenIn, tokenOut, amountIn, extraData)         │    │
│  └──────────────────────────┬──────────────────────────────────┘    │
│                             │                                        │
│                             ▼                                        │
│  ┌─────────────────────────────────────────────────────────────┐    │
│  │              Repay Flash Loan + Capture Profit              │    │
│  │  transfer(vault, borrowedAmount + fee)                      │    │
│  │  transfer(owner, remainingBalance)                          │    │
│  └─────────────────────────────────────────────────────────────┘    │
└──────────────────────────────────────────────────────────────────────┘
                             │
                             ▼
┌──────────────────────────────────────────────────────────────────────┐
│                        SETTLEMENT                                    │
│                                                                      │
│  Profit captured to owner wallet ──▶ Loop back for next opportunity  │
└──────────────────────────────────────────────────────────────────────┘
```

## How Each Phase Maps to the Architecture

### Phase 1: Monolithic

Everything was coupled into a single contract and a single bot script. The contract handled the flash loan callback, performed exactly two hardcoded swaps (Uniswap V2 ↔ SushiSwap V2), and sent profit to the owner. The bot script scanned prices and called `executeTrade()`. No separation of concerns — the contract dictated the strategy, and the bot was just a trigger.

**Architecture at Phase 1:**
```
[Bot Script] ──executeTrade()──▶ [Single Contract]
                                   ├── Balancer flash loan
                                   ├── Swap A (Uniswap V2)
                                   ├── Swap B (SushiSwap V2)
                                   ├── Repay loan
                                   └── Send profit
```

The contract name `Arbitrage` literally described everything it did. The swap direction (`_startOnUniswap` bool) was the only configurable parameter. The path was always a 2-token array. There was no validation, no error handling, no pause mechanism.

### Phase 2: Separated Bots from Contracts

The BOSSFL contract introduced the `ArbitrageOpportunity` struct — a data object that the bot constructed off-chain and passed to the contract. This meant the bot now owned the strategy: it decided the token pair, the paths (including multi-hop), min output amounts, deadlines, and gas price caps. The contract just executed.

I built 4 bot variants to test different price discovery approaches:
- **WebSocket bot:** subscribed to pending transactions and new blocks
- **Block listener:** polled at each new block for price deltas
- **0x aggregator bot:** used 0x API quotes as a pricing oracle
- **Multicall bot:** batched price reads into a single RPC call

**Architecture at Phase 2:**
```
[Bot Variant 1..4]           [BOSSFL Family Contracts]
  ├── Price discovery     ──▶  ├── ArbitrageOpportunity struct
  ├── Spread calculation       ├── Balancer flash loan
  ├── Gas estimation           ├── _swapOnUniswap / _swapOnSushiswap
  └── Struct construction      ├── Gas price validation
                               ├── Repay + profit transfer
                               └── Emergency withdraw
```

The trade-off: the contracts got more complex (THEFINALBOSSFL had gas price caps, priority fee multipliers, deadline enforcement, reentrancy guards) because they needed to be defensive against bad bot inputs. The Nov 8 redeployment of THEFINALBOSSFL was a direct result of this — a bug in the struct validation logic required a new contract.

### Phase 3: Fully Modular

SURVIVOR17 and DEFIARB17 completed the separation. The `SwapStep[]` array pattern means the contract doesn't know the route in advance — it just iterates over steps and calls `_swap()` with whatever DEX enum and parameters each step specifies. The contract is a generic swap executor with flash loan bootstrapping.

**Architecture at Phase 3:**
```
[Scanner Modules]            [Executor Contract]
  ├── UniV2 scanner           ├── FlashSource enum (Balancer | UniswapV3)
  ├── UniV3 scanner           ├── DEX enum (UniV2, SushiV2, UniV3, BalancerV2)
  ├── Sushi scanner           ├── SwapStep[] loop
  ├── Balancer scanner        ├── Per-DEX swap routing
  └── Opportunity builder     ├── Flash loan callback (Balancer OR V3)
                              └── Repay + profit
```

The dual flash loan source was the key innovation. SURVIVOR17 implements both `IFlashLoanRecipient` (Balancer) and `IUniswapV3FlashCallback` (Uniswap V3) in one contract. DEFIARB17 formalized this with the `FlashSource` enum, routing `executeArbitrageOpportunity()` to either `_initiateBalancerFlash()` or `_initiateUniswapV3Flash()`.

## Trade-Offs at Each Phase

| Decision | Phase 1 | Phase 2 | Phase 3 |
|----------|---------|---------|---------|
| **Swap routing** | Hardcoded 2 DEXs | Hardcoded 2 DEXs with paths | Enum-based, 4 DEXs |
| **Flash loan source** | Balancer only | Balancer only | Balancer + Uniswap V3 |
| **Strategy location** | In contract | In bot (struct) | In bot (SwapStep[]) |
| **Validation** | None | Extensive on-chain | Off-chain (callStatic) |
| **Gas cost** | Low | High (validation overhead) | Low (stripped on-chain checks) |
| **Flexibility** | None | Path-configurable | Fully configurable |

## Why Monolithic → Modular Was a Journey

I didn't start with a modular design because I didn't know where the seams were. In Phase 1, everything felt like one thing — "do an arbitrage." Phase 2 revealed that the bot and contract have fundamentally different concerns: the bot is about speed and information, the contract is about atomicity and safety. Phase 3 took the next step: the contract doesn't even need to know which DEXs exist — it just follows the `SwapStep[]` instructions.

The honest engineering reason is that I couldn't have designed Phase 3 first. I needed to build the monolith, hit its limits, then extract the modules. Every abstraction in DEFIARB17 — the `FlashSource` enum, the `DEX` enum, the `SwapStep` struct, the `UniV3SwapData` struct — exists because I ran into a concrete problem in an earlier phase that required it.
