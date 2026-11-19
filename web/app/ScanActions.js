'use client';

import { useRouter } from 'next/navigation';
import { useState } from 'react';

const api = (source, sku) => `/api/scans/${source}/${encodeURIComponent(sku)}`;

async function call(url, init) {
  const res = await fetch(url, init);
  if (!res.ok) throw new Error((await res.json().catch(() => null))?.error ?? `HTTP ${res.status}`);
}

/** Product name with an inline Rename form (scan page header). */
export function EditableName({ source, sku, name }) {
  const router = useRouter();
  const [editing, setEditing] = useState(false);
  const [value, setValue] = useState(name);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);

  async function save(event) {
    event.preventDefault();
    if (value.trim() === name) return setEditing(false);
    setBusy(true);
    setError(null);
    try {
      await call(api(source, sku), {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: value }),
      });
      setEditing(false);
      router.refresh();
    } catch (err) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  }

  if (!editing) {
    return (
      <div className="title-row">
        <h1>{name}</h1>
        <button type="button" className="btn small-btn" onClick={() => { setValue(name); setEditing(true); }}>
          Rename
        </button>
      </div>
    );
  }

  return (
    <form className="title-row" onSubmit={save}>
      <input
        className="name-input"
        value={value}
        onChange={(e) => setValue(e.target.value)}
        onKeyDown={(e) => e.key === 'Escape' && setEditing(false)}
        maxLength={120}
        autoFocus
        aria-label="Product name"
      />
      <button type="submit" className="btn primary small-btn" disabled={busy || !value.trim()}>Save</button>
      <button type="button" className="btn small-btn" onClick={() => setEditing(false)} disabled={busy}>Cancel</button>
      {error && <span className="error small">{error}</span>}
    </form>
  );
}

/** Delete button with a confirm step. `afterDelete`: 'home' (scan page) or 'refresh' (scan list). */
export function DeleteScanButton({ source, sku, name, afterDelete = 'home', compact = false }) {
  const router = useRouter();
  const [busy, setBusy] = useState(false);

  async function remove() {
    if (!window.confirm(`Delete “${name}”?\n\nThis removes output/${sku} (model, previews and report) from this Mac. It can't be undone.`)) return;
    setBusy(true);
    try {
      await call(api(source, sku), { method: 'DELETE' });
      if (afterDelete === 'home') router.push('/');
      router.refresh();
    } catch (err) {
      window.alert(`Could not delete: ${err.message}`);
      setBusy(false);
    }
  }

  return (
    <button
      type="button"
      className={compact ? 'card-delete' : 'btn danger'}
      onClick={remove}
      disabled={busy}
      aria-label={`Delete ${name}`}
      title="Delete"
    >
      {compact ? (
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 3h6l1 2h4v2H4V5h4l1-2Zm-3 6h12l-1 12H7L6 9Zm4 2v8h2v-8h-2Zm4 0v8h2v-8h-2Z" /></svg>
      ) : busy ? 'Deleting…' : 'Delete'}
    </button>
  );
}
