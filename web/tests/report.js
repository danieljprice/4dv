// Send test results back to the dev server (web/serve.py saves them to a file),
// so tests run by hand in any browser can be read without copying them out.
export function report(name, results) {
  const browser = navigator.userAgent;
  return fetch(`/report?name=${encodeURIComponent(name)}`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ browser, date: new Date().toISOString(), results }),
  }).catch(() => {});   // no report endpoint (e.g. another static server): ignore
}
