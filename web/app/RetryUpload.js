'use client';

import { useRouter } from 'next/navigation';
import { useState } from 'react';

const DETAILS = [
  ['preview', 'Preview (fastest, rough)'],
  ['reduced', 'Reduced'],
  ['medium', 'Medium (default)'],
  ['full', 'Full (sharper, slower)'],
  ['raw', 'Raw (largest)'],
];

/** Re-run a failed iPhone upload with another detail level and/or "hard product" sensitivity. */
export default function RetryUpload({ id, kind, options }) {
  const router = useRouter();
  const [detail, setDetail] = useState(options?.detail ?? 'medium');
  // A failed normal-sensitivity build is most often a hard product; suggest high next.
  const [hard, setHard] = useState(options?.sensitivity !== 'high');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);

  async function retry() {
    setBusy(true);
    setError(null);
    const res = await fetch(`/api/uploads/${encodeURIComponent(id)}/retry`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ detail, sensitivity: hard ? 'high' : 'normal' }),
    });
    if (!res.ok) {
      setError((await res.json().catch(() => null))?.error ?? `HTTP ${res.status}`);
      setBusy(false);
      return;
    }
    router.refresh();
  }

  return (
    <div className="retry">
      {kind === 'photos' && (
        <>
          <select value={detail} onChange={(e) => setDetail(e.target.value)} aria-label="Detail level" disabled={busy}>
            {DETAILS.map(([value, label]) => <option key={value} value={value}>{label}</option>)}
          </select>
          <label className="small">
            <input type="checkbox" checked={hard} onChange={(e) => setHard(e.target.checked)} disabled={busy} />
            {' '}Hard product (black, shiny or plain)
          </label>
        </>
      )}
      <button type="button" className="btn primary small-btn" onClick={retry} disabled={busy}>
        {busy ? 'Starting…' : 'Retry on Mac'}
      </button>
      {error && <span className="error small">{error}</span>}
    </div>
  );
}
