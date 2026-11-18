import { spawn } from 'node:child_process';

/**
 * Run a command. Resolves with { stdout, stderr } on exit code 0, rejects otherwise.
 * `onLine` receives each stdout line as it arrives (used for scanforge's JSON progress).
 */
export function run(cmd, args, { onLine, cwd } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(cmd, args, { cwd, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';
    let pending = '';

    child.stdout.on('data', (chunk) => {
      const text = chunk.toString();
      stdout += text;
      if (!onLine) return;
      pending += text;
      const lines = pending.split('\n');
      pending = lines.pop();
      for (const line of lines) if (line.trim()) onLine(line);
    });
    child.stderr.on('data', (chunk) => { stderr += chunk.toString(); });

    child.on('error', (err) => reject(new Error(`Could not start ${cmd}: ${err.message}`)));
    child.on('close', (code) => {
      if (onLine && pending.trim()) onLine(pending);
      if (code === 0) resolve({ stdout, stderr });
      else reject(new Error(`${cmd} exited with code ${code}\n${stderr.slice(-2000)}`));
    });
  });
}

/** Parse a line as JSON, or return null. */
export function tryJson(line) {
  try { return JSON.parse(line); } catch { return null; }
}
