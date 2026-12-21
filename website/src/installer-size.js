export function installerSize(bytes) {
  const size = bytes < 1_000_000
    ? Math.max(1, Math.round(bytes / 1000)) + ' KB'
    : (bytes / 1_000_000).toFixed(2) + ' MB';
  return 'Only ' + size;
}
