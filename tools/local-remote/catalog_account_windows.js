({
  needsVerification() {
    return !!document.querySelector(
      '#challenge-form, #cf-challenge-running, #challenge-stage, .cf-turnstile') ||
      /^(just a moment|un momento|attention required)/i.test(document.title);
  },

  openSearchResult() {
    // Google may show a consent dialog over the results. Let the user answer it.
    if ([...document.querySelectorAll('dialog[open], [aria-modal=true]')].some(dialog =>
      dialog.getClientRects().length && getComputedStyle(dialog).visibility === 'visible')) return false;
    for (const link of document.querySelectorAll('#search a[href]')) {
      if (!link.querySelector('h3') || link.closest('#tads, #tadsb, [data-text-ad]')) continue;
      let url = new URL(link.href);
      if (url.origin === location.origin) {
        if (url.pathname === '/url') {
          url = URL.parse(url.searchParams.get('url') || url.searchParams.get('q') || '');
        } else if (url.pathname === '/goto') {
          // This Google redirect uses an opaque URL; match the displayed homepage.
          url = URL.parse(link.querySelector('cite')?.textContent.trim() || '');
          if (url?.pathname !== '/') continue;
        }
      }
      if (!url || (url.origin !== 'https://ultrastar-es.org' && url.origin !== 'https://www.ultrastar-es.org') ||
          url.username || url.password) continue;
      link.target = '_self';
      link.click();
      return true;
    }
    return false;
  },

  inspect() {
    const verification = this.needsVerification();
    const forum = location.pathname === '/foro/ucp.php';
    const login = forum && !!document.querySelector('input[type=password]');
    const logout = [...document.querySelectorAll('a[href]')].map(link => new URL(link.href))
      .filter(url => url.origin === location.origin && url.pathname === '/foro/ucp.php' &&
        url.searchParams.get('mode') === 'logout');
    const text = login ? document.body.innerText : '';
    return {
      verification, login, logout: (logout.find(url => url.searchParams.has('sid')) || logout[0])?.href || '',
      catalog: /^\/(es|en)\/canciones\/?$/.test(location.pathname),
      invalidForm: /el formulario enviado no era válido|the submitted form was invalid/i.test(text),
      incorrectPassword: /ha especificado una contraseña incorrecta|you have specified an incorrect password/i.test(text),
    };
  },

  submit(username, password) {
    if (!['https://ultrastar-es.org', 'https://www.ultrastar-es.org'].includes(location.origin) ||
        location.pathname !== '/foro/ucp.php' || this.inspect().verification) return false;
    for (const pass of document.querySelectorAll('input[type=password][name=password]')) {
      const form = pass.form;
      if (!form || form.method !== 'post') continue;
      const action = new URL(form.action);
      if (action.origin !== location.origin || action.pathname !== '/foro/ucp.php' ||
          action.searchParams.get('mode') !== 'login') continue;
      const user = form.querySelector('input[name=username]');
      const submit = form.querySelector('input[type=submit][name=login], button[type=submit][name=login]');
      const ready = field => field?.getClientRects().length && !field.matches(':disabled, [readonly]');
      if (!ready(user) || !ready(pass) || !ready(submit) ||
          submit.matches('[formaction], [formmethod], [formtarget]') || !['', '_self'].includes(form.target)) continue;
      const remember = form.querySelector('input[type=checkbox][name=autologin]:enabled');
      if (remember) remember.checked = true;
      user.value = username;
      pass.value = password;
      try { submit.click(); } finally { pass.value = ''; }
      return true;
    }
    return false;
  },

  catalog() {
    const songs = [];
    for (const heading of document.querySelectorAll('h2,h3,h4')) {
      const artists = [...heading.querySelectorAll('a[href]')].filter(link => {
        const url = new URL(link.href);
        return url.origin === location.origin && /^\/(es|en)\/canciones\/?$/.test(url.pathname) &&
          url.searchParams.has('artista') && !url.searchParams.has('cancion');
      });
      if (!artists.length) continue;
      const range = document.createRange();
      range.selectNodeContents(heading);
      range.setStartAfter(artists[artists.length - 1]);
      const title = range.toString().replace(/\s+/g, ' ').trim().replace(/^[-–—:·|]\s*/, '');
      const artist = artists.map(link => link.textContent.trim()).join(', ');
      if (!title || !artist) continue;
      const row = heading.closest('li,article,tr,.card');
      const links = [...(row?.querySelectorAll('a[href]') || [])].map(link => new URL(link.href));
      const downloads = [...new Set(links.filter(url => this.torrentPath(url)).map(url => url.href))];
      const song = { title: title.slice(0, 180), artist: artist.slice(0, 180), download: downloads.length === 1 ? downloads[0] : '' };
      // Cross-origin covers are read by the host from WebView2's image response.
      const image = [...(row?.querySelectorAll('img') || [])]
        .find(item => item.naturalWidth >= 64 && item.naturalHeight >= 64);
      if (image && new URL(image.currentSrc, location.href).origin !== location.origin) {
        song.coverSource = image.currentSrc;
      } else if (image) {
        try {
          const canvas = document.createElement('canvas');
          const scale = Math.min(1, 240 / Math.max(image.naturalWidth, image.naturalHeight));
          canvas.width = Math.round(image.naturalWidth * scale);
          canvas.height = Math.round(image.naturalHeight * scale);
          canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
          const data = canvas.toDataURL('image/jpeg', 0.65).split(',')[1];
          if (data?.length <= 43692) song.cover = data;
        } catch { /* Cross-origin images may not be readable. */ }
      }
      songs.push(song);
      if (songs.length === 30) break;
    }
    const current = new URL(location.href);
    const page = Number(current.searchParams.get('pagina') || 1);
    current.searchParams.delete('pagina');
    current.searchParams.sort();
    const next = [...document.querySelectorAll('a[href]')].some(link => {
      const target = new URL(link.href);
      if (target.origin !== current.origin || target.pathname !== current.pathname ||
          Number(target.searchParams.get('pagina')) !== page + 1) return false;
      target.searchParams.delete('pagina');
      target.searchParams.sort();
      return target.search === current.search;
    });
    return { songs, page, next };
  },

  torrentPath(url) {
    return url.origin === location.origin && !url.username && !url.password &&
      /^\/(es|en)\/canciones\/descargar\/torrent\/(?:[A-Za-z0-9_+=/-]|%2[BbFf]|%3[Dd])+$/.test(url.pathname);
  },

  async torrent(address) {
    const target = new URL(address);
    if (!this.torrentPath(target)) return { state: 'catalog_song_unavailable' };
    const result = await fetch(target, {
      mode: 'same-origin', credentials: 'same-origin', signal: AbortSignal.timeout(15000),
    });
    if (result.headers.get('cf-mitigated')?.toLowerCase() === 'challenge') return { state: 'verification_required' };
    const final = new URL(result.url);
    if (result.status === 401 || (final.pathname === '/foro/ucp.php' && final.searchParams.get('mode') === 'login')) {
      return { state: 'catalog_login_required' };
    }
    if (!result.ok || !result.body || /text\/html|application\/xhtml/i.test(result.headers.get('content-type') || '')) return {};
    const reader = result.body.getReader();
    const parts = [];
    let length = 0;
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      length += value.length;
      if (length > 2 * 1024 * 1024) { await reader.cancel(); return {}; }
      for (let offset = 0; offset < value.length; offset += 8192) {
        parts.push(String.fromCharCode(...value.subarray(offset, offset + 8192)));
      }
    }
    return parts[0]?.startsWith('d') ? { data: btoa(parts.join('')) } : {};
  },
})
