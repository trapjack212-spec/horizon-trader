# Horizon Trader — Deployment Record

Last updated: 2026-12-01 ~21:40 WIB. Repo: `~/workspace/hackathons/hsk-horizon-trader/`.

## Status

| Item | State |
|---|---|
| Contracts (`HorizonVault`, `MockERC20`, `LPSeeder`) | Done, compile clean (Foundry 1.10.1, solc 0.8.24 + 0.7.6 + 0.5.16, optimizer on, 200 runs) |
| Unit tests (12) | **Pass** |
| Mainnet fork tests (2, real HSKSwap router/pool) | **Pass** |
| Testnet deploy script | Validated end-to-end in simulation (`forge script`, no broadcast) |
| Testnet deployment (broadcast, 1 Dec 21:12 WIB) | **DONE — 21 txs, 9 contracts live on chain 133** (see below) |
| Testnet swap path (canonical router/quoter) | **BROKEN — init-code-hash mismatch** (see below); fixed by patched redeploy |
| Patched SwapRouter02 + QuoterV2 + new HorizonVault | **DEPLOYED 1 Dec ~21:30 WIB, trades working** (see below) |
| **Live testnet round-trip trade (1 Dec ~21:35 WIB)** | **DONE — buy 10 mUSDT → 0.0049849 mWETH, sell back → 9.94009 mUSDT, realized P&L −0.05991 mUSDT (−0.6%)** |
| Mainnet deployment | Not attempted (user's later step; script ready) |
| Real funds moved | None. No fake transactions, no invented addresses. |

## Test results

`forge test` — **16 passed, 0 failed** (3 suites, incl. forge-std Counter template):

- `HorizonVaultTest` (12): non-agent cannot trade; non-owner cannot set limits / set agent / withdraw / pause; `maxTradeAmount` enforced; pause blocks trades and unpause restores; buy sets entry price + balances; sell realizes profit (+1,000 USDT on a 2x move in the mock); daily-loss limit blocks a ruinous sell (revert leaves balances untouched); owner withdraw; agent rotation.
- `HorizonVaultForkTest` (2, `--fork-url https://mainnet.hsk.xyz` and via in-test `vm.createFork`): vault calls the REAL HSKSwap router + USDT/WETH pool on a mainnet fork (funded with `deal`, no real funds):
  - Buy: **10 USDT → 0.006083406749516178 WETH** (~$1,643/WETH, matches pool reserves).
  - Round trip: **10 USDT → WETH → 9.940097 USDT back**, realized P&L **−59,903 units (−$0.06, −0.6%)** — the 0.30% fee each way + slippage, as expected.

## Verified HSK mainnet facts (checked live 2026-11-29)

- Mainnet RPC `https://mainnet.hsk.xyz` → chainId `0xb1` (177). Testnet RPC `https://testnet.hsk.xyz` → chainId `0x85` (133).
- SwapRouter02 `0x2c16f75b95Cf1390c328aB70e2CEE7f4b80bD8F3` — verified on Blockscout as `SwapRouter02`, not a proxy. `factory()` = `0x972cA9D1662F5e029cD18327D29026532E84c742`, `positionManager()` = `0xdf0a9b833db0e4ceea103a4408f3b68e7fc0cad5`, `factoryV2()` = `0x0`, `WETH9()` = `0xb210d2120d57b758ee163cffb43e73728c471cf1` (note: NOT the pool's WETH below).
- USDT/WETH pool `0xb92b79ed6b370D5cFee2E14B1D0983C258304C16`, fee 3000, `token0` = WETH `0xefd4bC9afD210517803f293ABABd701CaeeCdfd0`, `token1` = USDT `0xF1B50eD67A9e2CC94Ad3c477779E2d4cBfFf9029`, factory `0x972c…`. Live state at check: active liquidity ~6.3e13, pool holds ~41,028 USDT + ~25.05 WETH.
- Explorers: mainnet `https://hsk.blockscout.com`, testnet `https://testnet-explorer.hskchain.net`.

### Key finding: HSKSwap's router takes a 7-field `ExactInputSingleParams` (no deadline)

The first fork test failed: `exactInputSingle` reverted with only 225 gas and no
subcalls. Root cause, confirmed against the router's verified ABI on Blockscout:
HSKSwap's SwapRouter02 struct is `(tokenIn, tokenOut, fee, recipient, amountIn,
amountOutMinimum, sqrtPriceLimitX96)` — **no `deadline` field**. The vault was
initially written against v3-periphery's `ISwapRouter` (8 fields, with
`deadline`), which produces a different function selector that doesn't exist on
SwapRouter02. The vault now uses `IV3SwapRouter` from
`@uniswap/swap-router-contracts` (the canonical SwapRouter02 interface), and
both fork tests pass. Deadline enforcement on SwapRouter02 lives in its
`multicall`, not in the swap struct — the off-chain agent must not assume a
per-swap deadline exists.

## Testnet burner (shared)

- Address: `0x14D02624b7305D04E19a09b31A464121a293a644`
- Private key: `burner-key.txt` (mode 600, gitignored — never print/share).
- Balance: **0.0704 HSK**, nonce **31** (checked live 2026-12-01 ~21:40 WIB; was 0.1 HSK after the user's manual faucet claim, 0.078 after the first deploy).
- Note: an earlier burner `0xe1C2CfF12110af94Da0F580896B76e75E7B208cf` was generated
  in this session but its key was lost when another workstream overwrote
  `burner-key.txt`. Nothing was ever funded or deployed with it (balance was 0,
  no transactions), so nothing is lost. Do not regenerate `burner-key.txt`.

## BLOCKER: testnet faucet needs a browser + Google reCAPTCHA

- `https://faucet.hsk.xyz` 308-redirects to `https://faucet.hashkeychain.net/`.
- That faucet's own FAQ says: enter wallet address, click "Send Me 1 HSK",
  1 HSK per address per 24h — and "Google Captcha … appears when I request
  test tokens". The page is a JS app; a text fetch returns no usable form or API.
- This subagent has no live browser and cannot solve a captcha, so the burner
  could not be funded from the sandbox. **Not faked: no faucet claim was made.**
- **Manual step (user, or a browser-capable agent):** open
  `https://faucet.hashkeychain.net/`, paste
  `0x14D02624b7305D04E19a09b31A464121a293a644`, solve the captcha, click
  "Send Me 1 HSK". Then verify with
  `cast balance 0x14D02624b7305D04E19a09b31A464121a293a644 --rpc-url https://testnet.hsk.xyz`
  and run the broadcast command below. 1 HSK should cover the deployment
  (HSK fees are sub-cent per the HSK docs; the script creates 8 contracts).

## Testnet deployment — predicted addresses (simulation, NOT yet deployed)

`forge script` dry-run against testnet RPC succeeded end-to-end (pool created,
initialized at 2000 USDT/WETH, LP minted: amount0 ≈ 250 WETH / amount1 ≈
500,000 USDT, vault deployed + funded with 10,000 mUSDT in simulation).
Because CREATE addresses depend only on sender + nonce, and the burner is at
nonce 0 having sent no transactions, the real broadcast of the same script
should produce exactly these addresses — **provided the burner sends no other
transaction first**. Treat them as predicted until the broadcast lands.

| Contract | Predicted address (testnet chain 133) |
|---|---|
| mUSDT (MockERC20, 6 dec) | `0xF82B3373fA042dE5896D162db3D944a36FC948E8` |
| mWETH (MockERC20, 18 dec) | `0x564F7F0f0288086Ac04dA37eB1dEdCE0f86D1194` |
| UniswapV3Factory | `0x104647A78D29730C4C91f09ABBcBE3d1aCcfcD14` |
| UniswapV2Factory | `0x1A535A924cb75a7B842d1Fd372Fd9058b48185E5` |
| SwapRouter02 | `0x393da8990f14005dFa50e971580249F479D2Cdcf` |
| QuoterV2 | `0xFE761c7f1c5097032CB060868f3790e327BC5d57` |
| Pool mUSDT/mWETH (fee 3000) | `0xD9B552BBA8C313Fa87d699296A71c006571940A2` |
| LPSeeder | `0xb02Bfc0ff4F8E267ff03Ba29D2348C05f4f5fa0b` |
| **HorizonVault** | `0x68784833b966d92f90Dd63750D069e4C9b8763e9` |

- Seed price: 2000 USDT/WETH; `sqrtPriceX96` = `3543191142285914205922034`.
- LP: full-range ticks −887220…887220, liquidity `11180339887000000`
  (~500,000 mUSDT + ~250 mWETH). Vault funded with 10,000 mUSDT;
  `initialFunding` = 10,000e6; limits: `maxTradeAmount` = 1000 ether (units!),
  `dailyLossLimitBps` = 500, `stopLossBps` = 1000. Owner + agent = burner
  (deployer) for the testnet demo.
- Tx hashes: **none yet** — nothing broadcast. Fill in after the broadcast.

## Testnet deployment — ACTUAL (broadcast 2026-12-01 ~21:12 WIB)

Burner funded by the user's manual faucet claim (0.1 HSK, not 1 — the faucet
dispenses 0.1). Deploy command from above, run with `~/.foundry/bin/forge`
(not on PATH by default). **21 txs, all successful.** All addresses matched
the predictions EXCEPT the pool (see the hash-mismatch section below).

| Contract | Actual address (testnet chain 133) |
|---|---|
| mUSDT (MockERC20, 6 dec) | `0xF82B3373fA042dE5896D162db3D944a36FC948E8` |
| mWETH (MockERC20, 18 dec) | `0x564F7F0f0288086Ac04dA37eB1dEdCE0f86D1194` |
| UniswapV3Factory | `0x104647A78D29730C4C91f09ABBcBE3d1aCcfcD14` |
| UniswapV2Factory | `0x1A535A924cb75a7B842d1Fd372Fd9058b48185E5` |
| SwapRouter02 (canonical — BROKEN, see below) | `0x393da8990f14005dFa50e971580249F479D2Cdcf` |
| QuoterV2 (canonical — BROKEN, see below) | `0xFE761c7f1c5097032CB060868f3790e327BC5d57` |
| Pool mUSDT/mWETH (fee 3000) | `0xcdD7dE3767ac99f758e941A4e7F9CE189FCD3eAF` |
| LPSeeder | `0xb02Bfc0ff4F8E267ff03Ba29D2348C05f4f5fa0b` |
| **HorizonVault (old, emptied 1 Dec)** | `0x68784833b966d92f90Dd63750D069e4C9b8763e9` |

Deploy tx hashes (`broadcast/DeployTestnet.s.sol/133/run-latest.json`):

| Tx | Hash |
|---|---|
| CREATE MockERC20 (mUSDT) | `0x9ec8b1d4b7db1ed62fb466fdcaf702190cf9b2084cec63217b4def26bd318d47` |
| CREATE MockERC20 (mWETH) | `0x07a0b29d4d8e4cb9c1b54bc59ab50201f6c62a1b50c881357d6a998833263b00` |
| CREATE UniswapV3Factory | `0x200cd51fcda686ee67181448a4bf353ea77aed7d71b2742a67e229f1dc88b535` |
| CREATE UniswapV2Factory | `0x2d4bf20269b009074978f35b0457f4bd0014c1f56aa15b10dda2dd42bb0d8a27` |
| CREATE SwapRouter02 | `0x2b67d8c6189088eda80e8125a28a1aa6afe254c0ffe35b2e5b447118c9c61c55` |
| CREATE QuoterV2 | `0xc9313fac217315c88bc0dc2f8a3d8ac0bdc2b816593411000f64325b1d080caa` |
| CREATE LPSeeder | `0xc12e2a40f854eba6f5f649ba3652fc05fe8f52a4bd1c59df54b16a4128030355` |
| CREATE HorizonVault (old) | `0x96db27d615725ef2881a3c2acedb488c9ab943daf05a58a7fed5326b2931043b` |
| (plus 13 CALL txs: mints, pool create/initialize, LP seed, vault config + funding — see the run JSON) | |

Vault verified funded after deploy: `getPosition()` = 10,000 mUSDT, 0 mWETH,
`initialFunding` = 10,000e6. Burner left at ~0.078 HSK.

## Init-code-hash mismatch — canonical router/quoter CANNOT swap on this deployment (found 2026-12-01 ~21:20 WIB)

- `node agent.js --network testnet --live --once` failed with
  `execution reverted: "OLD"` — the pool is minutes old, so Uniswap V3
  `observe()` has no 5-min/60-min TWAP history yet. That is a separate,
  temporary agent limitation (TWAP needs 60 min of observations); do NOT
  fix the agent's TWAP logic for the demo.
- Deeper problem, found while quoting the demo trade: **QuoterV2 reverts
  with EMPTY data**, and a static `eth_call` of `vault.trade()` on the
  deployed vault reverts the same way. Root cause, verified by direct
  computation:
  - The locally compiled `UniswapV3Pool` creation-code hash is
    `0x3f6bfd0374cdf1cf9215871b6e3fd167cc673325a8f76eb207630dc7e0962683`
    (keccak of `out/UniswapV3Pool.sol/UniswapV3Pool.json` creation bytecode),
    NOT the canonical mainnet `0xe34f199b19b2b4f47f68442619d555527d244f78a3297ea89325f843f87b8b54`.
  - CREATE2 with the actual hash → `0xcdD7dE37...` = the real pool ✓.
    CREATE2 with the canonical hash → `0xefa08dad...` ≠ real pool.
  - `CallbackValidation.verifyCallback` (v3-periphery, used by BOTH
    SwapRouter02 and QuoterV2) computes the pool address with the CANONICAL
    hash and does a bare `require(msg.sender == address(pool))` → empty
    revert on every swap/quote against the real pool.
  - `factory.getPool(mUSDT, mWETH, 3000)` correctly returns `0xcdD7...`
    (the factory stores the pool it CREATE2d); only the periphery/router
    libraries' prediction is wrong.
  - The DEPLOY.md prediction `0xD9B5...` matched neither hash — stale,
    ignore it.
- Consequence: the canonical router/quoter/vault deployed at 21:12 WIB can
  never swap. The pool, factory, LP and token contracts are fine.

## Fix — patched router/quoter/vault (deployed 2026-12-01 ~21:30 WIB)

- `lib/v3-periphery-hsk/` — plain copy of `lib/v3-periphery` with ONE change:
  `PoolAddress.POOL_INIT_CODE_HASH` = `0x3f6bfd03...` (actual hash), with an
  explanatory comment. Canonical `lib/v3-periphery` untouched.
- `foundry.toml` gained `[profile.hsk-testnet]` — identical to default
  except `@uniswap/v3-periphery/` remaps to `lib/v3-periphery-hsk/`
  (plus the matching OZ-v3 context scope). Default profile = canonical,
  for mainnet/fork tests. **A plain `forge build` rebuilds router/quoter
  artifacts with the CANONICAL hash — always use
  `FOUNDRY_PROFILE=hsk-testnet` when rebuilding the testnet router/quoter.**
- Script `script/DeployPatchedRouter.s.sol` (run with the hsk-testnet
  profile): redeployed SwapRouter02 (reusing V2 factory `0x1A53...` and
  V3 factory `0x1046...`), QuoterV2, and a fresh HorizonVault
  (owner + agent = burner, `setTrackedTokens`, `setLimits(1000 ether, 500,
  1000)`, `setInitialFunding(10_000e6)`). Pool, factory, LP untouched.
- Funds moved to the new vault: `withdraw(mUSDT, 10_000e6)` from the old
  vault (tx `0xb9c06f18d49179c68a644b78e065b08ad2ccbb320bc975cfe1843ef8ba76a21f`,
  block 36474086), then `transfer` to the new vault (tx
  `0xaf5031d660f7c2e5093ea6c11286043a58613e755d0631a7f95451f126429547`,
  block 36474088). Old vault now 0/0; new vault verified 10,000 mUSDT.
- Patched deploy tx hashes (`broadcast/DeployPatchedRouter.s.sol/133/run-latest.json`):

| Contract | Address | Deploy tx |
|---|---|---|
| **SwapRouter02 (patched)** | `0xde4182488384f33786967a21aF28771Ca0C8D298` | `0x5829f49c0ef7083d42de49bff6719e0a74dbcfbcca6a155ad86a6bc8717aeece` |
| **QuoterV2 (patched)** | `0xFC433171F71e32dDb9B7aF3fd812c60c0Dd75B5F` | `0x25222d887b4c540321b58b5a55fe96faf2d33cb90e983d1e67d402605a7482db` |
| **HorizonVault (LIVE — use this one)** | `0x72BF6F49f1ED9766EBAAA1d7845dF91e1Ca58BD4` | `0x6479d8ba8a41205c3ffc357c24122cb12183ca4e4dd8dfb0c635fc340e944eab` |

- Fix verified BEFORE spending gas on trades: static `eth_call` of
  `trade()` on the new vault returned amountOut `4984900601082009` wei
  (0.0049849 mWETH for 10 mUSDT), and the patched quoter returned the
  identical quote. `agent/config.testnet.json` updated to the new
  router/quoter/vault (pool/factory/tokens unchanged).

## Live testnet round-trip trade (2026-12-01 ~21:35 WIB) — DONE

Demo trade executed by `/tmp/demo-roundtrip.mjs` (node + ethers, burner key
from `burner-key.txt`): quote via patched QuoterV2, 1% slippage
(`amountOutMinimum` = 99% of quote), `vault.trade()` on the LIVE vault
`0x72BF6F49f1ED9766EBAAA1d7845dF91e1Ca58BD4`. Blockscout:
`https://testnet-explorer.hskchain.net/tx/<hash>`.

- **BUY** — tx `0x26f385efd999feff412fdb54dc61b8ceff4d01c857eeb9895a23687188e01108`
  (block 36474101, status 1): **10 mUSDT → 0.004984900601082009 mWETH**
  (quote 0.004984900601082009, minOut 0.004935051595071188). Vault after buy:
  9,990 mUSDT + 0.0049849 mWETH, `entryPrice` set to
  `498490060108200900000000000` (~$2,006.06/WETH).
- **SELL** — tx `0x658ae93360a099e16185bcb832c2a15ef6fafcdd4fb70d1d4cd4e731c7828804`
  (block 36474105, status 1): **0.004984900601082009 mWETH → 9.94009 mUSDT**
  (quote 9.94009, minOut 9.840689). Vault after sell: 9,999.94009 mUSDT,
  0 mWETH.
- **Realized P&L: −59,910 mUSDT units = −0.05991 mUSDT (−0.6% round-trip)**,
  matching the mainnet-fork test (−59,903) almost exactly — the 0.30% pool
  fee each way. `realizedPnL` on-chain = `-59910`, well inside the 5%
  daily-loss limit (500 mUSDT).
- Trades logged to `agent/trades.jsonl` (mode `live`).
- NOTE: this round-trip was executed directly (scripted demo trade), NOT by
  the agent's momentum strategy — the strategy needs 60 min of TWAP history
  and a >0.5% TWAP5/TWAP60 gap, and the freshly seeded pool is flat at the
  seed price. The vault + router + pool path is proven live; the strategy
  loop itself was already proven by the 11/11 self-test (synthetic data) and
  the mainnet dry-run (live price feed, hold decision correct).

### Deploy command (after funding the burner)

```shell
cd ~/workspace/hackathons/hsk-horizon-trader
PRIVATE_KEY=$(cat burner-key.txt) forge script script/DeployTestnet.s.sol \
  --rpc-url https://testnet.hsk.xyz --broadcast
```

Verify on `https://testnet-explorer.hskchain.net/address/<address>`. Then update
this file with the real addresses + tx hashes (check them against the predicted
ones above) and record the vault's first testnet trade.

## Mainnet vault deploy (later, manual step — do NOT run with real funds now)

```shell
PRIVATE_KEY=<key> OWNER=<owner> AGENT=<agent> \
  forge script script/DeployMainnetVault.s.sol \
  --rpc-url https://mainnet.hsk.xyz --broadcast
```

Deploys only the vault against the real HSKSwap router, sets tracked tokens to
real USDT/WETH, no funding. Fund the vault afterwards with a plain USDT transfer.

## Design notes / gotchas

- `maxTradeAmount` is denominated in **tokenIn smallest units**: 1000 ether
  covers both USDT-unit buys (1e6/unit) and WETH-wei sells (1e18/WETH). The
  owner must keep this in mind when setting limits.
- Price convention: `lastTradePrice = amountOut * 1e18 / amountIn` (per trade).
  `entryPrice` is the same convention on a USDT→WETH buy; on a WETH→USDT sell
  the USDT cost basis is `amountIn * 1e18 / entryPrice`, and `realizedPnL`
  (USDT smallest units, signed) is updated. The daily-loss check reverts a sell
  whose cumulative realized loss would exceed `dailyLossLimitBps` of
  `initialFunding` (revert undoes the swap).
- V3 prices are in **raw smallest-unit terms**: the pool's sqrtPriceX96 for
  2000 USDT/WETH is `sqrt(2e-9) * 2^96` when WETH is token0 (not `sqrt(1/500)` —
  the 6-vs-18 decimal gap matters; the first dry run caught this as a 1000x error).
- Testnet SwapRouter02 is deployed with a real V2 factory and
  `positionManager = address(0)` (only used by `approveAndCall` flows, unused
  for V3 swaps); `WETH9` = mWETH (no ETH flows are used).
- No NonfungiblePositionManager on testnet: liquidity is seeded via `LPSeeder`
  (direct `pool.mint`), avoiding the NPM/NFTDescriptor/base64 dependency tree.
- Build notes: Uniswap V3 is solc 0.7.6 (V2 factory 0.5.16) vs the vault's
  0.8.24 — the 0.7.6/0.5.16 contracts are deployed from compiled artifacts via
  `vm.deployCode` (see `src/v3/V3Artifacts.sol`, `src/v3/V2Artifacts.sol`);
  OZ v3.4.2 is scoped to the V3 trees via context remappings while the vault
  uses OZ v5.7.0. Optimizer on (200 runs): without it the V3 factory exceeds
  the 24KB EIP-170 limit (~38KB unoptimized).
- `agent/` in this repo belongs to the off-chain agent workstream; untouched.
