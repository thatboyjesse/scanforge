export default function QcBadge({ report }) {
  const quality = report?.quality;
  if (!quality) return <span className="badge none">no QC</span>;
  return quality.pass
    ? <span className="badge pass">QC pass</span>
    : <span className="badge fail" title={quality.failed.join(', ')}>QC fail</span>;
}
