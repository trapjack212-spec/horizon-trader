// Horizon Trader — agent runner.
//   node agent.js --network testnet --dry-run [--once] [--interval 60]
//   node agent.js --network mainnet --dry-run --once   (read-only price check)
//   node agent.js --self-test                          (strategy logic, no chain)
// Live trading (real tx) needs a deployed vault + pool in config + AGENT_PRIVATE_KEY
// or AGENT_KEY_FILE. NEVER run live against mainnet until the vault is deployed
// and the operator explicitly approves it.
import 'node:fs';
import { Trader, loadConfig, selfTest, loadState } from './lib/trader.js';

function parseArgs(argv) {
  const a = { network: process.env.NETWORK || 'testnet', dryRun: false, once: false, intervalSec: 60, selfTest: false, chat: false };
  for (let i = 0; i < argv.length; i++) {
    const t = argv[i];
    if (t === '--network') a.network = argv[++i];
    else if (t === '--dry-run') a.dryRun = true;
    else if (t === '--once') a.once = true;
    else if (t === '--interval') a.intervalSec = Number(argv[++i]) || 60;
    else if (t === '--self-test') a.selfTest = true;
    else if (t === '--chat') a.chat = true;
    else if (t === '--live') a.dryRun = false;
  }
  return a;
}

const args = parseArgs(process.argv.slice(2));

if (args.selfTest) {
  console.log('Horizon Trader — strategy self-test (synthetic data, no chain, no tx)');
  const { passed, total } = selfTest();
  process.exit(passed === total ? 0 : 1);
}

const cfg = loadConfig(args.network);
const trader = new Trader(cfg, { dryRun: args.dryRun });

console.log(`Horizon Trader agent — ${cfg.network} (chain ${cfg.chainId}, ${cfg.rpcUrl})`);
console.log(`mode: ${args.dryRun ? 'DRY-RUN (paper trades only, no tx)' : 'LIVE (real vault.trade tx)'}`);
console.log(`pool: ${cfg.pool} | vault: ${cfg.vault} | router: ${cfg.router}`);
if (!args.dryRun) console.log('WARNING: live mode — real transactions will be sent from the agent key.');
const state = loadState();
console.log(`limits: max-trade ${trader.limits.maxTradePct}% | stop-loss -${trader.limits.stopLossBps / 100}% | take-profit +${trader.limits.takeProfitBps / 100}% | daily-loss -${trader.limits.dailyLossLimitBps / 100}% | risk ${state.risk}${state.paused ? ' | PAUSED' : ''}`);

async function cycle(n) {
  console.log(`\n[${new Date().toISOString()}] cycle ${n} — evaluating...`);
  try {
    await trader.evaluate();
  } catch (e) {
    console.log(`  cycle error: ${e.message.slice(0, 300)}`);
  }
}

if (args.chat) {
  // Interactive chat loop in-process (same as chat.js, but sharing this trader).
  const { createInterface } = await import('node:readline');
  const rl = createInterface({ input: process.stdin, output: process.stdout, prompt: 'horizon> ' });
  console.log('Chat mode — type `help` for commands, `exit` to quit. The agent loop keeps running.');
  rl.prompt();
  rl.on('line', async (line) => {
    if (line.trim().toLowerCase() === 'exit') { rl.close(); process.exit(0); }
    console.log(await trader.handleCommand(line));
    rl.prompt();
  });
}

if (args.once) {
  await cycle(1);
  process.exit(0);
}

let n = 0;
await cycle(++n);
setInterval(() => cycle(++n), args.intervalSec * 1000);
console.log(`looping every ${args.intervalSec}s — Ctrl+C to stop (chat: run \`node chat.js\` in another terminal)`);
