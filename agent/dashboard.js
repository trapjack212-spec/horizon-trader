// Horizon Trader — minimal HTTP dashboard (no dependencies).
//   node dashboard.js [--network testnet|mainnet] [--dry-run] [--port 3000]
// Serves dashboard.html + JSON API:
//   GET  /api/status   -> live positions/P&L, prices, limits
//   POST /api/command  { "command": "status" } -> same chat commands as chat.js
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Trader, loadConfig } from './lib/trader.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const network = argv[argv.indexOf('--network') + 1] || process.env.NETWORK || 'testnet';
const dryRun = argv.includes('--dry-run');
const port = Number(argv[argv.indexOf('--port') + 1] || process.env.PORT || 3000);

const cfg = loadConfig(network);
const trader = new Trader(cfg, { dryRun });

async function apiStatus() {
  const status = { network, chainId: cfg.chainId, dryRun, ts: new Date().toISOString() };
  try {
    const { price: spot } = await trader.spotPrice();
    const [twap5, twap60] = await Promise.all([trader.twap(300), trader.twap(3600)]);
    status.spot = spot; status.twap5 = twap5; status.twap60 = twap60;
    status.gapPct = ((twap5 - twap60) / twap60) * 100;
  } catch (e) {
    status.priceError = e.message.slice(0, 200);
  }
  const position = await trader.getPosition().catch(() => null);
  status.position = position;
  if (position && status.spot) {
    const entry = trader.state.entryPrice || position.entryPrice;
    status.vaultValue = trader.vaultValue(position, status.spot);
    status.entryPrice = entry;
    status.pnlPct = entry && position.wethBalance > 0 ? ((status.spot - entry) / entry) * 100 : null;
    status.dayStartValue = trader.state.dayStartValue;
  }
  status.limits = trader.limits;
  status.risk = trader.state.risk;
  status.paused = trader.state.paused;
  status.twap5History = trader.state.twap5History;
  return status;
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://localhost:${port}`);
  if (req.method === 'GET' && url.pathname === '/') {
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(fs.readFileSync(path.join(__dirname, 'dashboard.html'), 'utf8'));
    return;
  }
  if (req.method === 'GET' && url.pathname === '/api/status') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(await apiStatus(), null, 2));
    return;
  }
  if (req.method === 'POST' && url.pathname === '/api/command') {
    let body = '';
    req.on('data', (c) => { body += c; });
    req.on('end', async () => {
      try {
        const { command } = JSON.parse(body || '{}');
        const output = await trader.handleCommand(String(command || ''));
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ output }));
      } catch (e) {
        res.writeHead(400, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: e.message }));
      }
    });
    return;
  }
  res.writeHead(404, { 'Content-Type': 'text/plain' });
  res.end('not found');
});

server.listen(port, () => {
  console.log(`Horizon Trader dashboard — http://localhost:${port} (${network}${dryRun ? ', dry-run' : ''})`);
  console.log('API: GET /api/status, POST /api/command {"command":"status"}');
});
