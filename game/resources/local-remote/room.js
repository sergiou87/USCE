'use strict';

const find = id => document.getElementById(id);
const status = find('status');
const join = find('join');
const player = find('player');
const loadMore = find('load-more');
const views = document.querySelectorAll('nav button');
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
let source = 'installed';
let espanaPage = 1;
let espanaQuery = '';
let espanaField = 'title';
let invitation = new URLSearchParams(location.hash.slice(1)).get('room');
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
  catalog_login_required: 'The owner needs to sign in to UltraStar España first.',
  verification_required: 'UltraStar España did not complete its browser check. Try again later.',
};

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

function showView(selected) {
  for (const button of views) {
    button.setAttribute('aria-pressed', button === selected);
    find(button.getAttribute('aria-controls')).hidden = button !== selected;
  }
  window.scrollTo(0, 0);
}

for (const button of views) button.onclick = () => showView(button);

function stage(label, title, artist) {
  find('stage-label').textContent = label;
  find('playing').textContent = title;
  find('artist').textContent = artist;
}

function showPlaying(song) {
  if (song) stage('Now playing', song.title, song.artist);
  else stage('Karaoke room', 'Pick a song', 'The host approves requests before they join the queue.');
}

function leaveRoom() {
  clearTimeout(roomTimer);
  clearTimeout(searchTimer);
  token = '';
  sessionStorage.removeItem(storageKey);
  catalogSequence++;
  clearSongs();
  roomSequence++;
  room = [];
  player.hidden = true;
  join.hidden = false;
  find('connection').hidden = true;
  stage('Karaoke room', 'Join the room', 'Request songs and vote for your favorites.');
  if (invitation) join.requestSubmit();
  else notify(messages.join_required);
}

function element(tag, className, text = '') {
  const node = document.createElement(tag);
  node.className = className;
  node.textContent = text;
  return node;
}

function row(song, subtitle, position) {
  const item = document.createElement('li');
  if (position) {
    item.append(element('span', 'position', position));
  } else {
    const record = element('span', 'record');
    record.dataset.color = (song.title || '').split('').reduce((sum, c) => sum + c.charCodeAt(0), 0) % 5;
    item.append(record);
    const cover = song.cover && /^[A-Za-z0-9+/=]+$/.test(song.cover) ? `data:image/jpeg;base64,${song.cover}` : '';
    if (cover || song.hasCover) {
      const image = element('img', 'song-cover');
      image.alt = '';
      image.onload = () => { record.hidden = true; image.hidden = false; };
      image.hidden = true;
      item.append(image);
      if (cover) image.src = cover;
      else {
        covers.set(record, async () => {
          const session = token;
          try {
            const response = await fetch('/api/v1/songCover', {
              method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session}` },
              body: JSON.stringify({ catalogKey: song.catalogKey }), signal: AbortSignal.timeout(5000),
            });
            if (!response.ok || session !== token || !record.isConnected) return;
            const url = URL.createObjectURL(await response.blob());
            image.addEventListener('load', () => URL.revokeObjectURL(url), { once: true });
            image.addEventListener('error', () => URL.revokeObjectURL(url), { once: true });
            image.src = url;
          } catch { /* Keep the record placeholder if the cover is unavailable. */ }
        });
        coverObserver.observe(record);
      }
    }
  }
  const caption = element('span', 'track', song.title || 'Song unavailable');
  if (subtitle) caption.append(element('small', '', subtitle));
  item.append(caption);
  return item;
}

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
  find('queue-count').textContent = queue.length;
  find('request-count').textContent = requests.length;
  find('queue').replaceChildren(...queue.map((item, i) => row(item, '', i + 1)));
  if (!queue.length) find('queue').append(element('li', 'empty', 'Songs will appear here when the host approves them.'));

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
  if (!requests.length) find('requests').append(element('li', 'empty', 'No requests yet. Be the first to request a song.'));
  if (focused) find('requests').querySelector(`[data-request="${focused}"]`)?.focus();
  updateSongStates();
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
  showPlaying(data.playing);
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
    entry.querySelector('button').hidden = !!item;
    const state = entry.querySelector('.state');
    state.hidden = !item;
    if (item) state.textContent = item.approved ? 'In queue' : 'Requested';
  }
}

function showSource(value) {
  source = value;
  clearTimeout(searchTimer);
  find('installed-source').setAttribute('aria-pressed', source === 'installed');
  find('espana-source').setAttribute('aria-pressed', source === 'espana');
  find('espana-search').hidden = source !== 'espana';
  resetSongs();
  if (source === 'installed') loadSongs();
  else loadEspana(1, true);
}

async function loadEspana(page, newQuery = false) {
  const sequence = ++catalogSequence;
  const session = token;
  const query = newQuery ? find('search').value.trim() : espanaQuery;
  const field = newQuery ? find('espana-field').value : espanaField;
  const submit = find('espana-search').querySelector('button');
  submit.disabled = true;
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
        const button = actionButton('Request download', song.title, async () => {
          await api('requestDownload', { id: song.id });
          button.disabled = true;
          button.textContent = 'Requested';
          notify('Download request sent to the owner');
        });
        entry.append(button);
      }
      find('songs').append(entry);
    }
    find('results').textContent = data.songs.length ? `UltraStar España · Page ${espanaPage}` : 'No matches found.';
    loadMore.textContent = 'Next page';
    loadMore.disabled = false;
    loadMore.hidden = !data.next;
  } catch (error) {
    if (sequence === catalogSequence) {
      find('results').textContent = messages[error.message] || 'Could not load the UltraStar España catalog. Try again.';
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
  entry.append(button, element('span', 'state'));
  return entry;
}

function resetSongs() {
  ++catalogSequence;
  snapshotId = '';
  songCount = 0;
  clearSongs();
  find('results').textContent = 'Finding songs…';
  loadMore.hidden = true;
}

function clearSongs() {
  coverObserver.disconnect();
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
      : query ? 'No matches. Try a different title or artist.' : 'No songs in this room yet.';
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
  showPlaying(null);
  showView(views[0]);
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
    const { token: nextToken } = await api('join', { code: find('code').value.trim().toUpperCase() });
    token = nextToken;
    sessionStorage.setItem(storageKey, token);
    enterRoom();
  } catch (error) {
    showError(error);
  } finally {
    button.disabled = false;
    button.textContent = 'Join room';
  }
};

find('installed-source').onclick = () => showSource('installed');
find('espana-source').onclick = () => showSource('espana');
find('espana-search').onsubmit = event => {
  event.preventDefault();
  loadEspana(1, true);
};
loadMore.onclick = () => source === 'installed' ? loadSongs() : loadEspana(espanaPage + 1);
find('search').onkeydown = event => {
  if (event.key === 'Enter' && source === 'espana') {
    event.preventDefault();
    if (!find('espana-search').querySelector('button').disabled) loadEspana(1, true);
  }
};
find('search').oninput = () => {
  if (source !== 'installed') return;
  clearTimeout(searchTimer);
  resetSongs();
  searchTimer = setTimeout(loadSongs, 220);
};
if (invitation) {
  find('code').value = invitation;
  history.replaceState(null, '', location.pathname);
}
if (token) enterRoom();
else if (invitation) join.requestSubmit();
