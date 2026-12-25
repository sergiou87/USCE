const target = new URL(downloadUrl);
if (!origins.includes(location.origin)
    || target.origin !== location.origin
    || !/^\/(es|en)\/canciones\/descargar\/torrent\/(?:[A-Za-z0-9_+=/-]|%2[BbFf]|%3[Dd])+$/.test(target.pathname)) {
  return { error: 'Abre la canción desde el catálogo oficial.' };
}
if (!catalogSignedIn()) return { loginRequired: true };
const timeout = new AbortController();
const timer = setTimeout(() => timeout.abort(), 15000);
try {
  const response = await fetch(target.href, {
    mode: 'same-origin', credentials: 'same-origin', signal: timeout.signal,
  });
  if (response.headers.get('cf-mitigated')?.trim().toLowerCase() === 'challenge') {
    return { blocked: true, challenge: true };
  }
  if (response.status === 401 || isForumAction(new URL(response.url || target.href), 'login')) {
    return { loginRequired: true };
  }
  const blocked = response.status === 403;
  const body = response.body;
  if (!body) {
    if (blocked) return { blocked: true };
    return { error: 'El catálogo no entregó el torrent. Comprueba el login o la verificación de Cloudflare.' };
  }
  const html = /(?:text\/html|application\/xhtml\+xml)/i.test(response.headers.get('content-type') || '');
  // Inspect a bounded prefix of an HTML response; never display or execute it.
  const htmlLimit = 16 * 1024;
  const inspectOnly = html || !response.ok;
  const reader = body.getReader();
  const chunks = [];
  let length = 0;
  while (true) {
    const { done, value: chunk } = await reader.read();
    if (done) break;
    const value = inspectOnly ? chunk.subarray(0, htmlLimit - length) : chunk;
    length += value.length;
    if (length > limit) {
      await reader.cancel();
      return { error: 'El archivo .torrent supera los 2 MB.' };
    }
    for (let offset = 0; offset < value.length; offset += 8192) {
      chunks.push(String.fromCharCode(...value.subarray(offset, offset + 8192)));
    }
    if (inspectOnly && length === htmlLimit) {
      await reader.cancel();
      break;
    }
  }
  const data = chunks.join('');
  if (html || data.trimStart().startsWith('<')) {
    const prefix = data.slice(0, htmlLimit);
    if (/\/cdn-cgi\/challenge-platform\/|\b(?:challenge-form|cf-challenge-running|challenge-stage|cf-turnstile)\b|challenges\.cloudflare\.com\/turnstile\/|<title>\s*(?:just a moment|un momento|attention required)/i.test(prefix)) {
      return { blocked: true, challenge: true };
    }
    if (/<input\b[^>]*\btype\s*=\s*["']?password\b/i.test(prefix)) return { loginRequired: true };
    if (blocked) return { blocked: true };
    return { error: 'El catálogo devolvió una página web. Comprueba que has iniciado sesión.' };
  }
  if (blocked) return { blocked: true };
  if (!response.ok) return { error: 'El catálogo no entregó el torrent.' };
  if (!data.startsWith('d')) return { error: 'UltraStar España no devolvió un archivo .torrent.' };
  return { data: btoa(data) };
} catch (_) {
  return { error: 'No se pudo leer el torrent en esta sesión. Puedes abrir el catálogo en el navegador e importarlo.' };
} finally {
  clearTimeout(timer);
}
