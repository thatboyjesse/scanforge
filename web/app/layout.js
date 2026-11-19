import './globals.css';

export const metadata = {
  title: 'Viewer test bench',
  description: 'Test the ScanForge 3D viewer on local scans at phone, tablet and desktop sizes, embedded, and in AR.',
};

export default function RootLayout({ children }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
