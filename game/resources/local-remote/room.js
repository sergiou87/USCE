'use strict';

const find = id => document.getElementById(id);
const status = find('status');
const join = find('join');
const player = find('player');
const loadMore = find('load-more');
const storageKey = 'usce-player-token';
let token = sessionStorage.getItem(storageKey) || '';
let snapshotId = '';
let songs = [];
let room = [];
let roomTimer;
let searchTimer;
let catalogSequence = 0;

const messages = {
  join_required: 'This room ended. Get a new room code from UltraStar.',
  room_code_invalid: 'That room code did not match.',
  room_full: 'The room is full.',
  request_limit: 'The request limit has been reached.',
  vote_limit: 'This request cannot accept more votes.',
  request_unavailable: 'This request is no longer open for voting.',
  song_unavailable: 'This song is no longer available.',
};

async function api(route, args = {}) {
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  const response = await fetch(`/api/v1/${route}`, {
    method: 'POST', headers, body: JSON.stringify(args), signal: AbortSignal.timeout(5000),
  });
  const data = await response.json();
  if (!response.ok || data.error) {
    if (response.status === 401) leaveRoom();
    throw new Error(data.error || 'request_failed');
  }
  return data;
}

function showError(error) {
  status.textContent = messages[error.message] || 'Could not reach the room. Try again.';
}

function leaveRoom() {
  clearTimeout(roomTimer);
  clearTimeout(searchTimer);
  token = '';
  sessionStorage.removeItem(storageKey);
  catalogSequence++;
  songs = [];
  room = [];
  snapshotId = '';
  player.hidden = true;
  join.hidden = false;
}

function row(text, label, action) {
  const item = document.createElement('li');
  const caption = document.createElement('span');
  caption.textContent = text;
  item.append(caption);
  if (action) {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = label;
    button.onclick = async () => {
      button.disabled = true;
      try {
        await action();
        status.textContent = '';
      } catch (error) {
        showError(error);
      } finally {
        button.disabled = false;
      }
    };
    item.append(button);
  }
  return item;
}

function drawRoom() {
  const queue = room.filter(item => item.approved);
  const requests = room.filter(item => !item.approved).sort((a, b) => b.votes - a.votes);
  find('queue').replaceChildren(...(queue.length ? queue.map(item => row(item.title || 'Song unavailable')) : [row('No approved songs.')]));
  find('requests').replaceChildren(...(requests.length ? requests.map(item => {
    if (!item.available) return row('Song unavailable');
    const voted = item.voted;
    return row(`${item.title} · ${item.votes} ${item.votes === 1 ? 'vote' : 'votes'}`,
      voted ? 'Remove vote' : 'Vote', async () => {
        applyRoom(await api('vote', { id: item.id, active: !voted }));
      });
  }) : [row('No pending requests.')]));
}

function applyRoom(data) {
  room = data.requests;
  find('playing').textContent = data.playing
    ? `Now playing: ${data.playing.title} · ${data.playing.artist}` : 'No song is playing.';
  drawRoom();
}

async function refreshRoom() {
  try {
    applyRoom(await api('room'));
  } catch (error) {
    showError(error);
  }
  if (token) roomTimer = setTimeout(refreshRoom, 4000);
}

function drawSongs() {
  find('songs').replaceChildren(...(songs.length ? songs.map(song =>
    row(`${song.title} · ${song.artist}`, 'Request', async () => {
      await api('request', { catalogKey: song.catalogKey });
      applyRoom(await api('room'));
    })) : [row('No matching songs.')]));
}

async function loadSongs() {
  const sequence = ++catalogSequence;
  const query = find('search').value.trim();
  loadMore.disabled = true;
  try {
    let data;
    try {
      data = await api('catalog', { query, offset: songs.length, snapshotId });
    } catch (error) {
      if (sequence !== catalogSequence) return;
      if (error.message !== 'snapshot_changed') throw error;
      snapshotId = '';
      songs = [];
      data = await api('catalog', { query });
    }
    if (sequence !== catalogSequence) return;
    snapshotId = data.snapshotId;
    songs.push(...data.songs);
    drawSongs();
    loadMore.hidden = songs.length >= data.total;
  } catch (error) {
    if (sequence === catalogSequence) showError(error);
  } finally {
    if (sequence === catalogSequence) loadMore.disabled = false;
  }
}

function enterRoom() {
  status.textContent = '';
  join.hidden = true;
  player.hidden = false;
  refreshRoom();
  loadSongs();
}

join.onsubmit = async event => {
  event.preventDefault();
  const button = join.querySelector('button');
  button.disabled = true;
  try {
    const { token: nextToken } = await api('join', { code: find('code').value.trim().toUpperCase() });
    token = nextToken;
    sessionStorage.setItem(storageKey, token);
    enterRoom();
  } catch (error) {
    showError(error);
  } finally {
    button.disabled = false;
  }
};

loadMore.onclick = loadSongs;
find('search').oninput = () => {
  clearTimeout(searchTimer);
  ++catalogSequence;
  snapshotId = '';
  songs = [];
  loadMore.hidden = true;
  searchTimer = setTimeout(loadSongs, 220);
};
const roomCode = new URLSearchParams(location.hash.slice(1)).get('room');
if (roomCode) {
  find('code').value = roomCode;
  history.replaceState(null, '', location.pathname);
}
if (token) enterRoom();
else if (roomCode) join.requestSubmit();
