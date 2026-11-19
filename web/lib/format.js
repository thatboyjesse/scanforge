export function formatBytes(bytes) {
  if (bytes == null) return '–';
  if (bytes >= 1e6) return `${(bytes / 1e6).toFixed(bytes >= 1e7 ? 0 : 2)} MB`;
  return `${Math.round(bytes / 1e3)} KB`;
}

/** "16 × 13.7 × 7 cm" (W × D × H), the way the viewer shows it. */
export function formatDims(size) {
  if (!size) return '';
  const cm = (m) => {
    const v = m * 100;
    return v >= 10 ? String(Math.round(v * 10) / 10) : v.toFixed(1);
  };
  return `${cm(size.width)} × ${cm(size.depth)} × ${cm(size.height)} cm`;
}

export function formatDate(iso) {
  return new Date(iso).toLocaleString('en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
}
