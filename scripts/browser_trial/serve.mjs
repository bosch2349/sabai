// The made-up sites on their own: node serve.mjs [port]. GET /hits tells what arrived, GET /forget clears it.
import { shop, hits } from './shop.mjs';
const [answer] = shop.listeners('request');
shop.removeAllListeners('request').on('request', (req, res) => {
  if (req.url === '/hits') return res.end(JSON.stringify(hits));
  if (req.url === '/forget') { hits.length = 0; return res.end('ok'); }
  answer(req, res);
});
shop.listen(+process.argv[2] || 8017, '127.0.0.1', () => console.log('ready'));
