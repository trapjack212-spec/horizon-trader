# Horizon Trader — HSK Chain Horizon Hackathon, Track 1 (AI Agent Trading)

A least-privilege trading vault + off-chain agent trading the USDT/WETH pool
on HSKSwap (Uniswap V3 fork on HSK Chain). Full deployment record:
[DEPLOY.md](./DEPLOY.md).

## Contracts

| Contract | File | Role |
|---|---|---|
| `HorizonVault` | `src/HorizonVault.sol` | Holds funds. Only `agent` may `trade()`; only `owner` may set agent/limits, pause, withdraw. Enforces `maxTradeAmount`, pause, and a daily-loss limit on realized P&L. Trades via SwapRouter02 `exactInputSingle`. |
| `MockERC20` | `src/MockERC20.sol` | Mintable ERC20 (configurable decimals). Testnet stand-ins: mUSDT (6) and mWETH (18). |
| `LPSeeder` | `src/LPSeeder.sol` | Seeds V3 pool liquidity via direct `pool.mint` (testnet helper, replaces NonfungiblePositionManager). |

Key interface — `HorizonVault(address _owner, address _agent, address _router)`:

- `trade(tokenIn, tokenOut, fee, amountIn, amountOutMinimum)` — agent-only, reverts when paused, enforces `amountIn <= maxTradeAmount`; records `lastTradePrice`, `entryPrice` (USDT→WETH buys), realized P&L; emits `TradeExecuted`.
- `setAgent`, `setLimits(maxTradeAmount, dailyLossLimitBps, stopLossBps)`, `pause`, `unpause`, `withdraw(token, amount)` — owner-only.
- `getPosition()` → `(usdtBalance, wethBalance, entryPrice, lastTradePrice, initialFunding)`.

> **SwapRouter02 has no `deadline` in `ExactInputSingleParams`.** HSKSwap's
> router (verified on Blockscout) uses the 7-field struct
> `(tokenIn, tokenOut, fee, recipient, amountIn, amountOutMinimum,
> sqrtPriceLimitX96)`. The older v3-periphery 8-field struct (with `deadline`)
> calls a nonexistent selector and reverts. The vault therefore uses
> `IV3SwapRouter` from `@uniswap/swap-router-contracts`. See DEPLOY.md.

## Quickstart

```shell
forge build
forge test                                    # 16 tests, incl. mainnet fork
forge test --fork-url https://mainnet.hsk.xyz --match-contract HorizonVaultForkTest

# Testnet deploy (needs a funded burner; see DEPLOY.md for the faucet blocker)
PRIVATE_KEY=$(cat burner-key.txt) forge script script/DeployTestnet.s.sol \
  --rpc-url https://testnet.hsk.xyz --broadcast
```

## Layout

- `src/` — `HorizonVault.sol`, `MockERC20.sol`, `LPSeeder.sol`, `v3/` (artifact linkers for the solc 0.7.6/0.5.16 Uniswap contracts)
- `test/` — `HorizonVault.t.sol` (12 unit tests, mock router), `HorizonVaultFork.t.sol` (2 tests vs the real HSKSwap router/pool on a mainnet fork)
- `script/` — `DeployTestnet.s.sol` (full stack: mocks + canonical V3 + pool + vault), `DeployMainnetVault.s.sol` (vault only, against the real HSKSwap router — mainnet deploy is a later, manual step)
- `agent/` — off-chain agent workstream (separate)
- `burner-key.txt` (mode 600, gitignored) — testnet-only burner for `0x14D02624b7305D04E19a09b31A464121a293a644`
- `DEPLOY.md` — deployed/predicted addresses, tx hashes, verification links

## Status (2026-11-29)

- Contracts + 16/16 tests passing, incl. mainnet-fork trades against the real HSKSwap router/pool.
- Testnet deployment script validated end-to-end in simulation, **not yet broadcast**: the shared burner is unfunded (0 HSK) and the HSK faucet requires a Google reCAPTCHA in a browser. See DEPLOY.md for the exact manual claim step.
- No mainnet deployment, no real funds moved.
