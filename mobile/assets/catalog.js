const torrent = /^\/(es|en)\/canciones\/descargar\/torrent\/(?:[A-Za-z0-9_+=/-]|%2[BbFf]|%3[Dd])+$/;
const text = (element) => element.textContent.replace(/\s+/g, ' ').trim();

const access = catalogAccess();
if (access !== 'catalogue') return { state: access };
const signedIn = catalogSignedIn();

const headings = [...document.querySelectorAll('h2, h3, h4')].map((heading) => {
  const artists = [...heading.querySelectorAll('a[href]')].filter((link) => {
    const url = new URL(link.href, location.href);
    return url.origin === location.origin && catalogue.test(url.pathname)
      && url.searchParams.has('artista') && !url.searchParams.has('cancion');
  });
  if (!artists.length) return null;

  const titleRange = document.createRange();
  titleRange.selectNodeContents(heading);
  titleRange.setStartAfter(artists[artists.length - 1]);
  const title = titleRange.toString().replace(/\s+/g, ' ').trim().replace(/^(?:[-–—:·|]\s*)+/, '');
  if (!title) return null;
  return { row: heading.closest('li, article, tr, .card'), title, artist: artists.map(text).join(', ') };
}).filter(Boolean);

const artwork = async (row) => {
  const images = [...(row?.querySelectorAll('img') || [])];
  const image = images.find((item) => item.naturalWidth >= 64 && item.naturalHeight >= 64)
    || images.find((item) => !item.width || !item.height || (item.width >= 48 && item.height >= 48));
  const background = row?.querySelector('[style*="background-image"]')?.style.backgroundImage
    || row?.style.backgroundImage;
  const source = image?.dataset.src || image?.dataset.lazySrc || image?.currentSrc || image?.getAttribute('src')
    || background?.match(/^url\(["']?(.*?)["']?\)$/)?.[1];
  if (!source) return null;
  let url;
  try {
    url = new URL(source, location.href);
  } catch (_) {
    return null;
  }
  const embedded = /^data:image\/(?:jpeg|png|webp|gif);base64,/i.test(source);
  if (!embedded && (url.protocol !== 'https:' || url.username || url.password)) return null;
  if (!embedded && url.origin !== location.origin && !origins.includes(url.origin)) return url.href;

  // Use the catalogue's WebView session for cover art protected by the site.
  const cover = image?.currentSrc === url.href && image.naturalWidth ? image : new Image();
  if (cover !== image) {
    if (!embedded && url.origin !== location.origin) cover.crossOrigin = 'use-credentials';
    cover.src = url.href;
  }
  let timer;
  try {
    if (!cover.complete || !cover.naturalWidth) {
      await Promise.race([cover.decode(), new Promise((resolve) => { timer = setTimeout(resolve, 2000); })]);
    }
    if (!cover.naturalWidth || !cover.naturalHeight) return null;
    const canvas = document.createElement('canvas');
    const scale = Math.min(1, 160 / Math.max(cover.naturalWidth, cover.naturalHeight));
    canvas.width = Math.max(1, Math.round(cover.naturalWidth * scale));
    canvas.height = Math.max(1, Math.round(cover.naturalHeight * scale));
    canvas.getContext('2d').drawImage(cover, 0, 0, canvas.width, canvas.height);
    return canvas.toDataURL('image/jpeg', 0.8);
  } catch (_) {
    return null;
  } finally {
    clearTimeout(timer);
  }
};

const songs = await Promise.all(headings.map(async ({ row, title, artist }) => {
  const candidates = [...(row?.querySelectorAll('a[href*="/canciones/descargar/torrent/"]') || [])]
    .filter((link) => link.origin === location.origin && torrent.test(link.pathname));
  const urls = [...new Set(candidates.map((link) => link.href))];
  return { title, artist, torrent: signedIn && urls.length === 1 ? urls[0] : null, thumbnail: await artwork(row) };
}));

const current = new URL(location.href);
const page = Number(current.searchParams.get('pagina') || 1);
current.searchParams.delete('pagina');
current.searchParams.sort();
const pages = new Map();
for (const link of document.querySelectorAll('a[href]')) {
  const url = new URL(link.href, location.href);
  if (url.origin !== current.origin || url.pathname !== current.pathname) continue;
  const number = Number(url.searchParams.get('pagina') || (/^1$/.test(text(link)) ? 1 : 0));
  if (!Number.isSafeInteger(number) || number < 1) continue;
  const target = url.href;
  url.searchParams.delete('pagina');
  url.searchParams.sort();
  if (url.search === current.search) pages.set(number, target);
}

const body = document.body ? text(document.body) : '';
if (!songs.length && !/no (?:hay canciones|hay resultados|se (?:han encontrado|encontraron) canciones)|mostrando 0 canciones|no (?:songs|results) (?:found|to display)|showing 0 songs/i.test(body)) {
  return { state: 'unknown' };
}
return { state: 'catalogue', signedIn, songs, page, userAgent: navigator.userAgent, previous: pages.get(page - 1), next: pages.get(page + 1) };
