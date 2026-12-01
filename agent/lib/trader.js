// Horizon Trader — core engine (shared by agent.js, chat.js, dashboard.js).
// Price feed: Uniswap V3 pool slot0() + TWAP via observe().
// Strategy: port of the operator's proven AERO momentum rules.
//   BUY  (USDT->WETH) when TWAP5 > TWAP60 by >0.5% AND last 3 TWAP5 readings slope up.
//   SELL (WETH->USDT): +25% vs entry -> sell ALL; +15% and momentum still rising -> hold,
//                      else sell; -10% vs entry -> sell ALL immediately (firm stop, no holding).
//   Daily loss limit: vault value down >5% vs start-of-day -> stop trading for the day.
// The agent key is the vault `agent`, NOT the owner: it may only call vault.trade().
// setLimits/pause/unpause on the vault are owner-only and are NEVER called here.
// `pause`/`set stop-loss` etc. in the chat are LOCAL agent limits, not on-chain calls.
import { ethers } from 'ethers';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const AGENT_DIR = path.resolve(__dirname, '..');

export const ZERO = '0x0000000000000000000000000000000000000000';
const isZero = (a) => !a || a.toLowerCase() === ZERO;

export const POOL_ABI = [
  'function slot0() view returns (uint160 sqrtPriceX96, int24 tick, uint16 observationIndex, uint16 observationCardinality, uint16 observationCardinalityNext, uint8 feeProtocol, bool unlocked)',
  'function observe(uint32[] secondsAgos) view returns (int56[] tickCumulatives, uint160[] secondsPerLiquidityCumulativeX128s)',
  'function token0() view returns (address)',
  'function token1() view returns (address)',
  'function fee() view returns (uint24)',
  'function liquidity() view returns (uint128)',
];
export const VAULT_ABI = [
  'function trade(address tokenIn, address tokenOut, uint24 fee, uint256 amountIn, uint256 amountOutMinimum)',
  'function getPosition() view returns (uint256 usdtBalance, uint256 wethBalance, uint256 entryPrice, uint256 lastTradePrice, uint256 initialFunding)',
  'event TradeExecuted(address indexed tokenIn, address indexed tokenOut, uint256 amountIn, uint256 amountOut, uint256 price)',
];
export const QUOTER_ABI = [
  'function quoteExactInputSingle(address tokenIn, address tokenOut, uint24 fee, uint256 amountIn, uint160 sqrtPriceLimitX96) view returns (uint256 amountOut, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate)',
];

// ---------------------------------------------------------------- config / state
export function loadConfig(network = 'testnet') {
  const file = path.join(AGENT_DIR, `config.${network}.json`);
  if (!fs.existsSync(file)) throw new Error(`config not found: ${file}`);
  const cfg = JSON.parse(fs.readFileSync(file, 'utf8'));
  cfg.network = network;
  return cfg;
}

export const DEFAULT_LIMITS = {
  maxTradePct: 25, // max % of vault USDT deployed per BUY
  stopLossBps: 1000, // -10% vs entry -> sell ALL (firm)
  takeProfitBps: 2500, // +25% vs entry -> sell ALL
  partialProfitBps: 1500, // +15%: hold only if momentum still rising, else sell
  dailyLossLimitBps: 500, // -5% vs start-of-day vault value -> stop for the day
  cooldownMs: 5 * 60 * 1000,
  twapBuyThresholdBps: 50, // TWAP5 must beat TWAP60 by >0.5%
};

export const RISK_PRESETS = {
  low: { maxTradePct: 10, stopLossBps: 500, takeProfitBps: 1500, partialProfitBps: 1000, dailyLossLimitBps: 300 },
  medium: { maxTradePct: 25, stopLossBps: 1000, takeProfitBps: 2500, partialProfitBps: 1500, dailyLossLimitBps: 500 },
  high: { maxTradePct: 25, stopLossBps: 1500, takeProfitBps: 4000, partialProfitBps: 2500, dailyLossLimitBps: 1000 },
};

const STATE_FILE = path.join(AGENT_DIR, 'state.json');
const LOG_FILE = path.join(AGENT_DIR, 'trades.jsonl');

export function loadState() {
  try {
    return JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'));
  } catch {
    return {
      twap5History: [], // [{ts, price}]
      lastTradeAt: 0,
      paused: false,
      limits: { ...DEFAULT_LIMITS },
      risk: 'medium',
      entryPrice: 0, // agent-tracked entry, USDT per WETH (human units)
      dayStartDate: '',
      dayStartValue: 0,
      dailyHalted: false,
    };
  }
}
export function saveState(s) {
  fs.writeFileSync(STATE_FILE, JSON.stringify(s, null, 2));
}

export function logTrade(entry) {
  const line = JSON.stringify({ ts: new Date().toISOString(), ...entry });
  fs.appendFileSync(LOG_FILE, line + '\n');
  return line;
}

// ---------------------------------------------------------------- price maths
// Uniswap V3 tick -> raw token1-per-token0 ratio. Human USDT-per-WETH adjusts
// for the two tokens' decimals and inverts when WETH is token1.
export function priceFromTick(tick, token0, token1, cfg) {
  const raw = Math.pow(1.0001, tick); // token1 per token0, raw units
  const dec = (a) => (a.toLowerCase() === cfg.weth.toLowerCase() ? cfg.wethDecimals : cfg.usdtDecimals);
  const d0 = dec(token0);
  const d1 = dec(token1);
  const humanToken1PerToken0 = raw * Math.pow(10, d0 - d1);
  const wethIsToken0 = token0.toLowerCase() === cfg.weth.toLowerCase();
  return wethIsToken0 ? humanToken1PerToken0 : 1 / humanToken1PerToken0;
}

export function twapFromObservations(cumulatives, secondsAgo) {
  const meanTick = Number(cumulatives[1] - cumulatives[0]) / secondsAgo;
  return meanTick;
}

// Vault entryPrice scaling is not pinned down by the interface (could be raw,
// 1e6-, 1e8- or 1e18-scaled). Normalise by dividing until it lands in a
// plausible USDT-per-WETH band; the agent's own state.json entryPrice is
// authoritative and this is only a display fallback.
export function normaliseVaultPrice(raw) {
  const v = Number(raw);
  if (!v) return 0;
  if (v >= 10 && v <= 100000) return v;
  for (const scale of [1e6, 1e8, 1e18]) {
    const n = v / scale;
    if (n >= 10 && n <= 100000) return n;
  }
  return v;
}

// ---------------------------------------------------------------- pure strategy (unit-testable, no chain calls)
export function slopeUp(history) {
  // last 3 TWAP5 readings strictly rising
  if (history.length < 3) return false;
  const last3 = history.slice(-3).map((h) => h.price);
  return last3[1] > last3[0] && last3[2] > last3[1];
}

export function decideBuy({ twap5, twap60, twap5History, limits }) {
  if (!(twap5 > 0 && twap60 > 0)) return { action: 'hold', reason: 'no TWAP data' };
  const gapBps = ((twap5 - twap60) / twap60) * 10000;
  if (gapBps <= limits.twapBuyThresholdBps) {
    return { action: 'hold', reason: `TWAP5 only ${((gapBps / 100) || 0).toFixed(2)}% above TWAP60 (need >${limits.twapBuyThresholdBps / 100}%)` };
  }
  if (!slopeUp(twap5History)) {
    return { action: 'hold', reason: 'TWAP5 > TWAP60 but last-3 slope not rising' };
  }
  return { action: 'buy', reason: `TWAP5 ${((gapBps / 100)).toFixed(2)}% above TWAP60, 3-reading slope rising` };
}

export function decideSell({ entryPrice, price, twap5History, limits }) {
  if (!entryPrice || entryPrice <= 0) return { action: 'hold', reason: 'no entry price (no open position tracked)' };
  const pnlBps = ((price - entryPrice) / entryPrice) * 10000;
  if (pnlBps <= -limits.stopLossBps) {
    return { action: 'sell', reason: `STOP-LOSS: ${(pnlBps / 100).toFixed(2)}% vs entry (limit -${limits.stopLossBps / 100}%) — sell ALL immediately` };
  }
  if (pnlBps >= limits.takeProfitBps) {
    return { action: 'sell', reason: `TAKE-PROFIT: +${(pnlBps / 100).toFixed(2)}% vs entry (>= +${limits.takeProfitBps / 100}%) — sell ALL` };
  }
  if (pnlBps >= limits.partialProfitBps) {
    if (slopeUp(twap5History)) {
      return { action: 'hold', reason: `+${(pnlBps / 100).toFixed(2)}% vs entry but momentum still rising — hold` };
    }
    return { action: 'sell', reason: `+${(pnlBps / 100).toFixed(2)}% vs entry and momentum fading — sell` };
  }
  return { action: 'hold', reason: `${(pnlBps / 100).toFixed(2)}% vs entry — inside band, hold` };
}

// ---------------------------------------------------------------- trader
export class Trader {
  constructor(cfg, { dryRun = false } = {}) {
    this.cfg = cfg;
    this.dryRun = dryRun;
    this.provider = new ethers.JsonRpcProvider(cfg.rpcUrl);
    this.state = loadState();
    this.signer = null;
    this.pool = new ethers.Contract(cfg.pool, POOL_ABI, this.provider);
    this.vault = new ethers.Contract(cfg.vault, VAULT_ABI, this.provider);
    this.quoter = isZero(cfg.quoter) ? null : new ethers.Contract(cfg.quoter, QUOTER_ABI, this.provider);
    this.token0 = null;
    this.token1 = null;
  }

  get limits() { return { ...DEFAULT_LIMITS, ...this.state.limits }; }

  async connectSigner() {
    if (this.signer) return this.signer;
    const key = loadPrivateKey();
    if (!key) throw new Error('No agent key: set AGENT_PRIVATE_KEY or AGENT_KEY_FILE (mode-600 file). Dry-run does not need a key.');
    this.signer = new ethers.Wallet(key, this.provider);
    this.vault = this.vault.connect(this.signer);
    return this.signer;
  }

  async poolTokens() {
    if (!this.token0) {
      [this.token0, this.token1] = await Promise.all([this.pool.token0(), this.pool.token1()]);
    }
    return [this.token0, this.token1];
  }

  async spotPrice() {
    const [, tick] = await this.pool.slot0();
    const [t0, t1] = await this.poolTokens();
    return { price: priceFromTick(Number(tick), t0, t1, this.cfg), tick: Number(tick) };
  }

  async twap(secondsAgo) {
    const [cumulatives] = await this.pool.observe([secondsAgo, 0]);
    const meanTick = twapFromObservations(cumulatives, secondsAgo);
    const [t0, t1] = await this.poolTokens();
    return priceFromTick(meanTick, t0, t1, this.cfg);
  }

  async getPosition() {
    if (isZero(this.cfg.vault)) return null;
    const [usdt, weth, entryPrice, lastTradePrice, initialFunding] = await this.vault.getPosition();
    return {
      usdtBalance: Number(ethers.formatUnits(usdt, this.cfg.usdtDecimals)),
      wethBalance: Number(ethers.formatUnits(weth, this.cfg.wethDecimals)),
      entryPrice: normaliseVaultPrice(entryPrice),
      entryPriceRaw: entryPrice.toString(),
      lastTradePrice: normaliseVaultPrice(lastTradePrice),
      initialFunding: Number(ethers.formatUnits(initialFunding, this.cfg.usdtDecimals)),
      usdtRaw: usdt, wethRaw: weth,
    };
  }

  vaultValue(position, price) {
    if (!position) return 0;
    return position.usdtBalance + position.wethBalance * price;
  }

  async quote(tokenIn, tokenOut, amountInRaw, spotPrice) {
    if (this.quoter) {
      try {
        const [amountOut] = await this.quoter.quoteExactInputSingle.staticCall(
          tokenIn, tokenOut, this.cfg.fee, amountInRaw, 0);
        return { amountOut, source: 'quoter' };
      } catch (e) {
        console.log(`  quoter failed (${e.message.slice(0, 80)}), falling back to slot0 estimate`);
      }
    }
    // Fallback: slot0 spot price as quote estimate (no quoter configured yet).
    const inDec = tokenIn.toLowerCase() === this.cfg.weth.toLowerCase() ? this.cfg.wethDecimals : this.cfg.usdtDecimals;
    const outDec = tokenOut.toLowerCase() === this.cfg.weth.toLowerCase() ? this.cfg.wethDecimals : this.cfg.usdtDecimals;
    const amountInHuman = Number(ethers.formatUnits(amountInRaw, inDec));
    let amountOutHuman;
    if (tokenIn.toLowerCase() === this.cfg.usdt.toLowerCase()) amountOutHuman = amountInHuman / spotPrice; // USDT -> WETH
    else amountOutHuman = amountInHuman * spotPrice; // WETH -> USDT
    return { amountOut: ethers.parseUnits(amountOutHuman.toFixed(outDec > 6 ? 12 : 6).slice(0, 30), outDec), source: 'slot0-estimate' };
  }

  async executeTrade({ side, amountInRaw, tokenIn, tokenOut, price }) {
    const quote = await this.quote(tokenIn, tokenOut, amountInRaw, price);
    const amountOutMinimum = (quote.amountOut * 99n) / 100n; // 1% slippage buffer
    const humanIn = side === 'buy'
      ? Number(ethers.formatUnits(amountInRaw, this.cfg.usdtDecimals))
      : Number(ethers.formatUnits(amountInRaw, this.cfg.wethDecimals));

    if (this.dryRun) {
      const entry = { mode: 'paper', network: this.cfg.network, side, price, amountIn: humanIn, amountOutMinimum: quote.amountOutMinimumHuman ?? Number(ethers.formatUnits(amountOutMinimum, tokenOut.toLowerCase() === this.cfg.weth.toLowerCase() ? this.cfg.wethDecimals : this.cfg.usdtDecimals)), quoteSource: quote.source, txHash: null };
      logTrade(entry);
      if (side === 'buy') this.state.entryPrice = price;
      this.state.lastTradeAt = Date.now();
      saveState(this.state);
      console.log(`  [PAPER ${side.toUpperCase()}] ${humanIn} ${side === 'buy' ? 'USDT' : 'WETH'} @ $${price.toFixed(2)} (quote: ${quote.source}, minOut ${entry.amountOutMinimum}) — logged, no tx sent`);
      return { ...entry, paper: true };
    }

    await this.connectSigner();
    console.log(`  sending vault.trade(${side}) amountIn=${amountInRaw} minOut=${amountOutMinimum} ...`);
    const tx = await this.vault.trade(tokenIn, tokenOut, this.cfg.fee, amountInRaw, amountOutMinimum);
    console.log(`  tx sent: ${tx.hash} — waiting for confirmation...`);
    const receipt = await tx.wait();
    const entry = { mode: 'live', network: this.cfg.network, side, price, amountIn: humanIn, txHash: tx.hash, blockNumber: receipt.blockNumber, status: receipt.status };
    logTrade(entry);
    if (side === 'buy') this.state.entryPrice = price;
    this.state.lastTradeAt = Date.now();
    saveState(this.state);
    console.log(`  [LIVE ${side.toUpperCase()}] confirmed in block ${receipt.blockNumber}: ${tx.hash}`);
    return entry;
  }

  // One evaluation cycle: fetch prices, apply rules, trade if signalled.
  async evaluate() {
    const now = Date.now();
    const out = { ts: new Date().toISOString(), network: this.cfg.network, dryRun: this.dryRun };
    if (this.state.paused) { out.decision = 'paused'; out.reason = 'agent paused locally (chat: resume)'; console.log('  paused locally — no trading'); return out; }
    if (isZero(this.cfg.pool)) {
      out.decision = 'no-pool';
      out.reason = 'No V3 pool deployed on this network yet (config pool is 0x0). Fill config.*.json with the deployed pool/router/vault addresses and re-run.';
      console.log('  ' + out.reason);
      return out;
    }
    const { price: spot } = await this.spotPrice();
    const [twap5, twap60] = await Promise.all([this.twap(300), this.twap(3600)]);
    this.state.twap5History.push({ ts: now, price: twap5 });
    if (this.state.twap5History.length > 12) this.state.twap5History = this.state.twap5History.slice(-12);
    saveState(this.state);
    out.spot = spot; out.twap5 = twap5; out.twap60 = twap60;
    console.log(`  spot $${spot.toFixed(2)} | TWAP5 $${twap5.toFixed(2)} | TWAP60 $${twap60.toFixed(2)} | gap ${(((twap5 - twap60) / twap60) * 100).toFixed(2)}%`);

    const position = await this.getPosition().catch((e) => { console.log(`  getPosition failed: ${e.message.slice(0, 100)}`); return null; });
    out.position = position;
    const value = this.vaultValue(position, spot);
    out.vaultValue = value;

    // Daily loss limit vs start-of-day value.
    const today = new Date().toISOString().slice(0, 10);
    if (this.state.dayStartDate !== today) {
      this.state.dayStartDate = today; this.state.dayStartValue = value; this.state.dailyHalted = false; saveState(this.state);
    }
    if (this.state.dayStartValue > 0) {
      const dayPnlBps = ((value - this.state.dayStartValue) / this.state.dayStartValue) * 10000;
      out.dayPnlBps = dayPnlBps;
      if (dayPnlBps <= -this.limits.dailyLossLimitBps) {
        this.state.dailyHalted = true; saveState(this.state);
        out.decision = 'daily-loss-halt';
        out.reason = `Vault value down ${(dayPnlBps / 100).toFixed(2)}% today (limit -${this.limits.dailyLossLimitBps / 100}%) — trading stopped for the day`;
        console.log('  ' + out.reason);
        return out;
      }
    }
    if (this.state.dailyHalted) { out.decision = 'daily-loss-halt'; out.reason = 'daily loss halt already triggered today'; return out; }

    // Cooldown.
    if (now - this.state.lastTradeAt < this.limits.cooldownMs) {
      out.decision = 'cooldown';
      out.reason = `last trade ${Math.round((now - this.state.lastTradeAt) / 1000)}s ago (cooldown 5 min)`;
      console.log('  ' + out.reason);
      return out;
    }

    const entryPrice = this.state.entryPrice || position?.entryPrice || 0;
    const hasPosition = (position?.wethBalance || 0) > 0;

    if (hasPosition) {
      const d = decideSell({ entryPrice, price: spot, twap5History: this.state.twap5History, limits: this.limits });
      out.decision = d.action; out.reason = d.reason;
      console.log(`  SELL check: ${d.reason}`);
      if (d.action === 'sell') {
        await this.executeTrade({ side: 'sell', amountInRaw: position.wethRaw, tokenIn: this.cfg.weth, tokenOut: this.cfg.usdt, price: spot });
        this.state.entryPrice = 0; saveState(this.state);
      }
      return out;
    }

    const d = decideBuy({ twap5, twap60, twap5History: this.state.twap5History, limits: this.limits });
    out.decision = d.action; out.reason = d.reason;
    console.log(`  BUY check: ${d.reason}`);
    if (d.action === 'buy' && position) {
      let maxUsdt = (position.usdtBalance * this.limits.maxTradePct) / 100;
      if (this.limits.maxTradeUsdt) maxUsdt = Math.min(maxUsdt, this.limits.maxTradeUsdt);
      if (maxUsdt <= 0) { out.decision = 'hold'; out.reason = 'no USDT in vault to buy with'; return out; }
      const amountInRaw = ethers.parseUnits(maxUsdt.toFixed(6), this.cfg.usdtDecimals);
      await this.executeTrade({ side: 'buy', amountInRaw, tokenIn: this.cfg.usdt, tokenOut: this.cfg.weth, price: spot });
    } else if (d.action === 'buy' && !position) {
      out.decision = 'hold'; out.reason = 'buy signal but vault not deployed/configured — cannot size the trade';
    }
    return out;
  }

  async statusText() {
    const lines = [`Horizon Trader — ${this.cfg.network} (chain ${this.cfg.chainId})${this.dryRun ? ' [DRY-RUN]' : ''}`];
    try {
      const { price: spot } = await this.spotPrice();
      const [twap5, twap60] = await Promise.all([this.twap(300), this.twap(3600)]);
      lines.push(`WETH price: $${spot.toFixed(2)} | TWAP5 $${twap5.toFixed(2)} | TWAP60 $${twap60.toFixed(2)}`);
    } catch (e) {
      lines.push(`price feed unavailable: ${e.message.slice(0, 120)}`);
    }
    const position = await this.getPosition().catch(() => null);
    if (!position) {
      lines.push('vault: not deployed/configured (config vault is 0x0)');
    } else {
      const entry = this.state.entryPrice || position.entryPrice;
      const spot = await this.spotPrice().then((r) => r.price).catch(() => 0);
      const value = this.vaultValue(position, spot);
      const pnl = entry && position.wethBalance > 0 ? (((spot - entry) / entry) * 100).toFixed(2) : 'n/a';
      lines.push(`vault USDT: ${position.usdtBalance.toFixed(2)} | WETH: ${position.wethBalance.toFixed(6)}`);
      lines.push(`vault value: $${value.toFixed(2)} | entry: $${entry ? entry.toFixed(2) : 'n/a'} | position P&L: ${pnl}%`);
      lines.push(`initial funding: $${position.initialFunding.toFixed(2)}`);
    }
    lines.push(`limits: max-trade ${this.limits.maxTradePct}%/trade, stop-loss -${this.limits.stopLossBps / 100}%, take-profit +${this.limits.takeProfitBps / 100}%, daily-loss -${this.limits.dailyLossLimitBps / 100}% | risk: ${this.state.risk} | ${this.state.paused ? 'PAUSED' : 'active'}`);
    return lines.join('\n');
  }

  // Chat command handler — shared by chat.js and the dashboard API.
  async handleCommand(raw) {
    const cmd = raw.trim();
    const [head, ...rest] = cmd.split(/\s+/);
    const arg = rest.join(' ');
    switch (head.toLowerCase()) {
      case '': return 'type `help` for commands.';
      case 'help': return [
        'Horizon Trader commands:',
        '  status                 — live positions + P&L',
        '  price                  — spot + TWAP5/TWAP60',
        '  set stop-loss <pct>    — local stop-loss, e.g. `set stop-loss 10` (= -10%)',
        '  set max-trade <amount> — local max USDT per BUY, e.g. `set max-trade 50`',
        '  set risk <low|medium|high> — risk preset (sizes + stops)',
        '  pause / resume         — pause/resume the AGENT locally (vault pause() is owner-only)',
        '  help                   — this list',
        'Note: set/pause act on the agent only. The agent key is the vault `agent`,',
        'not the owner, so it can never call vault setLimits/pause/unpause on-chain.',
      ].join('\n');
      case 'status': return this.statusText();
      case 'price': {
        try {
          const { price: spot } = await this.spotPrice();
          const [t5, t60] = await Promise.all([this.twap(300), this.twap(3600)]);
          return `WETH $${spot.toFixed(2)} | TWAP5 $${t5.toFixed(2)} | TWAP60 $${t60.toFixed(2)} | gap ${(((t5 - t60) / t60) * 100).toFixed(2)}%`;
        } catch (e) { return `price feed unavailable: ${e.message.slice(0, 150)}`; }
      }
      case 'pause': this.state.paused = true; saveState(this.state); return 'agent paused locally — no trades until `resume`. (Vault on-chain pause() is owner-only; this does not call it.)';
      case 'resume': this.state.paused = false; saveState(this.state); return 'agent resumed.';
      case 'set': {
        const [what, val] = rest;
        if (what === 'stop-loss') {
          const pct = Number(val);
          if (!pct || pct <= 0 || pct > 50) return 'usage: set stop-loss <pct>  (e.g. 10 for -10%, 1–50)';
          this.state.limits.stopLossBps = Math.round(pct * 100); saveState(this.state);
          return `local stop-loss set to -${pct}% (agent-side only; vault setLimits is owner-only).`;
        }
        if (what === 'max-trade') {
          const amt = Number(val);
          if (!amt || amt <= 0) return 'usage: set max-trade <amount>  (max USDT per BUY, e.g. 50)';
          // Stored as a USDT cap; the 25%-of-vault rule still applies as the tighter bound.
          this.state.limits.maxTradeUsdt = amt; saveState(this.state);
          return `local max-trade set to ${amt} USDT per BUY (agent-side cap; the ${this.limits.maxTradePct}% of vault USDT rule still applies).`;
        }
        if (what === 'risk') {
          const preset = RISK_PRESETS[val?.toLowerCase()];
          if (!preset) return 'usage: set risk <low|medium|high>';
          this.state.limits = { ...this.limits, ...preset };
          this.state.risk = val.toLowerCase(); saveState(this.state);
          return `risk preset '${val.toLowerCase()}' applied: max-trade ${preset.maxTradePct}%, stop-loss -${preset.stopLossBps / 100}%, take-profit +${preset.takeProfitBps / 100}%, daily-loss -${preset.dailyLossLimitBps / 100}%.`;
        }
        return 'unknown set command. Try: set stop-loss <pct> | set max-trade <amount> | set risk <low|medium|high>';
      }
      default: return `unknown command '${head}'. Type \`help\`.`;
    }
  }
}

export function loadPrivateKey() {
  if (process.env.AGENT_PRIVATE_KEY) return process.env.AGENT_PRIVATE_KEY.trim();
  const file = process.env.AGENT_KEY_FILE;
  if (file) {
    const p = path.resolve(file);
    if (!fs.existsSync(p)) throw new Error(`AGENT_KEY_FILE not found: ${p}`);
    const stat = fs.statSync(p);
    if ((stat.mode & 0o777) !== 0o600) {
      console.warn(`WARNING: key file ${p} is mode ${(stat.mode & 0o777).toString(8)}, expected 600 — fix with chmod 600`);
    }
    const content = fs.readFileSync(p, 'utf8').trim();
    // File may be a bare key or `KEY=...` / JSON {"privateKey": "..."}.
    const m = content.match(/0x[0-9a-fA-F]{64}/) || content.match(/[0-9a-fA-F]{64}/);
    if (!m) throw new Error(`no private key found in ${p}`);
    return m[0].startsWith('0x') ? m[0] : '0x' + m[0];
  }
  return null;
}

// Self-test: strategy decisions on synthetic TWAP series (no chain, no tx).
export function selfTest() {
  const results = [];
  const check = (name, got, want) => {
    const ok = got === want;
    results.push({ name, got, want, ok });
    console.log(`  ${ok ? 'PASS' : 'FAIL'} ${name}: got ${got}, want ${want}`);
  };
  const rising = [{ price: 3000 }, { price: 3020 }, { price: 3050 }];
  const flat = [{ price: 3000 }, { price: 3000 }, { price: 3000 }];
  const falling = [{ price: 3050 }, { price: 3020 }, { price: 3000 }];
  const L = DEFAULT_LIMITS;
  check('buy: TWAP5 +1% & rising slope', decideBuy({ twap5: 3030, twap60: 3000, twap5History: rising, limits: L }).action, 'buy');
  check('hold: TWAP5 +0.2% (below 0.5% threshold)', decideBuy({ twap5: 3006, twap60: 3000, twap5History: rising, limits: L }).action, 'hold');
  check('hold: TWAP5 +1% but flat slope', decideBuy({ twap5: 3030, twap60: 3000, twap5History: flat, limits: L }).action, 'hold');
  check('hold: TWAP5 below TWAP60', decideBuy({ twap5: 2970, twap60: 3000, twap5History: falling, limits: L }).action, 'hold');
  check('sell: -10% stop-loss (firm)', decideSell({ entryPrice: 3000, price: 2700, twap5History: rising, limits: L }).action, 'sell');
  check('sell: -12% stop-loss even with rising momentum', decideSell({ entryPrice: 3000, price: 2640, twap5History: rising, limits: L }).action, 'sell');
  check('sell: +25% take-profit', decideSell({ entryPrice: 3000, price: 3750, twap5History: rising, limits: L }).action, 'sell');
  check('hold: +15% and momentum rising', decideSell({ entryPrice: 3000, price: 3450, twap5History: rising, limits: L }).action, 'hold');
  check('sell: +15% and momentum fading', decideSell({ entryPrice: 3000, price: 3450, twap5History: falling, limits: L }).action, 'sell');
  check('hold: +5% inside band', decideSell({ entryPrice: 3000, price: 3150, twap5History: rising, limits: L }).action, 'hold');
  check('hold: -5% inside band (above stop)', decideSell({ entryPrice: 3000, price: 2850, twap5History: falling, limits: L }).action, 'hold');
  const passed = results.filter((r) => r.ok).length;
  console.log(`  ${passed}/${results.length} strategy checks passed`);
  return { passed, total: results.length, results };
}
