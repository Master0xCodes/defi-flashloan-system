# Lessons Learned: 18 Months of DeFi Engineering

## 1. Iteration beats perfection

My best contract was iteration 14 (counting from FLARBTEST2), not iteration 1. DEFIARB17 exists because I built 20 versions before it. Every feature in the final contract — the `SwapStep[]` pattern, the `FlashSource` enum, the `_safeApprove` with max approval — was discovered through a concrete problem in an earlier version. I couldn't have designed DEFIARB17 from scratch on day one because I didn't know what problems needed solving until I hit them.

## 2. Gas optimization is a separate skill from feature development

The SURVIVOR17 → DEFIARB17 transition taught me this clearly. SURVIVOR17 had 557 lines and cost 0.01454 ETH to deploy. DEFIARB17 had 813 lines and cost 0.00565 ETH. More lines, less gas. The difference was removing the `paused` state variable (saves a storage slot), dropping the reentrancy guard (saves a modifier check per call), and replacing `require` strings with custom errors. Gas optimization isn't about writing less code — it's about understanding what the EVM charges for and eliminating the expensive patterns.

## 3. Bug fix redeployments are normal engineering

The October 26 → November 8 THEFINALBOSSFL cycle was a production lesson. I deployed v1, found a validation bug that caused legitimate trades to revert, and redeployed v2 thirteen days later. Total cost: 0.02819 + 0.02520 = 0.05339 ETH for essentially one working contract. At the time it felt like a failure. In hindsight, it was standard production engineering — deploy, discover the edge case, fix, redeploy. The alternative was never deploying until the contract was "perfect," which would have meant never deploying at all.

## 4. Monolithic → modular is a journey, not a choice

I didn't plan three architectural phases. Phase 1 was monolithic because I didn't know where the boundaries were. Phase 2 split bots from contracts because I discovered they have fundamentally different concerns (speed vs. atomicity). Phase 3 made the contract a generic executor because Phase 2 taught me that hardcoding DEXs into the contract creates a deployment bottleneck every time I want to add a new DEX.

Each phase's architecture was the right one for what I knew at the time. If I'd tried to build the Phase 3 modular system first, I would have built the wrong abstractions because I hadn't yet discovered which parts actually vary.

## 5. Four bot architectures taught me more than one perfect bot

I built WebSocket, block listener, 0x aggregator, and multicall bots simultaneously. WebSocket was fastest but least reliable — connection drops at the worst moments. Block polling was rock solid but always one block behind. The 0x bot gave the widest market view but introduced API dependency. Multicall was the most gas-efficient for price reads but added batching latency.

I couldn't have predicted these trade-offs by thinking about them. I had to run all four against real mainnet conditions. The "best" bot depended on market conditions — volatile periods favored WebSocket speed, while stable periods favored multicall efficiency.

## 6. Mainnet deployments force careful thinking

Each deployment costs real ETH. That changes your relationship with code. When deploying costs nothing (testnets, local chains), there's no cost to deploying something half-baked. When it costs 0.028 ETH, I read every line three times before hitting deploy. My test coverage went up not because of best practices but because each deployment miss cost money. The total deployment cost across all 6 contracts was ~0.09 ETH — that's real money that taught me real discipline.

## 7. The SwapStep[] pattern was a breakthrough

Before `SwapStep[]`, every new trade strategy required modifying the contract. Want to add a three-hop route? Change the contract. Want to use Uniswap V3 instead of V2? Change the contract. The `SwapStep[]` array with the `DEX` enum and `extraData` field made the contract a generic multi-DEX swap executor. The bot constructs any route it wants — any number of hops, any combination of DEXs, any parameters — and the contract just iterates and executes.

This single pattern was worth the entire Phase 3 rewrite. It decoupled strategy from execution and eliminated redeployment as a bottleneck.

## 8. Dual flash loan sources doubled available opportunities

Balancer V2 flash loans are fee-free and work across any ERC20 in the vault. Uniswap V3 pool flashes give access to concentrated liquidity pools that Balancer might not have. Implementing both `IFlashLoanRecipient` and `IUniswapV3FlashCallback` in SURVIVOR17 meant I could borrow from whichever source had the best liquidity for a given token pair. Some opportunities only exist if you can borrow from V3 pools that aren't in Balancer's vault.

## 9. Self-taught means self-directed

I didn't follow a curriculum. I learned Solidity from reading contracts on Etherscan, working in Remix IDE, and building things that broke. The FLARBTEST series was my textbook — each version tested a new concept. I learned about reentrancy by adding a reentrancy guard. I learned about custom errors by refactoring away from `require` strings. I learned about `calldata` vs `memory` by changing it and watching the gas difference.

The downside of self-directed learning is that you sometimes build things the wrong way first (the execution delay in FLARBTEST5 that I removed in FLARBTEST8). The upside is that you understand *why* things work the way they do because you've tried the alternatives.

## 10. Architecture documentation matters

This repo exists because I realized the code alone doesn't tell the full story. Someone reading DEFIARB17.sol can see what it does, but they can't see why the `SwapStep[]` pattern exists, or why there's no reentrancy guard, or why the Balancer vault address is hardcoded but the router addresses are constructor parameters. The decisions make sense only in the context of the 20 iterations that came before. Documentation isn't about explaining what the code does — it's about explaining why it's shaped the way it is.
