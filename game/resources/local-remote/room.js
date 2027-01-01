'use strict';

const find = id => document.getElementById(id);
const status = find('status');
const join = find('join');
const player = find('player');
const loadMore = find('load-more');
const previous = find('previous');
const views = document.querySelectorAll('nav button');
const fields = document.querySelectorAll('#espana-fields button');
const controller = find('controller-dialog');
const controllerButtons = document.querySelectorAll('[data-open-controller]');
const storageKey = 'usce-player-token';
let token = sessionStorage.getItem(storageKey) || '';
let snapshotId = '';
let songCount = 0;
let room = [];
let roomTimer;
let searchTimer;
let statusTimer;
let catalogSequence = 0;
let roomSequence = 0;
let playing;
let view = 'songs';
let guest;
let gameScreen;
let detailedSong;
let detailsSending = false;
let remoteSending = false;
let controllerOpener;
let source = 'installed';
let espanaPage = 1;
let espanaQuery = '';
let espanaField = 'all';
let retry = null;
let invitation = invitedRoom();
// An empty entry records that the song has no cover to show.
const roomCovers = new Map();
const covers = new WeakMap();
const coverObserver = new IntersectionObserver(entries => {
  for (const { target, isIntersecting } of entries) {
    if (!isIntersecting) continue;
    coverObserver.unobserve(target);
    if (target.isConnected) covers.get(target)?.();
  }
});

const messages = {
  join_required: 'This room ended. Get a new room code from UltraStar.',
  room_code_invalid: 'That room code did not match.',
  room_full: 'The room is full.',
  request_limit: 'The request limit has been reached. Try again after a song leaves the queue.',
  vote_limit: 'This request cannot accept more votes.',
  request_unavailable: 'This request is no longer open for voting.',
  song_unavailable: 'This song is no longer available.',
  catalog_song_unavailable: 'This result expired. Search again to request it.',
  expired: 'These search results expired. Search again.',
  catalog_account_busy: 'The server is busy with another catalog action. Try again in a moment.',
  catalog_account_unavailable: 'This karaoke room does not have an UltraStar España catalog.',
  catalog_login_required: 'The host needs to sign in to UltraStar España first.',
  verification_required: 'UltraStar España did not complete its browser check. Try again later.',
  permission_required: 'The owner has not granted this permission.',
  game_unavailable: 'This action is unavailable on the current UltraStar screen.',
  song_not_visible: 'This song is outside the current category or filter in UltraStar.',
  command_busy: 'Another game action is in progress. Try again in a moment.',
};

function invitedRoom() {
  return new URLSearchParams(location.hash.slice(1)).get('room');
}

async function api(route, args = {}) {
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  const response = await fetch(`/api/v1/${route}`, {
    method: 'POST', headers, body: JSON.stringify(args), signal: AbortSignal.timeout(5000),
  });
  const data = await response.json();
  if (!response.ok || data.error) {
    if (response.status === 401 && headers.Authorization === `Bearer ${token}`) leaveRoom();
    throw new Error(data.error || 'request_failed');
  }
  return data;
}

function notify(message, duration = 5000) {
  clearTimeout(statusTimer);
  status.textContent = message;
  if (message) statusTimer = setTimeout(() => { status.textContent = ''; }, duration);
}

function showError(error) {
  notify(messages[error.message] || 'Could not reach the room. Try again.');
}

function showView(name) {
  view = name;
  for (const button of views) {
    const selected = button.dataset.view === name;
    if (selected) button.setAttribute('aria-current', 'page');
    else button.removeAttribute('aria-current');
    find(button.getAttribute('aria-controls')).hidden = !selected;
  }
  const title = name[0].toUpperCase() + name.slice(1);
  find('title').textContent = title;
  document.title = `${title} · UltraStar Player Room`;
  window.scrollTo(0, 0);
}

function linkedView() {
  const name = location.hash.replace(/^#\//, '');
  return [...views].some(button => button.dataset.view === name && !button.hidden) ? name : 'songs';
}

// Back always returns to Songs, then leaves the room page.
function openView(name) {
  if (name === view) window.scrollTo(0, 0);
  else if (name === 'songs' && history.state?.fromSongs) history.back();
  else {
    if (view === 'songs') history.pushState({ fromSongs: true }, '', `#/${name}`);
    else history.replaceState(history.state, '', name === 'songs' ? location.pathname : `#/${name}`);
    showView(name);
  }
}

for (const button of views) button.onclick = () => openView(button.dataset.view);

function showStage() {
  const next = room.find(item => item.approved);
  const [label, title, artist] = playing
    ? ['Now playing', playing.title, playing.artist]
    : next
      ? ['Up next', next.title || 'Song unavailable', 'The host starts each song.']
      : ['Karaoke room', 'Nothing queued yet', 'Request a song to get started.'];
  find('stage-label').textContent = label;
  find('playing').textContent = title;
  find('artist').textContent = artist;
  const idle = !playing && !next;
  find('find-song').hidden = !idle;
  find('up-next').hidden = idle;
  find('queue').hidden = idle;
}

function leaveRoom() {
  clearTimeout(roomTimer);
  clearTimeout(searchTimer);
  token = '';
  find('song-details').close();
  showGuest(null);
  sessionStorage.removeItem(storageKey);
  catalogSequence++;
  clearSongs();
  roomSequence++;
  room = [];
  playing = null;
  forgetRoomCovers();
  player.hidden = true;
  join.hidden = false;
  find('connection').hidden = true;
  find('title').textContent = 'UltraStar';
  document.title = 'UltraStar Player Room';
  if (invitation) join.requestSubmit();
  else notify(messages.join_required);
}

function element(tag, className, text = '') {
  const node = document.createElement(tag);
  node.className = className;
  node.textContent = text;
  return node;
}

function emptyState(title, hint, label, action) {
  const item = element('li', 'empty');
  item.append(element('strong', '', title), element('p', '', hint));
  if (label) {
    const button = element('button', '', label);
    button.type = 'button';
    button.onclick = action;
    item.append(button);
  }
  return item;
}

async function fetchCover(catalogKey) {
  const session = token;
  const response = await fetch('/api/v1/songCover', {
    method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session}` },
    body: JSON.stringify({ catalogKey }), signal: AbortSignal.timeout(5000),
  });
  if (session !== token || (!response.ok && response.status !== 404)) throw new Error('cover_unavailable');
  return response.ok ? URL.createObjectURL(await response.blob()) : '';
}

function forgetRoomCovers(keep = new Set()) {
  for (const [key, url] of roomCovers) {
    if (keep.has(key)) continue;
    if (url) URL.revokeObjectURL(url);
    roomCovers.delete(key);
  }
}

function row(song, subtitle) {
  const item = document.createElement('li');
  const record = element('span', 'record');
  record.dataset.color = (song.title || '').split('').reduce((sum, c) => sum + c.charCodeAt(0), 0) % 5;
  const image = element('img', 'song-cover');
  image.alt = '';
  image.hidden = true;
  image.onload = () => { record.hidden = true; image.hidden = false; };
  item.append(record, image);
  const inRoom = 'approved' in song;
  if (song.cover && /^[A-Za-z0-9+/=]+$/.test(song.cover)) {
    image.src = `data:image/jpeg;base64,${song.cover}`;
  } else if (roomCovers.get(song.catalogKey)) {
    image.src = roomCovers.get(song.catalogKey);
  } else if (song.hasCover || (inRoom && song.available && !roomCovers.has(song.catalogKey))) {
    covers.set(record, async () => {
      try {
        const url = await fetchCover(song.catalogKey);
        if (inRoom && room.some(entry => entry.catalogKey === song.catalogKey)) {
          const cached = roomCovers.get(song.catalogKey);
          if (cached && url) URL.revokeObjectURL(url);
          else roomCovers.set(song.catalogKey, url);
          if (cached || url) image.src = cached || url;
          return;
        }
        if (!url) return;
        const release = () => URL.revokeObjectURL(url);
        if (!record.isConnected) { release(); return; }
        image.addEventListener('load', release, { once: true });
        image.addEventListener('error', release, { once: true });
        image.src = url;
      } catch { /* Keep the record placeholder if the cover is unavailable. */ }
    });
    coverObserver.observe(record);
  }
  const caption = element('button', 'track details-link', song.title || 'Song unavailable');
  caption.type = 'button';
  caption.onclick = () => openSongDetails(song);
  if (subtitle) caption.append(element('small', '', subtitle));
  item.append(caption);
  return item;
}

function showDetailsActions() {
  const actions = find('song-details-actions');
  actions.replaceChildren();
  const song = detailedSong;
  if (!song?.catalogKey || song.available === false || !(guest?.present || guest?.playSong)) return;
  const canPreview = gameScreen === 'song_select' || gameScreen === 'main_menu';
  const ready = button => gameScreen !== 'transition' && gameScreen !== 'boot' &&
    (button.dataset.songAction === 'guestPlaySong' || canPreview);
  const addAction = (label, route, success) => {
    const button = actionButton(label, song.title, async () => {
      detailsSending = true;
      for (const action of actions.querySelectorAll('button')) action.disabled = true;
      const feedback = find('song-details-status');
      feedback.textContent = '';
      try {
        await guestCommand(route, { catalogKey: song.catalogKey });
        if (detailedSong === song) feedback.textContent = success;
      } catch (error) {
        if (detailedSong === song) feedback.textContent = messages[error.message] || 'Song action not confirmed.';
      } finally {
        detailsSending = false;
        if (actions.contains(button)) {
          for (const action of actions.querySelectorAll('button')) action.disabled = !ready(action);
        } else if (detailedSong) showDetailsActions();
      }
    });
    button.dataset.songAction = route;
    button.disabled = !ready(button) || detailsSending;
    if (route === 'guestPlaySong') button.classList.add('primary');
    actions.append(button);
  };
  if (guest?.playSong) addAction('Play song', 'guestPlaySong', 'Song selected to play in UltraStar.');
  if (guest?.present) addAction('Show in song selector', 'guestPresentSong', 'Song highlighted in UltraStar.');
  if (guest?.present && !canPreview) actions.append(element('p', '', 'Open the UltraStar main menu or song selector to preview.'));
}

async function openSongDetails(song) {
  detailedSong = song;
  const dialog = find('song-details');
  find('song-details-title').textContent = song.title || 'Song unavailable';
  find('song-details-artist').textContent = song.artist || '';
  find('song-details-source').textContent = song.catalogKey ? 'Installed' : 'UltraStar España';
  find('song-details-status').textContent = '';
  const artwork = find('song-details-cover');
  const placeholder = element('span', 'record');
  placeholder.dataset.color = (song.title || '').split('').reduce((sum, c) => sum + c.charCodeAt(0), 0) % 5;
  artwork.replaceChildren(placeholder);
  showDetailsActions();
  if (!dialog.open) dialog.showModal();
  const image = element('img', 'song-cover');
  image.alt = '';
  let temporary;
  try {
    if (song.cover && /^[A-Za-z0-9+/=]+$/.test(song.cover)) image.src = `data:image/jpeg;base64,${song.cover}`;
    else if (song.catalogKey && song.available !== false && (song.hasCover || 'approved' in song)) {
      temporary = await fetchCover(song.catalogKey);
      if (!temporary) return;
      image.src = temporary;
    } else return;
    await image.decode();
    if (dialog.open && detailedSong === song) artwork.replaceChildren(image);
  } catch { /* Keep the placeholder when no cover is available. */ }
  finally { if (temporary) URL.revokeObjectURL(temporary); }
}

find('close-song-details').onclick = () => find('song-details').close();
find('song-details').onclose = () => { detailedSong = undefined; };

function actionButton(label, title, action) {
  const button = element('button', '', label);
  button.type = 'button';
  button.setAttribute('aria-label', `${label} ${title}`);
  button.onclick = async () => {
    // Native disabled drops keyboard focus before a vote can move the row.
    if (button.hasAttribute('aria-disabled')) return;
    button.setAttribute('aria-disabled', 'true');
    const session = token;
    try {
      await action();
    } catch (error) {
      if (session === token) showError(error);
    } finally {
      button.removeAttribute('aria-disabled');
    }
  };
  return button;
}

function drawRoom() {
  const queue = room.filter(item => item.approved);
  const requests = room.filter(item => !item.approved).sort((a, b) => b.votes - a.votes);
  forgetRoomCovers(new Set(room.map(item => item.catalogKey)));
  find('queue-count').textContent = queue.length || '';
  find('request-count').textContent = requests.length || '';
  find('queue').replaceChildren(...queue.map((item, i) => {
    const entry = row(item);
    entry.prepend(element('span', 'position', i + 1));
    return entry;
  }));
  if (!queue.length) {
    find('queue').append(emptyState('The queue is empty', 'Songs appear here when the host approves them.',
      'Find a song', () => openView('songs')));
  }

  const focused = document.activeElement.dataset.request;
  find('requests').replaceChildren(...requests.map(item => {
    if (!item.available) return row(item);
    const entry = row(item, `${item.votes} ${item.votes === 1 ? 'vote' : 'votes'}`);
    const button = actionButton(item.voted ? 'Remove vote' : 'Vote', item.title, async () => {
      await updateRoom('vote', { id: item.id, active: !item.voted });
    });
    button.dataset.request = item.id;
    button.setAttribute('aria-pressed', item.voted);
    entry.append(button);
    return entry;
  }));
  if (!requests.length) {
    find('requests').append(emptyState('No requests yet', 'Be the first to request a song.',
      'Find a song', () => openView('songs')));
  }
  if (focused) find('requests').querySelector(`[data-request="${focused}"]`)?.focus();
  updateSongStates();
  showStage();
}

function showGuest(value) {
  guest = value;
  find('guest-id').hidden = !guest?.id;
  find('guest-id').textContent = guest?.id ? `Guest ${guest.id}` : '';
  const remote = !!(guest?.controller || guest?.random);
  for (const button of controllerButtons) button.hidden = !remote;
  find('guest-controller').hidden = !guest?.controller;
  find('guest-controller').querySelector('[data-command="continuous.skip"]').hidden = !guest?.playSong;
  find('guest-random').hidden = !guest?.random;
  find('guest-random').title = 'Show a random song in the song selector';
  if (!remote && controller.open) controller.close();
  updateSongStates();
}

for (const button of controllerButtons) {
  button.onclick = () => {
    if (controller.open) return;
    document.activeElement?.blur();
    controllerOpener = button;
    controller.showModal();
  };
}
find('close-controller').onclick = () => controller.close();
controller.onclick = event => {
  if (event.target === controller) controller.close();
};
controller.onclose = () => {
  if (!controller.open && controllerOpener && !controllerOpener.hidden) {
    controllerOpener.focus({ preventScroll: true });
  }
};

async function guestCommand(route, args) {
  const session = token;
  const { id } = await api(route, args);
  const attempts = route === 'guestControl' && args.command !== 'song.random' ? 10 : 34;
  for (let attempt = 0; attempt < attempts && token === session; attempt++) {
    const { status: state } = await api('guestCommand', { id });
    if (state === 'accepted') return;
    if (state !== 'queued' && state !== 'executing') throw new Error(state);
    await new Promise(resolve => setTimeout(resolve, 120));
  }
  throw new Error('command_timeout');
}

for (const button of document.querySelectorAll('[data-command]')) {
  button.onclick = async () => {
    if (remoteSending) return;
    remoteSending = true;
    button.disabled = true;
    const feedback = find('remote-status');
    feedback.textContent = `${button.textContent} · Sending`;
    try {
      await guestCommand('guestControl', { command: button.dataset.command });
      feedback.textContent = `${button.textContent} · Accepted`;
    } catch (error) {
      feedback.textContent = messages[error.message] || 'Command not confirmed.';
    } finally {
      remoteSending = false;
      button.disabled = false;
    }
  };
}

function connection(text, online = false) {
  find('connection').hidden = false;
  find('connection').classList.toggle('online', online);
  find('connection').textContent = text;
}

// Keep polling from overwriting a newer vote or request with an older snapshot.
async function updateRoom(route = 'room', args) {
  const sequence = ++roomSequence;
  const data = await api(route, args);
  if (sequence !== roomSequence) return;
  invitation = null;
  connection('In room', true);
  playing = data.playing;
  const detailsChanged = gameScreen !== data.screen || guest?.present !== data.guest?.present ||
    guest?.playSong !== data.guest?.playSong;
  gameScreen = data.screen;
  showGuest(data.guest);
  if (detailedSong && detailsChanged) showDetailsActions();
  showStage();
  if (JSON.stringify(room) !== JSON.stringify(data.requests)) {
    room = data.requests;
    drawRoom();
  }
}

async function refreshRoom() {
  const session = token;
  try {
    await updateRoom();
  } catch (error) {
    if (session === token) connection('Reconnecting…');
  }
  if (session === token) roomTimer = setTimeout(refreshRoom, 4000);
}

function updateSongStates() {
  if (source !== 'installed') return;
  const requested = new Map(room.map(item => [item.catalogKey, item]));
  for (const entry of find('songs').children) {
    const item = requested.get(entry.dataset.key);
    const state = entry.querySelector('.state');
    if (!state) continue;
    entry.querySelector('.request-song').hidden = !!item;
    state.hidden = !item;
    if (item) state.textContent = item.approved ? 'In queue' : 'Requested';
  }
}

function showSource(value) {
  source = value;
  clearTimeout(searchTimer);
  const espana = source === 'espana';
  find('installed-source').setAttribute('aria-pressed', !espana);
  find('espana-source').setAttribute('aria-pressed', espana);
  for (const id of ['espana-submit', 'espana-fields', 'espana-note']) find(id).hidden = !espana;
  labelSearch();
  resetSongs();
  if (espana) loadEspana(1, true);
  else loadSongs();
}

function selectedField() {
  return find('espana-fields').querySelector('[aria-pressed=true]').dataset.field;
}

function labelSearch() {
  const field = source === 'installed' ? 'title or artist' : selectedField();
  const label = `Search by ${field === 'all' ? 'title, artist or comment' : field}`;
  find('search').placeholder = label;
  find('search').setAttribute('aria-label', label);
}

async function loadEspana(page, newQuery = false) {
  const sequence = ++catalogSequence;
  const session = token;
  const query = newQuery ? find('search').value.trim() : espanaQuery;
  const field = newQuery ? selectedField() : espanaField;
  const submit = find('espana-submit');
  submit.disabled = true;
  previous.hidden = true;
  loadMore.hidden = true;
  clearSongs();
  find('results').textContent = 'Searching UltraStar España…';
  try {
    await api('espanaSearch', { query, field, page });
    const deadline = Date.now() + 40000;
    let data;
    do {
      await new Promise(resolve => setTimeout(resolve, 550));
      if (sequence !== catalogSequence || session !== token) return;
      data = await api('espanaResults');
    } while (data.state === 'working' && Date.now() < deadline);
    if (sequence !== catalogSequence) return;
    if (data.state !== 'signed_in') throw new Error(data.state);
    espanaPage = data.page || page;
    espanaQuery = query;
    espanaField = field;
    for (const song of data.songs) {
      const entry = row(song, song.artist);
      if (song.id) {
        const button = actionButton('Request', song.title, async () => {
          await api('requestDownload', { id: song.id });
          button.disabled = true;
          button.textContent = 'Requested';
          notify('Download request sent to the host');
        });
        button.setAttribute('aria-label', `Request download ${song.title}`);
        entry.append(button);
      }
      find('songs').append(entry);
    }
    find('results').textContent = data.songs.length ? `Page ${espanaPage}` : '';
    if (!data.songs.length) find('songs').append(emptyState('No songs found', 'Try a different search term or search mode.'));
    retry = null;
    previous.hidden = espanaPage <= 1;
    loadMore.textContent = 'Next page';
    loadMore.disabled = false;
    loadMore.hidden = !data.next;
  } catch (error) {
    if (sequence === catalogSequence) {
      find('results').textContent = messages[error.message] || 'Could not load the UltraStar España catalog. Try again.';
      retry = () => loadEspana(page, newQuery);
      loadMore.textContent = 'Try again';
      loadMore.disabled = false;
      loadMore.hidden = false;
    }
  } finally {
    if (sequence === catalogSequence) submit.disabled = false;
  }
}

function songRow(song) {
  const entry = row(song, song.artist);
  entry.dataset.key = song.catalogKey;
  const button = actionButton('Request', `${song.title} by ${song.artist}`, async () => {
    const session = token;
    await api('request', { catalogKey: song.catalogKey });
    if (session !== token) return;
    notify('Request sent to the host', 2200);
    await updateRoom();
  });
  button.classList.add('request-song');
  const actions = element('span', 'song-actions');
  actions.append(button, element('span', 'state'));
  entry.append(actions);
  return entry;
}

function resetSongs() {
  ++catalogSequence;
  snapshotId = '';
  songCount = 0;
  clearSongs();
  find('results').textContent = 'Finding songs…';
  retry = null;
  previous.hidden = true;
  loadMore.hidden = true;
}

function clearSongs() {
  for (const record of find('songs').querySelectorAll('.record')) coverObserver.unobserve(record);
  find('songs').replaceChildren();
}

async function loadSongs() {
  const sequence = ++catalogSequence;
  const query = find('search').value.trim();
  loadMore.disabled = true;
  try {
    let data;
    try {
      data = await api('catalog', { query, offset: songCount, snapshotId });
    } catch (error) {
      if (sequence !== catalogSequence) return;
      if (error.message !== 'snapshot_changed') throw error;
      snapshotId = '';
      songCount = 0;
      clearSongs();
      data = await api('catalog', { query });
    }
    if (sequence !== catalogSequence) return;
    snapshotId = data.snapshotId;
    songCount += data.songs.length;
    find('songs').append(...data.songs.map(songRow));
    updateSongStates();
    find('results').textContent = data.total
      ? `${data.total.toLocaleString()} ${data.total === 1 ? 'song' : 'songs'}`
      : '';
    if (!data.total) {
      find('songs').replaceChildren(query
        ? emptyState('No songs found', 'This song may be available to download.', 'Search UltraStar España', () => showSource('espana'))
        : emptyState('No installed songs', 'Browse UltraStar España to request a download.', 'Browse UltraStar España', () => showSource('espana')));
    }
    loadMore.textContent = 'Load more songs';
    loadMore.hidden = songCount >= data.total;
  } catch (error) {
    if (sequence === catalogSequence) {
      find('results').textContent = 'Could not load songs.';
      loadMore.textContent = 'Try again';
      loadMore.hidden = false;
    }
  } finally {
    if (sequence === catalogSequence) loadMore.disabled = false;
  }
}

function enterRoom() {
  notify('');
  join.hidden = true;
  player.hidden = false;
  connection('Connecting…');
  showView(linkedView());
  drawRoom();
  refreshRoom();
  showSource('installed');
}

join.onsubmit = async event => {
  event.preventDefault();
  invitation = null;
  const button = join.querySelector('button');
  button.disabled = true;
  button.textContent = 'Joining…';
  try {
    const { token: nextToken, guest: joined } = await api('join', { code: find('code').value.trim().toUpperCase() });
    token = nextToken;
    sessionStorage.setItem(storageKey, token);
    enterRoom();
    showGuest(joined);
  } catch (error) {
    showError(error);
  } finally {
    button.disabled = false;
    button.textContent = 'Join room';
  }
};

find('find-song').onclick = () => openView('songs');
find('installed-source').onclick = () => { if (source !== 'installed') showSource('installed'); };
find('espana-source').onclick = () => { if (source !== 'espana') showSource('espana'); };
for (const button of fields) {
  button.onclick = () => {
    for (const field of fields) field.setAttribute('aria-pressed', field === button);
    labelSearch();
    loadEspana(1, true);
  };
}
find('finder').onsubmit = event => {
  event.preventDefault();
  find('search').blur();
  if (source === 'espana' && !find('espana-submit').disabled) loadEspana(1, true);
};
previous.onclick = () => openPage(espanaPage - 1);
loadMore.onclick = () => {
  if (retry) retry();
  else if (source === 'installed') loadSongs();
  else openPage(espanaPage + 1);
};
function openPage(page) {
  window.scrollTo(0, 0);
  loadEspana(page);
}
find('search').oninput = () => {
  if (source !== 'installed') return;
  clearTimeout(searchTimer);
  resetSongs();
  searchTimer = setTimeout(loadSongs, 220);
};
function acceptInvitation() {
  find('code').value = invitation;
  history.replaceState(null, '', location.pathname);
}
window.onpopstate = () => {
  const code = invitedRoom();
  if (code) {
    invitation = code;
    acceptInvitation();
    if (!token) join.requestSubmit();
  }
  if (token) showView(linkedView());
};
if (invitation) acceptInvitation();
if (token) enterRoom();
else if (invitation) join.requestSubmit();
