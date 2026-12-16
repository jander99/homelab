// The worker reads some settings (CLAUDE_MEM_LOCAL_API_TOKEN among them) from
// settings.json only, never from the environment. Copy every CLAUDE_MEM_* env
// var into the file at each start so Kubernetes stays the source of truth.
import { existsSync, mkdirSync, readFileSync, writeFileSync, chmodSync } from 'node:fs';
import { join } from 'node:path';

const dir = process.env.CLAUDE_MEM_DATA_DIR;
const file = join(dir, 'settings.json');
mkdirSync(dir, { recursive: true });

const settings = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : {};
for (const [key, value] of Object.entries(process.env)) {
  if (key.startsWith('CLAUDE_MEM_')) settings[key] = value;
}
writeFileSync(file, JSON.stringify(settings, null, 2), { mode: 0o600 });
chmodSync(file, 0o600);
