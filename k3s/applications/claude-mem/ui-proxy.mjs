// claude-mem serves its Work view (review, rules, focus, setup) only to
// requests from its own machine. This sidecar shares the pod's loopback and
// presents memory-ui requests as local. It adds no credentials: the worker
// still checks the API token, which Authentik supplies.
import http from 'node:http';

const PUBLIC_HOST = 'memory-ui.homelab.properties';
const PUBLIC_ORIGIN = `https://${PUBLIC_HOST}`;
const LOCAL_HOST = '127.0.0.1:37700';
const LOCAL_ORIGIN = `http://${LOCAL_HOST}`;

// Node as PID 1 ignores SIGTERM unless told otherwise.
process.on('SIGTERM', () => process.exit(0));

http.createServer((req, res) => {
  const headers = { ...req.headers };
  // Rewriting Origin would defeat the worker's cross-site check, so make it here.
  if (headers.host !== PUBLIC_HOST || (headers.origin && headers.origin !== PUBLIC_ORIGIN)) {
    res.writeHead(403).end('Forbidden');
    return;
  }
  headers.host = LOCAL_HOST;
  if (headers.origin) headers.origin = LOCAL_ORIGIN;
  if (headers.referer?.startsWith(`${PUBLIC_ORIGIN}/`)) {
    headers.referer = LOCAL_ORIGIN + headers.referer.slice(PUBLIC_ORIGIN.length);
  }
  for (const name of Object.keys(headers)) {
    if (name === 'forwarded' || name === 'x-real-ip' || name.startsWith('x-forwarded-')) delete headers[name];
  }

  const upstream = http.request(
    { host: '127.0.0.1', port: 37700, method: req.method, path: req.url, headers },
    (reply) => {
      res.writeHead(reply.statusCode, reply.headers);
      reply.pipe(res);
    },
  );
  upstream.on('error', () => (res.headersSent ? res.destroy() : res.writeHead(502).end()));
  res.on('close', () => upstream.destroy());
  req.pipe(upstream);
}).listen(37701, '0.0.0.0');
