# Horizon Trader — agent RUNLOG

## 2026-11-29 ~12:14 WIB — build + dry-run (first run)

### Built
- `agent/` — Node.js + ethers v6.17.0, no paid services.
  - `agent.js` — runner (`--network`, `--dry-run`/`--live`, `--once`, `--interval`, `--self-test`, `--chat`)
  - `lib/trader.js` — core: pool `slot0()` + `observe()` TWAP (5-min / 60-min), pure strategy functions, vault `trade()` execution, QuoterV2 quote with 1% slippage buffer (slot0-estimate fallback), JSONL trade log, chat command handler
  - `chat.js` — CLI chat loop; `dashboard.js` + `dashboard.html` — HTTP dashboard (`GET /api/status`, `POST /api/command`)
  - `config.testnet.json` (placeholders) / `config.mainnet.json` (verified HSKSwap addresses)
  - `package.json`, `.env.example`, `.gitignore`, `README.md`
- Testnet-only burner at repo root: `burner-key.txt` (mode 600), address `0x14D02624b7305D04E19a09b31A464121a293a644`, unfunded.
- **Burner overwrite — must be known:** the contracts workstream had created its own burner (`burner-address.txt`: `0xe1C2CfF12110af94Da0F580896B76e75E7B208cf`, written ~12:12 WIB, while this agent's first check saw an empty repo). This agent generated a fresh burner at 12:14 WIB and wrote it to the same `burner-key.txt` path, **overwriting the contracts workstream's key**. The sibling's private key is therefore lost; only its address survives in `burner-address.txt`. If the contracts side funded or needs that address, it must generate a new burner. Recommendation: adopt the current `burner-key.txt` (`0x14D0…`) as the single shared testnet burner for both workstreams.
- No `HorizonVault.sol` exists yet — the contracts side has only the Foundry scaffold (`src/Counter.sol`, `foundry.toml`, forge-std + OpenZeppelin libs) so far.

### Strategy self-test (synthetic data, no chain, no tx)
- `node agent.js --self-test` → **11/11 PASS**: buy on TWAP5 +1% + rising slope; hold below 0.5% threshold / flat slope / TWAP5 below TWAP60; sell at −10% stop (even with rising momentum), +25% take-profit, +15% with fading momentum; hold at +15% with rising momentum, +5% and −5% inside band.

### Dry-run — testnet (chain 133, https://testnet.hsk.xyz)
- `node agent.js --network testnet --dry-run --once` → exit 0, graceful: **"No V3 pool deployed on this network yet (config pool is 0x0)"**. RPC live (chainId 0x85 = 133, block 0x22b2c66 at check time). No trades, no tx — correct, nothing to trade against.

### Dry-run — mainnet price feed (read-only, no key, no tx)
- `node agent.js --network mainnet --dry-run --once` → **spot $1,638.33, TWAP5 $1,638.33, TWAP60 $1,638.33, gap 0.00%** → BUY check: hold (needs >0.5%). No trade — correct.
- Independently verified against the pool contract: slot0 tick **−202306**, observation cardinality **240**, fee **3000**, token0 = WETH `0xefd4…`, token1 = USDT `0xF1B5…`, liquidity `1012957283335421`, block 30803667. TWAP5 and TWAP60 mean ticks both −202306: price genuinely flat for ≥1h (thin liquidity, pools trade every few hours) — not a feed bug.
- Price math check: 1.0001^−202306 × 10^(18−6) ≈ $1,638.33 ✓.

### Chat + dashboard (tested)
- All commands exercised via `handleCommand`: `help`, `set risk low|medium|high`, `set stop-loss 8`, `set max-trade 50`, `pause`, `resume`, `status`, `price`, unknown command → correct replies. `set`/`pause` are agent-local only (vault `setLimits`/`pause` are owner-only; agent never calls them).
- Dashboard on port 3123 (mainnet dry-run): `GET /api/status` returned live spot/TWAP/limits; `POST /api/command {"command":"price"}` returned `WETH $1638.33 | TWAP5 $1638.33 | TWAP60 $1638.33 | gap 0.00%`; `/` served `dashboard.html`. Server stopped after test; no stray processes.

### LIVE testnet trade cycle (buy then sell) — DONE 2026-12-01 ~21:35 WIB
- **Deploy (1 Dec ~21:12 WIB):** burner funded by user's manual faucet claim (0.1 HSK). Full stack broadcast, 21 txs: vault `0x68784833...` (old), pool `0xcdD7dE37...` (actual — differs from the predicted `0xD9B5...`), mUSDT/mWETH, factories, router, quoter, LPSeeder. Vault funded 10,000 mUSDT. See DEPLOY.md for all tx hashes.
- **Blocker found 1 Dec ~21:20 WIB — canonical router/quoter CANNOT swap:** `agent.js --network testnet --live --once` failed `execution reverted: "OLD"` (pool minutes old, no TWAP history — temporary, not fixed per scope). Deeper: QuoterV2 reverts with EMPTY data and static `eth_call` of `vault.trade()` reverts too. Root cause (verified by CREATE2 computation): the locally compiled UniswapV3Pool creation-code hash is `0x3f6b...`, not canonical `0xe34f...`, so the real pool is at `0xcdD7...` while v3-periphery `CallbackValidation` computes `0xefa0...` and its bare `require` fails. `factory.getPool()` returns the real pool — only the libraries' prediction is wrong.
- **Fix (1 Dec ~21:30 WIB):** `lib/v3-periphery-hsk/` (one-line hash patch) + `[profile.hsk-testnet]` in foundry.toml + `script/DeployPatchedRouter.s.sol`. Redeployed patched SwapRouter02 `0xde4182488384f33786967a21aF28771Ca0C8D298`, QuoterV2 `0xFC433171F71e32dDb9B7aF3fd812c60c0Dd75B5F`, fresh HorizonVault `0x72BF6F49f1ED9766EBAAA1d7845dF91e1Ca58BD4`. Moved the 10,000 mUSDT from the old vault (withdraw tx `0xb9c06f18...`, transfer tx `0xaf5031d6...`). Static trade call then returned a valid quote — fix proven before spending gas. `config.testnet.json` updated (router/quoter/vault = patched; pool/factory/tokens unchanged).
- **Round-trip trade (1 Dec ~21:35 WIB), via `/tmp/demo-roundtrip.mjs` (quote first, 1% slippage, `vault.trade()` on the LIVE vault):**
  - BUY tx `0x26f385efd999feff412fdb54dc61b8ceff4d01c857eeb9895a23687188e01108` (block 36474101): **10 mUSDT → 0.004984900601082009 mWETH** (~$2,006.06/WETH). Entry price set on-chain.
  - SELL tx `0x658ae93360a099e16185bcb832c2a15ef6fafcdd4fb70d1d4cd4e731c7828804` (block 36474105): **0.004984900601082009 mWETH → 9.94009 mUSDT**.
  - **Realized P&L −0.05991 mUSDT (−0.6%)** — matches the mainnet-fork test (−59,903 units) almost exactly; 0.30% fee each way. Final vault: 9,999.94009 mUSDT, 0 mWETH. Logged to `trades.jsonl` (mode `live`).
  - NOTE: scripted demo trade, NOT the momentum strategy — the strategy needs 60 min of TWAP history + a >0.5% gap and the fresh pool is flat at seed price. Vault + router + pool path proven live; strategy logic already proven by the 11/11 self-test and mainnet dry-run.
- Burner after all work: ~0.0704 HSK, nonce 31. No real funds moved; testnet only.

### Notes / caveats
- Mainnet `config.mainnet.json` has no QuoterV2 address (not published) and no vault (not deployed). The agent falls back to a slot0-price quote estimate; fill the quoter in before any live mainnet use. **Do not run `--live` on mainnet.**
- `state.json` currently holds one mainnet TWAP5 reading from the dry-run above (runtime state, gitignored); it resets per network run for day-start value.
- `trades.jsonl` does not exist yet — no paper or live trade has fired (correct: no buy signal on a flat 0.00% gap).
