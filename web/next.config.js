import os from 'node:os';

// The dev server listens on the LAN so a phone can open the viewer (AR needs a real phone).
// Next blocks dev requests from other origins unless they are listed here.
const lanAddresses = Object.values(os.networkInterfaces())
  .flat()
  .filter((a) => a && a.family === 'IPv4' && !a.internal)
  .map((a) => a.address);

/** @type {import('next').NextConfig} */
export default {
  allowedDevOrigins: lanAddresses,
};
