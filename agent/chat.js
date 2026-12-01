// Horizon Trader — conversational CLI.
//   node chat.js [--network testnet|mainnet] [--dry-run]
// Commands: status | price | set stop-loss <pct> | set max-trade <amount> |
//           set risk <low|medium|high> | pause | resume | help | exit
import { createInterface } from 'node:readline';
import { Trader, loadConfig } from './lib/trader.js';

const argv = process.argv.slice(2);
const network = argv[argv.indexOf('--network') + 1] || process.env.NETWORK || 'testnet';
const dryRun = argv.includes('--dry-run');

const cfg = loadConfig(network);
const trader = new Trader(cfg, { dryRun });

console.log(`Horizon Trader chat — ${network} (chain ${cfg.chainId})${dryRun ? ' [DRY-RUN]' : ''}`);
console.log('Type `help` for commands, `exit` to quit.');
const rl = createInterface({ input: process.stdin, output: process.stdout, prompt: 'horizon> ' });
rl.prompt();
rl.on('line', async (line) => {
  if (line.trim().toLowerCase() === 'exit') { rl.close(); process.exit(0); }
  try {
    console.log(await trader.handleCommand(line));
  } catch (e) {
    console.log(`error: ${e.message}`);
  }
  rl.prompt();
});
