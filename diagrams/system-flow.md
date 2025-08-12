# System Flow Diagram

## Complete Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                         OFF-CHAIN: BOT INFRASTRUCTURE                       │
│                                                                             │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                     PRICE DISCOVERY                                  │   │
│  │                     (Phase 1 introduced, Phase 2 expanded)           │   │
│  │                                                                      │   │
│  │  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐  ┌───────────┐  │   │
│  │  │ Uniswap V2  │  │ Uniswap V3  │  │  SushiSwap  │  │ Balancer  │  │   │
│  │  │ getAmounts() │  │   quoter    │  │ getAmounts() │  │  pools    │  │   │
│  │  └──────┬──────┘  └──────┬──────┘  └──────┬──────┘  └─────┬─────┘  │   │
│  │         │                │                │               │         │   │
│  │         └────────────────┴────────────────┴───────────────┘         │   │
│  └──────────────────────────────┬───────────────────────────────────────┘   │
│                                 │                                           │
│                                 ▼                                           │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                  OPPORTUNITY DETECTION                               │   │
│  │                  (Phase 2 formalized)                                │   │
│  │                                                                      │   │
│  │  Price A (DEX₁)  vs  Price B (DEX₂)                                │   │
│  │         │                     │                                      │   │
│  │         └───── Spread > 0? ───┘                                      │   │
│  │                    │                                                  │   │
│  │                    ▼                                                  │   │
│  │         Gas estimation (tx.gasprice × estimatedGas)                  │   │
│  │                    │                                                  │   │
│  │                    ▼                                                  │   │
│  │         Spread - Gas - Fees > minProfit?                             │   │
│  │                    │                                                  │   │
│  │               Yes  │  No → skip                                      │   │
│  │                    ▼                                                  │   │
│  │         callStatic dry run (simulate full tx)                        │   │
│  │                    │                                                  │   │
│  │              Reverts? → skip                                         │   │
│  │              Returns? → execute                                      │   │
│  └──────────────────────────────┬───────────────────────────────────────┘   │
│                                 │                                           │
│                                 ▼                                           │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                  ROUTE CONSTRUCTION                                  │   │
│  │                  (Phase 3 introduced SwapStep[])                     │   │
│  │                                                                      │   │
│  │  Build SwapStep[] array:                                            │   │
│  │    Step 0: { DEX: UniV2, WETH→USDC, 0, "" }                       │   │
│  │    Step 1: { DEX: SushiV2, USDC→WETH, 0, "" }                     │   │
│  │                                                                      │   │
│  │  Choose FlashSource:                                                │   │
│  │    Balancer → encode(tokenAddrs[], amounts[])                       │   │
│  │    UniswapV3 → encode(poolAddr, amount0, amount1)                   │   │
│  └──────────────────────────────┬───────────────────────────────────────┘   │
└─────────────────────────────────┼───────────────────────────────────────────┘
                                  │
                                  │  tx: executeArbitrageOpportunity(opportunity)
                                  │
┌─────────────────────────────────┼───────────────────────────────────────────┐
│                         ON-CHAIN: SMART CONTRACT                            │
│                                                                             │
│                                 ▼                                           │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                FLASH LOAN INITIATION                                 │   │
│  │                (Phase 1: Balancer only → Phase 3: Balancer + V3)     │   │
│  │                                                                      │   │
│  │  if FlashSource == Balancer:                                        │   │
│  │      balancerVault.flashLoan(this, tokens, amounts, data)           │   │
│  │  else if FlashSource == UniswapV3:                                  │   │
│  │      pool.flash(this, amount0, amount1, data)                       │   │
│  └──────────────────────────────┬───────────────────────────────────────┘   │
│                                 │                                           │
│                                 ▼  (callback from vault/pool)               │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                SWAP EXECUTION LOOP                                   │   │
│  │                (Phase 1: hardcoded → Phase 3: SwapStep[] loop)       │   │
│  │                                                                      │   │
│  │  for each step in SwapStep[]:                                       │   │
│  │      amountIn = (step.amountIn == 0) ? currentBalance : step.amount │   │
│  │      _safeApprove(tokenIn, router, amountIn)                        │   │
│  │                                                                      │   │
│  │      if step.dex == UniswapV2:                                      │   │
│  │          → uniswapV2Router.swapExactTokensForTokens(...)            │   │
│  │      else if step.dex == SushiswapV2:                               │   │
│  │          → sushiswapV2Router.swapExactTokensForTokens(...)          │   │
│  │      else if step.dex == UniswapV3:                                 │   │
│  │          → uniswapV3Router.exactInputSingle/exactInput(...)         │   │
│  │      else if step.dex == BalancerV2:                                │   │
│  │          → balancerVault.swap(...)                                   │   │
│  │                                                                      │   │
│  │      currentBalance = amountOut                                      │   │
│  └──────────────────────────────┬───────────────────────────────────────┘   │
│                                 │                                           │
│                                 ▼                                           │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                SETTLEMENT                                            │   │
│  │                                                                      │   │
│  │  1. token.transfer(vault/pool, borrowedAmount + fee)  ← repay loan  │   │
│  │  2. profit = currentBalance - totalRepayment                        │   │
│  │  3. token.transfer(owner, profit)                     ← capture     │   │
│  │                                                                      │   │
│  │  emit ArbitrageExecuted(flashSource, token, amount, profit)         │   │
│  └──────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
                                  │
                                  ▼
                         Loop back to Price Discovery
```

## Component Origins by Phase

| Component | Phase Introduced | Notes |
|-----------|-----------------|-------|
| Balancer V2 flash loan | Phase 1 | Present since FLARBTEST2 |
| Uniswap V2 swap | Phase 1 | Present since FLARBTEST2 |
| SushiSwap V2 swap | Phase 1 | Present since FLARBTEST2 |
| `_safeApprove` pattern | Phase 2 | First in THEFINALBOSSFL |
| ArbitrageOpportunity struct | Phase 2 | BOSSFL introduced struct-based trades |
| Gas price validation | Phase 2 | THEFINALBOSSFL's `getEffectiveGasPrice` |
| Uniswap V3 swap | Phase 3 | SURVIVOR17 added V3 router integration |
| Uniswap V3 flash | Phase 3 | SURVIVOR17 added `IUniswapV3FlashCallback` |
| Balancer V2 swap (not flash) | Phase 3 | SURVIVOR17 added `balancerVault.swap()` |
| `DEX` enum | Phase 3 | SURVIVOR17's routing abstraction |
| `SwapStep[]` pattern | Phase 3 | SURVIVOR17's configurable route |
| `FlashSource` enum | Phase 3 | DEFIARB17's flash loan source abstraction |
| `BatchApproval` | Phase 3 | DEFIARB17's gas optimization |
