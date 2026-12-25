const origins = ['https://ultrastar-es.org', 'https://www.ultrastar-es.org'];
const catalogue = /^\/(es|en)\/canciones\/?$/;

const isForumAction = (url, mode) => origins.includes(url.origin)
  && url.pathname === '/foro/ucp.php' && new URLSearchParams(url.search).get('mode') === mode;

const catalogSignedIn = () => origins.includes(location.origin)
  && [...document.links].some((link) => isForumAction(link, 'logout'));

const catalogAccess = () => {
  if (!origins.includes(location.origin)) return 'unknown';
  const login = document.querySelector('input[type="password"]');
  if (document.querySelector('#challenge-form, #cf-challenge-running, #challenge-stage, script[src*="/cdn-cgi/challenge-platform/"]')
      || /^(just a moment|un momento|attention required)/i.test(document.title)
      || /\/cdn-cgi\/challenge-platform\//.test(location.pathname)
      || (!login && document.querySelector('.cf-turnstile, iframe[src^="https://challenges.cloudflare.com/"]'))) {
    return 'verification';
  }
  if (catalogue.test(location.pathname)) return 'catalogue';
  if (/^\/(?:es|en)\/?$/.test(location.pathname)) return 'website';
  if (login && location.pathname !== '/') return 'login';
  if ([...document.links].some((link) => origins.includes(link.origin) && catalogue.test(link.pathname))) {
    return 'website';
  }
  return login ? 'login' : 'unknown';
};
